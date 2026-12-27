package main

import (
	"context"
	"encoding/binary"
	dm "golang.org/x/net/dns/dnsmessage"
	"mini.gateway/guard/exitpolicy"
	"net/netip"
	"strings"
	"testing"
	"time"
)

const expectedExit = "9.9.9.9"
const entryIP = "8.8.4.4"

var example = config{Server: login{Host: entryIP, Port: 22}, Target: expectedExit}

func TestExactExit(t *testing.T) {
	if !example.fixed(expectedExit) {
		t.Fatal("missing expected proof")
	}
	for _, ip := range []string{"114.114.114.114", entryIP, "::ffff:" + expectedExit, expectedExit + "\n1.1.1.1", "127.0.0.1", "", "::", "10.1.1.1"} {
		if example.fixed(ip) {
			t.Errorf("accepted unexpected observation")
		}
	}
}
func TestRegion(t *testing.T) {
	if s, _ := exitpolicy.CheckExitCountry(expectedExit, nil); s != exitpolicy.Unknown {
		t.Fatal("missing location allowed")
	}
	if s, _ := exitpolicy.CheckExitCountry(expectedExit, &exitpolicy.Location{IP: expectedExit, CountryCode: "KR"}); s != exitpolicy.Passed {
		t.Fatal("exit not recognized")
	}
	for _, v := range []string{"114.114.114.114", "223.5.5.5", "192.168.0.1"} {
		if s, _ := exitpolicy.CheckExitCountry(v, &exitpolicy.Location{IP: v, CountryCode: "KR"}); s == exitpolicy.Passed {
			t.Fatal("unexpected prefix")
		}
	}
}
func TestTargets(t *testing.T) {
	for _, a := range []string{"0.0.0.0", "127.0.0.2", "::1", "2001:db8::1", "100.64.0.2", "192.168.1.4", "172.31.33.4", "169.254.169.254", "10.0.0.1", "192.0.2.2", "198.19.77.1", "224.0.0.1", "255.255.255.255", entryIP, expectedExit, "localhost", "site.local", "bad.invalid"} {
		if example.permitted(a, 443) {
			t.Errorf("permitted %q", a)
		}
	}
	for _, p := range []uint16{0, 53, 853} {
		if example.permitted("1.1.1.1", p) {
			t.Errorf("port %d", p)
		}
	}
	for _, a := range []string{"1.1.1.1", "223.5.5.5", "8.8.8.8"} {
		if !example.permitted(a, 443) {
			t.Error("unnecessary destination restriction")
		}
	}
}
func TestLease(t *testing.T) {
	g := newRelay(context.Background(), config{}, nil, nil)
	defer g.cancel(nil)
	if g.available() || g.authorized(true) {
		t.Fatal("default open")
	}
	g.healthy.Store(time.Now().Add(time.Minute).UnixMilli())
	g.monoAudit.Store(9000)
	g.mode.Store(checking)
	if g.authorized(false) || !g.authorized(true) {
		t.Fatal("leaky check")
	}
	g.mode.Store(opened)
	if g.available() {
		t.Fatal("missing lease")
	}
	g.until.Store(time.Now().Add(55 * time.Second).UnixMilli())
	g.monoLease.Store(55000)
	if !g.available() {
		t.Fatal("valid lease")
	}
	g.monoAudit.Store(0)
	if g.available() {
		t.Fatal("stale audit")
	}
	g.monoAudit.Store(9000)
	g.monoLease.Store(0)
	if g.available() {
		t.Fatal("stale lease")
	}
	g.monoLease.Store(55000)
	g.until.Store(time.Now().Add(-time.Second).UnixMilli())
	if g.available() {
		t.Fatal("wall clock expiry")
	}
	g.until.Store(time.Now().Add(time.Minute).UnixMilli())
	g.fail("revoke")
	if g.available() || g.authorized(true) {
		t.Fatal("reopened")
	}
}
func TestPacketFilter(t *testing.T) {
	g := &relay{}
	udp := func(dst string, p uint16) []byte {
		b := make([]byte, 40)
		b[0] = 0x45
		b[9] = 17
		binary.BigEndian.PutUint16(b[2:], 40)
		copy(b[12:], netip.MustParseAddr(source).AsSlice())
		copy(b[16:], netip.MustParseAddr(dst).AsSlice())
		binary.BigEndian.PutUint16(b[22:], p)
		binary.BigEndian.PutUint16(b[24:], uint16(len(b)-20))
		return b
	}
	for i := 0; i < 65536; i++ {
		if g.acceptPacket(udp("1.1.1.1", uint16(i))) {
			t.Fatal(i)
		}
	}
	if g.STUN.Load() != 0 || g.DiagnosticSTUN.Load() != 0 || g.UDP.Load() != 65536 {
		t.Fatal("missing udp evidence")
	}
	b := udp(dnsIP, 53)
	if !g.acceptPacket(b) {
		t.Fatal("missing dns exception")
	}
	b[6] = 0x20
	if g.acceptPacket(b) {
		t.Fatal("fragment")
	}
	b[6] = 0
	b[12] = 127
	if g.acceptPacket(b) {
		t.Fatal("spoofed source")
	}
	b[0] = 0x60
	if g.acceptPacket(b) {
		t.Fatal("ipv6")
	}
	if g.acceptPacket(nil) {
		t.Fatal("empty")
	}
}
func TestLockedDNS(t *testing.T) {
	g := newRelay(context.Background(), config{}, nil, nil)
	defer g.cancel(nil)
	name, _ := dm.NewName("example.com.")
	q := dm.Message{Questions: []dm.Question{{Name: name, Type: dm.TypeA, Class: dm.ClassINET}}}
	b, _ := q.Pack()
	var r dm.Message
	if r.Unpack(g.answer(b)) != nil || r.RCode != dm.RCodeServerFailure {
		t.Fatal("closed DNS")
	}
	q.OpCode = 4
	b, _ = q.Pack()
	if g.answer(b) != nil {
		t.Fatal("opcode")
	}
	q.OpCode = 0
	q.Questions = append(q.Questions, q.Questions[0])
	b, _ = q.Pack()
	if g.answer(b) != nil {
		t.Fatal("duplicate questions")
	}
}
func TestNoIncompleteEvidence(t *testing.T) {
	a := audit{PF: true, Route: true, Location: true, Forwarding: true, DNS: true, Proxy: true, IPv6: true, System: true, Tun: "utun7", Serial: 1, Watch: true, Listener: true, Integrity: true, Nics: true, Path: strings.Repeat("a", 64), Pair: strings.Repeat("b", 32), UTC: time.Now().UnixMilli()}
	if !a.ok() {
		t.Fatal("valid audit")
	}
	for _, v := range []*bool{&a.PF, &a.Route, &a.Location, &a.Forwarding, &a.DNS, &a.Proxy, &a.IPv6, &a.System} {
		*v = false
		if a.ok() {
			t.Fatal("partial audit")
		}
		*v = true
	}
	a.Paused = true
	if a.ok() || deny(nil) {
		t.Fatal("pause or unknown")
	}
	if len(questions) != 11 {
		t.Fatal("missing safety checks")
	}
	ids := map[string]bool{}
	for _, x := range questions {
		if ids[x] || x == "" {
			t.Fatal("duplicate")
		}
		ids[x] = true
	}
}
func TestPolicyDrift(t *testing.T) {
	if example.rulesValid("table inet cage_residential {\naccept\n}") || example.rulesValid(strings.Repeat("accept\n", 20)) {
		t.Fatal("incomplete rules")
	}
	if !critical("检测到出口不一致，立即撤销") || !critical("公钥改变，拒绝连接") {
		t.Fatal("critical checks")
	}
}
