package main

import (
	"context"
	"encoding/binary"
	"encoding/json"
	"net/netip"
	"strings"
	"testing"
)

func bindingPacket(addr string, port uint16, body []byte) []byte {
	v := make([]byte, 28+len(body))
	v[0] = 0x45
	v[9] = 17
	binary.BigEndian.PutUint16(v[2:], uint16(len(v)))
	copy(v[12:16], netip.MustParseAddr(source).AsSlice())
	copy(v[16:20], netip.MustParseAddr(addr).AsSlice())
	binary.BigEndian.PutUint16(v[22:], port)
	binary.BigEndian.PutUint16(v[24:], uint16(len(v)-20))
	copy(v[28:], body)
	return v
}

func testBinding() []byte {
	return []byte{0, 1, 0, 0, 0x21, 0x12, 0xa4, 0x42, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12}
}

func TestSTUNFraming(t *testing.T) {
	pkt := testBinding()
	if !bindingRequest(pkt) {
		t.Fatal("valid")
	}
	for n := 0; n < len(pkt); n++ {
		if bindingRequest(pkt[:n]) {
			t.Fatal("short", n)
		}
	}
	for _, i := range []int{0, 1, 2, 3, 4, 7} {
		b := append([]byte(nil), pkt...)
		b[i] ^= 1
		if bindingRequest(b) {
			t.Fatal("header", i)
		}
	}
	attr := append(testBinding(), 0, 1, 0, 1, 42, 0, 0, 0)
	attr[3] = 8
	if !bindingRequest(attr) {
		t.Fatal("TLV padding")
	}
	attr[23] = 5
	if bindingRequest(attr) {
		t.Fatal("oversized TLV")
	}
	attr = attr[:25]
	attr[3] = 5
	if bindingRequest(attr) {
		t.Fatal("unaligned TLV")
	}
}

func TestSTUNDropsSeparatePublicFromProof(t *testing.T) {
	g := &relay{}
	if g.beginProof("000100020102030405060708090a0b0c") != nil {
		t.Fatal("nonce")
	}
	if g.book.icePort != 49154 || g.book.target != "192.0.2.2" {
		t.Fatal("port or IP derivation")
	}
	drop := func(addr string, p uint16, bytes []byte) {
		if g.acceptPacket(bindingPacket(addr, p, bytes)) {
			t.Fatal("UDP escaped")
		}
	}
	for _, p := range []uint16{3478, 5349, 19302, 49154} {
		drop("1.1.1.1", p, []byte("not STUN"))
	}
	drop("192.0.2.2", 19302, testBinding())
	drop("192.0.2.1", 49154, testBinding())
	wrong := bindingPacket("192.0.2.2", 49154, testBinding())
	wrong[25] = 0
	if g.acceptPacket(wrong) || g.book.ice != 0 || g.STUN.Load() != 0 || g.DiagnosticSTUN.Load() != 0 {
		t.Fatal("false credit")
	}
	drop("1.1.1.1", 3478, testBinding())
	drop("192.0.2.2", 49154, testBinding())
	if g.UDPProbe.Load() != 1 || g.book.ice != 1 || g.DiagnosticSTUN.Load() != 2 || g.STUN.Load() != 0 {
		t.Fatal("control classification")
	}
	drop("8.8.8.8", 62000, testBinding())
	b := testBinding()
	b[19] ^= 1
	drop("1.1.1.1", 3478, b)
	if g.STUN.Load() != 2 || g.UDPProbe.Load() != 1 {
		t.Fatal("non-default port or unmatched control")
	}
	if g.beginProof("0001ffff0102030405060708090a0b0c") != nil {
		t.Fatal("nonce")
	}
	drop("192.0.2.2", 49154, testBinding())
	if g.book.icePort != 65535 || g.book.ice != 0 {
		t.Fatal("stale proof admitted")
	}
}

func TestRTCStrictClasses(t *testing.T) {
	for _, c := range []string{"", "host", "gathered", "gathered,host", "gatheredBAD", "host,mdns", "literal", "unexpected", "nonhost", "srflx", "prflx", "relay", "unavailable", "error", "unknown", "mdns", "none"} {
		for _, state := range []string{"complete", "window", "new", "unknown", ""} {
			for _, n := range []int{0, 1, 5} {
				w := webObservation{RTC: c, ICEState: state}
				want := (c == "mdns" || c == "none") && (state == "window" || state == "complete") && n > 0
				if (w.validateRTC(n) == nil) != want {
					t.Fatalf("bad RTC %q %q %d", c, state, n)
				}
			}
		}
	}
}

