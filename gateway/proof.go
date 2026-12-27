package main

import (
	"bytes"
	"context"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"fmt"
	"net/http"
	"regexp"
	"sync"
	"time"
)

var pathRx = regexp.MustCompile("^[0-9a-f]{64}$")
var tunRx = regexp.MustCompile("^utun[0-9]{1,4}$")

type audit struct {
	PF, Route, Location, Forwarding, DNS, Proxy, IPv6, System, Paused, Ready bool
	Watch, Nics, Integrity, Listener, Active                                 bool
	Tun, Path, Pair, Proof, Cut, GuardCode                                   string
	UTC, LocalHits, LanHits, Events                                          int64
	Serial, Offset                                                           int
}

func (x audit) problem() string {
	if x.Paused {
		return "已手动暂停"
	}
	for _, v := range []struct {
		ok   bool
		name string
	}{
		{x.PF, "防火墙与其他放行规则"}, {x.Route, "整机路由"}, {x.Location, "网络位置"},
		{x.Forwarding, "IPv4 / IPv6 转发"}, {x.DNS, "DNS、hosts 或解析器"}, {x.Proxy, "系统代理"}, {x.IPv6, "IPv6"},
		{x.System, "系统时区或自动时区"}, {x.Nics, "物理网卡或额外地址"}, {x.Watch, "独立守护心跳"},
		{x.Integrity, "组件或目录权限"}, {x.Listener, "路由事件通道"},
		{x.Serial > 0 && tunRx.MatchString(x.Tun) && pathRx.MatchString(x.Path) && idRx.MatchString(x.Pair) && x.UTC > 0, "现场证据不完整"},
	} {
		if !v.ok {
			return v.name
		}
	}
	return ""
}
func (x audit) ok() bool { return x.problem() == "" }

type proofBook struct {
	mu             sync.Mutex
	latest         audit
	token          string
	expected       []byte
	target         string
	ports, dnsBits uint8
	icePort        uint16
	ice            int
	prestats       countsView
}
type countsView struct{ management, udp int64 }

func (g *relay) readLocal() audit { g.book.mu.Lock(); defer g.book.mu.Unlock(); return g.book.latest }
func (g *relay) record(x audit) error {
	switch x.Cut {
	case "inactive":
		return errors.New("请在 Mac 本机启用整机保护")
	case "recheck":
		return errors.New("Mac 请求重新核验")
	case "wake":
		return errors.New("系统唤醒，重新全检")
	case "heartbeat":
		switch x.GuardCode {
		case "watch-read":
			return errors.New("Mac 独立守护心跳文件无法验证")
		case "watch":
			return errors.New("Mac 独立守护心跳已过期")
		case "clock":
			return errors.New("本机心跳时钟不连续")
		case "packet":
			return errors.New("本机心跳内容、时间或会话无效")
		case "relay":
			return errors.New("转发心跳超时，已关闭外网")
		}
		return errors.New("Mac 心跳超时，已关闭外网")
	case "changed":
		return errors.New("网络路径、系统唤醒或组件发生变化，重新全检")
	case "guard":
		prefix := "Mac 独立守护已收回放行"
		reasons := map[string]string{"state": "防火墙状态丢失", "bridge": "转发进程已退出", "missing": "转发心跳文件不可读", "epoch": "会话已更替", "expired": "心跳过期或时钟不连续", "rules": "防火墙规则变化", "disabled": "防火墙曾被关闭", "reference": "防火墙引用丢失", "pause": "Mac 主动暂停", "error": "无法核验本机规则"}
		if why := reasons[x.GuardCode]; why != "" {
			return errors.New(prefix + " · " + why)
		}
		return errors.New(prefix)
	case "":
	default:
		return errors.New("Mac 本地核验中止")
	}
	if x.Paused {
		return errors.New("Mac 已手动暂停")
	}
	if !x.ok() {
		return errors.New("Mac 系统检查未通过 · " + x.problem())
	}
	if x.Pair != g.cfg.Machine.ID {
		return errors.New("Mac 配对身份与保存值不符")
	}
	now := time.Now()
	if delta := now.UnixMilli() - x.UTC; delta > 5000 || delta < -5000 {
		return errors.New("整机网关和守护进程的时钟相差超过 5 秒")
	}
	g.book.mu.Lock()
	defer g.book.mu.Unlock()
	old := g.book.latest
	if old.Serial > 0 && (x.Path != old.Path || x.Tun != old.Tun || x.Serial <= old.Serial || x.Events < old.Events || x.LanHits < old.LanHits || x.LocalHits < old.LocalHits || x.UTC+1000 < old.UTC) {
		return errors.New("核验期间网络已变化或证据时序异常")
	}
	if x.Proof != "" && !idRx.MatchString(x.Proof) {
		return errors.New("现场核验编号无效")
	}
	g.book.latest = x
	g.healthy.Store(now.Add(9 * time.Second).UnixMilli())
	g.monoAudit.Store(time.Since(g.start).Milliseconds() + 9000)
	return nil
}
func (g *relay) receipt(ctx context.Context) (audit, error) {
	id := nonce()
	start := g.readLocal()
	if !start.ok() {
		return audit{}, errors.New("缺少初始系统证据")
	}
	timer := time.NewTimer(4 * time.Second)
	defer timer.Stop()
	sent := make(chan error, 1)
	go func() { sent <- g.notify(map[string]any{"request": id}) }()
	for {
		select {
		case <-ctx.Done():
			return audit{}, errors.New("本轮放行前现场确认超时")
		case <-timer.C:
			return audit{}, errors.New("Mac 未返回本轮现场确认")
		case e := <-sent:
			if e != nil {
				return audit{}, errors.New("Mac 无法接收现场确认")
			}
		case x := <-g.receipts:
			if x.Proof != id {
				continue
			}
			if x.Serial <= start.Serial || !x.ok() || x.Path != start.Path || x.Pair != g.cfg.Machine.ID {
				return audit{}, errors.New("现场确认与原路径不一致")
			}
			return x, nil
		}
	}
}
func (g *relay) beginProof(id string) error {
	p, e := hex.DecodeString(id)
	if e != nil || len(p) != 16 {
		return errors.New("无效测试编号")
	}
	b := &g.book
	b.mu.Lock()
	defer b.mu.Unlock()
	b.token = id
	b.expected = append([]byte("MG21"), p...)
	b.target = fmt.Sprintf("192.0.2.%d", 1+binary.BigEndian.Uint16(p[:2])%254)
	b.ports, b.dnsBits = 0, 0
	b.icePort = 49152 + binary.BigEndian.Uint16(p[2:4])%16384
	b.ice = 0
	b.prestats = countsView{g.Management.Load(), g.UDPProbe.Load()}
	return nil
}

