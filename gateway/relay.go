package main

import (
	"bufio"
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"golang.org/x/crypto/ssh"
	"io"
	"net"
	"net/http"
	"os/exec"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

const (
	locked   = 0
	checking = 1
	opened   = 2
)

type counts struct {
	dnsRefreshes, dnsRecoveries                                                                                             atomic.Int64
	warmResolved, warmRounds                                                                                                atomic.Int64
	SampleRetry, SampleRecovered, DataDialErrors, DataConnectRetry                                                          atomic.Int64
	UDP, DirectDNS, IPv6, Other, FaultTCP, FaultDNS, Proxy, DoH, Flows, In, Out, UDPProbe, Management, STUN, DiagnosticSTUN atomic.Int64
}
type relay struct {
	diagnostics
	security atomic.Pointer[serverStats]
	dnsStats
	book         proofBook
	iceReport    iceReport
	observed     exitReport // committed together with the lease under state
	receipts     chan audit
	evidenceTime map[string]int64
	activeFlows  atomic.Int64

	ctx                                  context.Context
	cancel                               context.CancelCauseFunc
	cfg                                  config
	up                                   *ssh.Client
	child                                *exec.Cmd
	mode                                 atomic.Int32
	until, healthy, monoLease, monoAudit atomic.Int64
	counts
	tr           *http.Transport
	links        [3]dataLink
	nextLink     atomic.Uint64
	dataConnect  dataConnector
	channels     chan struct{}
	linkStarts   atomic.Int64
	write        sync.Mutex
	pipe         io.WriteCloser
	controlWrite sync.Mutex
	control      io.WriteCloser
	state        sync.Mutex
	phase        string
	last         string
	evidence     map[string]string
	start        time.Time
}

func newRelay(ctx context.Context, c config, _, up *ssh.Client) *relay {
	ctx, cancel := context.WithCancelCause(ctx)
	g := &relay{ctx: ctx, cancel: cancel, cfg: c, up: up, channels: make(chan struct{}, 96), evidence: make(map[string]string), start: time.Now()}
	g.receipts = make(chan audit, 4)
	g.dataConnect = g.verifiedDataSSH
	for i := range g.links {
		g.links[i].lock = make(chan struct{}, 1)
	}
	g.evidenceTime = make(map[string]int64)
	g.tr = &http.Transport{Proxy: nil, ForceAttemptHTTP2: true, TLSClientConfig: &tls.Config{MinVersion: tls.VersionTLS12}, TLSHandshakeTimeout: 6 * time.Second, ResponseHeaderTimeout: 8 * time.Second, IdleConnTimeout: 40 * time.Second, MaxConnsPerHost: 3,
		DialContext: func(ctx context.Context, _, addr string) (net.Conn, error) {
			if addr != "1.1.1.1:443" {
				return nil, net.ErrClosed
			}
			return g.up.DialContext(ctx, "tcp", addr)
		}}
	return g
}
func (g *relay) fail(msg string) { g.mode.Store(locked); g.cancel(errors.New(msg)) }
func (g *relay) available() bool {
	return g.mode.Load() == opened && g.ctx.Err() == nil && time.Now().UnixMilli() < g.until.Load() && time.Since(g.start).Milliseconds() < g.monoLease.Load() && g.auditFresh()
}
func (g *relay) auditFresh() bool {
	return time.Now().UnixMilli() < g.healthy.Load() && time.Since(g.start).Milliseconds() < g.monoAudit.Load()
}
func (g *relay) authorized(purpose bool) bool {
	return g.available() || (purpose && g.mode.Load() == checking && g.ctx.Err() == nil && g.auditFresh())
}
func (c config) fixed(ip string) bool { return ip == c.Target && validIP(ip, false) }
func probeHost(h string) bool         { return h == "api.ipify.org" || h == "api64.ipify.org" }
func (c config) permitted(ip string, port uint16) bool {
	return c.publicIP(ip) && port != 0 && port != 53 && port != 853
}
func (g *relay) probeDial(ctx context.Context, h string) (net.Conn, error) {
	return g.probeDialFrom(ctx, h, 0)
}
func (g *relay) probeDialFrom(ctx context.Context, h string, offset int) (net.Conn, error) {
	if !probeHost(h) {
		return nil, net.ErrClosed
	}
	ips, e := g.resolve(ctx, h)
	if e != nil || len(ips) == 0 {
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		return nil, errors.New("DoH 未取得出口核验地址")
	}
	for i := range ips {
		ip := ips[(i+offset)%len(ips)]
		if !g.cfg.publicIP(ip.String()) {
			return nil, net.ErrClosed
		}
		if !g.authorized(true) {
			return nil, errSettings
		}
		c, e := g.up.DialContext(ctx, "tcp", ip.String()+":443")
		if e == nil {
			return c, nil
		}
		if !transientTransport(e) {
			return nil, errSettings
		}
	}
	return nil, errProbeTransient
}
func (g *relay) verifySampleIP(raw string) (string, error) {
	v := strings.TrimSpace(raw)
	if !g.cfg.fixed(v) {
		return "", errors.New("出口不一致，已撤销授权")
	}
	return v, nil
}

func (g *relay) splice(c net.Conn, from io.Reader, s net.Conn) {
	done := make(chan bool, 2)
	go func() { n, _ := io.Copy(s, from); g.Out.Add(n); done <- true }()
	go func() { n, _ := io.Copy(c, s); g.In.Add(n); done <- true }()
	select {
	case <-g.ctx.Done():
	case <-done:
	}
}
func (g *relay) diagnostic(c net.Conn) {
	defer c.Close()
	c.SetDeadline(time.Now().Add(15 * time.Second))
	r := bufio.NewReader(io.LimitReader(c, 16384))
	req, e := http.ReadRequest(r)
	if e != nil {
		return
	}
	h, p, e := net.SplitHostPort(req.Host)
	if e != nil || p != "443" || !probeHost(h) || req.Method != "CONNECT" || req.RequestURI != req.Host || !g.authorized(true) {
		g.FaultTCP.Add(1)
		fmt.Fprint(c, "HTTP/1.1 503 Unavailable\r\nConnection: close\r\nContent-Length: 0\r\n\r\n")
		return
	}
	ctx, cancel := context.WithTimeout(g.ctx, 11*time.Second)
	defer cancel()
	s, err := g.probeDial(ctx, h)
	if err != nil {
		return
	}
	defer s.Close()
	if !g.authorized(true) {
		return
	}
	g.Proxy.Add(1)
	fmt.Fprint(c, "HTTP/1.1 200 Connection Established\r\n\r\n")
	g.splice(c, r, s)
}
