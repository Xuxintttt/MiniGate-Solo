package main

import (
	"context"
	"encoding/base64"
	"errors"
	"golang.org/x/crypto/ssh"
	"net"
	"net/netip"
	"strconv"
	"strings"
	"sync/atomic"
	"time"
)

const source = "198.19.77.2"
const dnsIP = "198.19.77.1"
const resolverURL = "https://1.1.1.1/dns-query"
const version = "2.1.0"

type login struct {
	User, Secret, Host, Key, Bind string
	Port                          int
	Private                       string
	IsMac                         bool
}
type config struct {
	Mac, Server                       login
	Target, Country, Mode, Enrollment string
	Machine                           machine
	finger                            [32]byte
}

var errSettings = errors.New("单机版配置与预期不符，禁止放行")

func physical(ctx context.Context, l login) (net.Conn, error) {
	if l.IsMac || !validIP(l.Host, false) || !validIP(l.Bind, true) || l.Port != 22 {
		return nil, errSettings
	}
	// Only the pinned SSH host has a /32 route via the physical router.
	d := net.Dialer{Timeout: 8 * time.Second, KeepAlive: 10 * time.Second, LocalAddr: &net.TCPAddr{IP: net.ParseIP(l.Bind)}}
	return d.DialContext(ctx, "tcp4", net.JoinHostPort(l.Host, strconv.Itoa(l.Port)))
}
func connect(ctx context.Context, l login) (*ssh.Client, error) {
	return connectObserved(ctx, l, nil)
}
func connectObserved(ctx context.Context, l login, trace *dialRecord) (*ssh.Client, error) {
	if trace != nil {
		trace.Code = "local_config"
	}
	if !fingerprint(l.Key) || l.User == "" {
		return nil, errors.New("未核对 SSH 主机公钥")
	}
	auth, err := methods(l)
	if err != nil {
		return nil, err
	}
	started := time.Now()
	raw, err := physical(ctx, l)
	if trace != nil {
		trace.TCP = time.Since(started).Milliseconds()
	}
	if err != nil {
		if trace != nil {
			trace.Code = transportFailure("tcp", err)
		}
		if transientTransport(err) {
			return nil, errConnectTransient
		}
		return nil, errors.New("SSH 线路不可达")
	}
	return handshake(ctx, raw, l, auth, trace)
}
func handshake(ctx context.Context, raw net.Conn, l login, auth []ssh.AuthMethod, trace *dialRecord) (*ssh.Client, error) {
	stop := context.AfterFunc(ctx, func() { raw.Close() })
	defer stop()
	var mismatch, pinned atomic.Bool
	var wire *observedWire
	var stream net.Conn = raw
	start := time.Now()
	var err error
	if trace != nil {
		wire = &observedWire{Conn: raw, start: start, record: trace}
		stream = wire
		trace.conn = raw
		if trace.phase != nil {
			trace.phase.Store(phaseBanner)
		}
		err = wire.arm(ctx)
	} else {
		err = raw.SetDeadline(start.Add(initialHandshake))
	}
	if err != nil || ctx.Err() != nil {
		raw.Close()
		if trace != nil {
			trace.Code = "cancelled"
		}
		return nil, errConnectTransient
	}
	cfg := &ssh.ClientConfig{User: l.User, Auth: auth, HostKeyAlgorithms: hostAlgs(l.IsMac), HostKeyCallback: func(_ string, _ net.Addr, key ssh.PublicKey) error {
		if ssh.FingerprintSHA256(key) != l.Key {
			mismatch.Store(true)
			return errors.New("host key")
		}
		pinned.Store(true)
		if wire != nil {
			wire.acceptedKey()
		}
		return nil
	}}
	cc, ch, r, e := ssh.NewClientConn(stream, net.JoinHostPort(l.Host, strconv.Itoa(l.Port)), cfg)
	if e == nil && (!pinned.Load() || mismatch.Load()) {
		e = errSettings
	}
	if ctx.Err() != nil && !mismatch.Load() {
		e = ctx.Err()
	}
	if wire != nil {
		if e == nil && wire.expired(time.Now()) {
			e = context.DeadlineExceeded
		}
		wire.finish(pinned.Load(), e)
		if v := socketSample(raw); v != nil {
			trace.Link = v
		}
	}
	if e != nil {
		raw.Close()
		if mismatch.Load() {
			if trace != nil {
				trace.Code = "host_key"
			}
			return nil, errors.New("公钥改变，拒绝连接")
		}
		if strings.Contains(e.Error(), "authenticate") {
			if trace != nil && pinned.Load() {
				trace.Code = "auth_denied"
			}
			return nil, errors.New("SSH 身份验证被拒绝")
		}
		if transientTransport(e) {
			return nil, errConnectTransient
		}
		return nil, errors.New("SSH 握手失败")
	}
	if !stop() || ctx.Err() != nil || raw.SetDeadline(time.Time{}) != nil {
		raw.Close()
		if trace != nil {
			trace.Code = "cancelled"
		}
		return nil, errConnectTransient
	}
	return ssh.NewClient(cc, ch, r), nil
}
func command(ctx context.Context, c *ssh.Client, script string) (string, error) {
	s, e := c.NewSession()
	if e != nil {
		return "", e
	}
	defer s.Close()
	stop := context.AfterFunc(ctx, func() { s.Close() })
	defer stop()
	b, err := s.Output(script)
	if len(b) > 65536 || err != nil {
		return "", errors.New("检测命令失败")
	}
	return strings.TrimSpace(string(b)), nil
}