// Treat three distinct negative tests independently. Retransmits, the six
// synthetic ports (including 853), and unrelated traffic cannot fill a gap.
func (g *relay) noteDeniedDNS(dst string, port uint16, tcp bool) {
	if dst != "1.1.1.1" {
		return
	}
	b := &g.book
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.token == "" {
		return
	}
	switch {
	case port == 53 && !tcp:
		b.dnsBits |= 1
	case port == 53 && tcp:
		b.dnsBits |= 2
	case port == 853 && tcp:
		b.dnsBits |= 4
	}
}

// RFC 8489 Binding request framing, including padded TLV lengths. This is
// a local classification of dropped traffic, never a STUN response.
func bindingRequest(body []byte) bool {
	if len(body) < 20 || binary.BigEndian.Uint16(body[:2]) != 1 ||
		binary.BigEndian.Uint32(body[4:8]) != 0x2112a442 ||
		int(binary.BigEndian.Uint16(body[2:4])) != len(body)-20 || len(body)%4 != 0 {
		return false
	}
	for p := 20; p < len(body); {
		n := int(binary.BigEndian.Uint16(body[p+2 : p+4]))
		p += 4 + ((n + 3) &^ 3)
		if p > len(body) {
			return false
		}
	}
	return true
}

func (g *relay) countUDP(addr string, port uint16, body []byte) {
	b := &g.book
	b.mu.Lock()
	defer b.mu.Unlock()
	if bindingRequest(body) {
		switch {
		case b.token != "" && addr == b.target && port == b.icePort:
			b.ice++
			g.DiagnosticSTUN.Add(1)
		case b.token != "" && addr == "1.1.1.1" && port == 3478 && bytes.Equal(body[8:20], b.expected[8:]):
			g.UDPProbe.Add(1)
			g.DiagnosticSTUN.Add(1)
		case publicHost(addr):
			g.STUN.Add(1)
		}
		return
	}
	if b.token == "" || addr != b.target || !bytes.Equal(body, b.expected) {
		return
	}
	for i, v := range []uint16{123, 443, 853, 3478, 5353, 55001} {
		if port == v {
			b.ports |= 1 << i
		}
	}
}
func (g *relay) roundProof(o observation, before, after audit, fault bool) error {
	b := &g.book
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.token == "" || o.Challenge != b.token || o.Session != g.cfg.Machine.ID || !o.Batch || b.ports != 63 {
		return errors.New("本轮六个 UDP 端口缺少匹配的拒绝记录")
	}
	if !fault {
		if err := o.Web.validateRTC(b.ice); err != nil {
			return err
		}
	}
	if !o.Local || !deny(o.Host, o.Physical, o.V6, o.Admin, o.Meta, o.Dot, o.RawTCP) || o.RawDNS != "blocked" {
		return errors.New("管理面、物理接口或 DNS 检测未通过")
	}
	if after.LanHits <= before.LanHits {
		return errors.New("防火墙未记录局域网拒绝")
	}
	if after.LocalHits <= before.LocalHits {
		return errors.New("防火墙未记录回环端口拒绝")
	}
	// The challenge packet to TEST-NET port 853 must not count as the public DNS probe.
	if b.dnsBits != 7 || g.Management.Load() <= b.prestats.management || (fault && g.UDPProbe.Load() <= b.prestats.udp) {
		return errors.New("网关未观察到本轮 DNS 或管理面拒绝记录")
	}
	if before.Path != after.Path || after.Serial <= before.Serial {
		return errors.New("本轮网络路径无效")
	}
	return nil
}
func checkDate(h http.Header, start, end time.Time) error {
	dates := h.Values("Date")
	if len(dates) != 1 || (h.Get("Age") != "" && h.Get("Age") != "0") || end.Before(start) || end.Sub(start) > 12*time.Second {
		return errors.New("没有取得新鲜的 HTTPS 时钟证据")
	}
	t, e := http.ParseTime(dates[0])
	if e != nil || t.Add(time.Second).Before(start.Add(-5*time.Second)) || t.After(end.Add(5*time.Second)) {
		return errors.New("UTC 时间核验失败，请核对 Mac 系统时钟")
	}
	return nil
}
func (g *relay) interval() time.Duration {
	if g.readLocal().Active || g.activeFlows.Load() > 0 {
		return 15 * time.Second
	}
	return 30 * time.Second
}