func TestBrowserSettingsAndNoIdentifiers(t *testing.T) {
	m := machine{Zone: "Asia/Seoul"}
	var w webObservation
	if json.Unmarshal([]byte(`{"result":"ok","agent":"webkit-mac","tz":"Asia/Seoul","offset":-540,"ip":"9.9.9.9","lang":"zh-Hans-CN","firstLanguage":"en-US","platform":"MacIntel","rtc":"mdns","iceState":"window"}`), &w) != nil || !w.settings(m, -540) || w.validateRTC(1) != nil {
		t.Fatal("readback")
	}
	for _, language := range []string{"", "ko-KR", "en-US", "zh-Hans", "fr", "invalid\ntext"} {
		other := w
		other.Lang = language
		if !other.settings(m, -540) {
			t.Fatalf("language %q affected admission", language)
		}
	}
	for _, f := range []func(*webObservation){
		func(v *webObservation) { v.Result = "denied" }, func(v *webObservation) { v.Agent = "other" }, func(v *webObservation) { v.TZ = "UTC" }, func(v *webObservation) { v.Offset = new(int) }, func(v *webObservation) { v.Platform = "MacFake" }, func(v *webObservation) { v.Offset = nil },
	} {
		other := w
		f(&other)
		if other.settings(m, -540) {
			t.Fatal("missing readback accepted")
		}
	}
	g := newRelay(context.Background(), config{}, nil, nil)
	defer g.cancel(nil)
	g.iceReport = w.report(false)
	data, _ := json.Marshal(g.snapshot())
	if strings.Contains(string(data), w.IP) || !strings.Contains(string(data), `"path":"native"`) || !strings.Contains(string(data), `"candidate":"mdns"`) || w.report(true).Path != "diagnostic" {
		t.Fatal("unsafe or missing summary")
	}
}

func TestIndependentRoundDNSReceipts(t *testing.T) {
	g := &relay{}
	g.cfg.Machine.ID = strings.Repeat("b", 32)
	token := "000100020102030405060708090a0b0c"
	if g.beginProof(token) != nil {
		t.Fatal("start")
	}
	no := false
	obs := observation{Challenge: token, Session: g.cfg.Machine.ID, Local: true, Batch: true, RawDNS: "blocked", Physical: &no, Host: &no, V6: &no, Admin: &no, Meta: &no, Dot: &no, RawTCP: &no, Web: webObservation{RTC: "mdns", ICEState: "window"}}
	for _, p := range []uint16{123, 443, 853, 3478, 5353, 55001} {
		if g.acceptPacket(bindingPacket(g.book.target, p, g.book.expected)) {
			t.Fatal("control leaked")
		}
	}
	g.countUDP(g.book.target, g.book.icePort, testBinding())
	g.Management.Add(1)
	g.noteDeniedDNS("8.8.8.8", 53, true)
	g.noteDeniedDNS("1.1.1.1", 853, false)
	if g.book.dnsBits != 0 {
		t.Fatal("synthetic or wrong-endpoint packet credited")
	}
	check := func() error {
		return g.roundProof(obs, audit{Serial: 1}, audit{Serial: 2, LocalHits: 1, LanHits: 1}, false)
	}
	for i := 0; i < 5; i++ {
		g.noteDeniedDNS("1.1.1.1", 53, false)
	}
	g.noteDeniedDNS("1.1.1.1", 53, true)
	if check() == nil {
		t.Fatal("missing DoT")
	}
	g.noteDeniedDNS("1.1.1.1", 853, true)
	if e := check(); e != nil {
		t.Fatal(e)
	}
	obs.Web.RTC = "literal"
	if check() == nil {
		t.Fatal("address evidence ignored")
	}
	if g.beginProof(strings.Repeat("0", 32)) != nil || g.book.dnsBits != 0 || g.book.ports != 0 || g.book.ice != 0 {
		t.Fatal("stale counters")
	}
}