const proofCommand = `export PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C; set -e; systemctl is-active --quiet cage-residential.service; [ "$(systemctl is-enabled cage-residential.service)" = enabled ]; ip -4 route get 1.1.1.1 | head -1; ip -4 route get 223.5.5.5 | head -1; if [ "$(id -u)" = 0 ]; then nft -nn list table inet cage_residential; else sudo -n -- nft -nn list table inet cage_residential; fi`

func (c config) serverProof(ctx context.Context, s *ssh.Client) error {

	if c.Mode != "cage" {
		return errSettings
	}
	proof := proofCommand
	if c.Machine.DeviceAuth == keyedDevice {
		proof = "minigate-proof-v1"
	}
	out, e := command(ctx, s, proof)
	if e != nil || !c.rulesValid(out) {
		return errors.New("远端防火墙或双地址选源未通过")
	}
	return nil
}
func routeSource(line, target, ip string) bool {
	fields := strings.Fields(line)
	if len(fields) < 4 || fields[0] != target {
		return false
	}
	count := 0
	for i, f := range fields {
		if f == "src" {
			if i+1 == len(fields) || fields[i+1] != ip {
				return false
			}
			count++
		}
	}
	return count == 1
}
func (c config) rulesValid(raw string) bool {
	expectedExit, entryIP := c.Target, c.Server.Host
	lines := strings.Split(raw, "\n")
	if len(lines) < 10 || !routeSource(lines[0], "1.1.1.1", expectedExit) || !routeSource(lines[1], "223.5.5.5", expectedExit) {
		return false
	}
	var clean []string
	for _, row := range lines[2:] {
		f := strings.Fields(row)
		if len(f) == 0 {
			continue
		}
		var out []string
		for i := 0; i < len(f); i++ {
			if f[i] == "counter" && i+4 < len(f) && f[i+1] == "packets" && f[i+3] == "bytes" {
				if _, err := strconv.ParseUint(f[i+2], 10, 64); err != nil {
					return false
				}
				if _, err := strconv.ParseUint(f[i+4], 10, 64); err != nil {
					return false
				}
				i += 4
				continue
			}
			out = append(out, f[i])
		}
		value := strings.Join(out, " ")
		value = strings.ReplaceAll(value, "ct direction reply ", "ct direction 1 ")
		value = strings.ReplaceAll(value, "ct state established ", "ct state 0x2 ")
		if value == "reject with icmpx type admin-prohibited" || value == "reject with icmpx type 3" {
			value = "reject with icmpx 3"
		}
		clean = append(clean, value)
	}
	common := []string{"oifname \"lo\" accept", "ip saddr " + expectedExit + " accept", "ip saddr " + entryIP + " ct direction 1 tcp sport " + strconv.Itoa(c.Server.Port) + " ct state 0x2 accept", "ip6 daddr { fe80::/10, ff02::/16 } icmpv6 type { 133, 135, 136 } accept"}
	if len(clean) != 18 {
		return false
	}
	// Require the exact two drop policies. Only local neighbour discovery may use IPv6.
	expected := append([]string{"table inet cage_residential {", "chain cage_output {", "type filter hook output priority 0; policy drop;"}, common...)
	expected = append(expected, "reject with icmpx 3", "}", "chain cage_post {", "type filter hook postrouting priority 110; policy drop;")
	expected = append(expected, common...)
	expected = append(expected, "drop", "}", "}")
	return strings.Join(clean, "\n") == strings.Join(expected, "\n")
}
func (c config) publicIP(v string) bool {
	a, e := netip.ParseAddr(v)
	return e == nil && a.Is4() && publicHost(v) && v != c.Target && v != c.Server.Host
}
func keyID(v [32]byte) string { return base64.RawURLEncoding.EncodeToString(v[:8]) }
