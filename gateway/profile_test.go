package main

import (
	"context"
	"encoding/json"
	"slices"
	"strings"
	"testing"
	"time"
)

func TestCredentialSelection(t *testing.T) {
	slot := strings.Repeat("af09", 8)
	for _, tc := range []struct {
		slot string
		want []string
	}{
		{"", []string{installation + "/KeyBox", "fetch"}},
		{slot, []string{installation + "/NodeBox", "fetch", slot}},
	} {
		cmd, err := credentialCommand(context.Background(), tc.slot)
		if err != nil || !slices.Equal(cmd.Args, tc.want) {
			t.Fatal("wrong credential selection")
		}
	}
	for _, v := range []string{"abc", slot[:31], slot + "a", strings.ToUpper(slot), slot + "\n", strings.Repeat("g", 32), "../KeyBox"} {
		if cmd, err := credentialCommand(context.Background(), v); err == nil || cmd != nil {
			t.Errorf("invalid slot %q accepted", v)
		}
	}
}

func TestProfileCountryAndZone(t *testing.T) {
	r := record{Mode: "cage", Port: 22, Host: entryIP, Exit: expectedExit, ServerUser: "sample", ServerKey: "SHA256:" + strings.Repeat("A", 43), Country: "KR"}
	if r.checkServer() != nil {
		t.Fatal("legacy profile without machine country rejected")
	}
	r.Machine.Country = "JP"
	if r.checkServer() == nil {
		t.Fatal("keychain country mismatch allowed")
	}
	r.Country = "JP"
	if r.checkServer() != nil {
		t.Fatal("configured JP profile rejected")
	}
	for _, mutate := range []func(*record){
		func(v *record) { v.Mode = "standard" },
		func(v *record) { v.Port = 2222 },
		func(v *record) { v.ServerKey = "" },
	} {
		s := r
		mutate(&s)
		if s.checkServer() == nil {
			t.Fatal("server restrictions relaxed")
		}
	}
	for _, code := range []string{"CN", "ZZ", "XX", "", "JP ", "jp", "JPN", "QZ", "Z1"} {
		if allowedCountry(code) {
			t.Errorf("invalid or prohibited country %q admitted", code)
		}
	}
	for _, zone := range []string{"Local", "", "/etc/localtime", "Asia/../Seoul", "Asia/Imaginary"} {
		if _, err := configuredZone(zone); err == nil {
			t.Errorf("invalid zone %q accepted", zone)
		}
	}
	winter := time.Date(2025, 1, 1, 12, 0, 0, 0, time.UTC).UnixMilli()
	summer := time.Date(2025, 7, 1, 12, 0, 0, 0, time.UTC).UnixMilli()
	if !zoneOffsetMatches("Asia/Seoul", winter, -540) || zoneOffsetMatches("Asia/Seoul", winter, -480) ||
		!zoneOffsetMatches("America/New_York", winter, 300) || !zoneOffsetMatches("America/New_York", summer, 240) {
		t.Fatal("UTC offset verification failed")
	}
}

func TestObservedCountryAndDisplay(t *testing.T) {
	c := config{Mode: "cage", Country: "JP", Target: expectedExit, Machine: machine{Zone: "Asia/Tokyo"}}
	ok := "ip=" + expectedExit + "\nloc=JP\n"
	country, err := c.observedCountry(ok)
	if err != nil || country != "JP" {
		t.Fatal("matching observation rejected")
	}
	for _, trace := range []string{"", "ip=" + expectedExit, ok + "loc=JP\n", ok + "ip=" + expectedExit, "ip=" + entryIP + "\nloc=JP", "ip=" + expectedExit + "\nloc=KR"} {
		if value, err := c.observedCountry(trace); err == nil || value != "" {
			t.Errorf("invalid observation %q accepted", trace)
		}
	}
	g := newRelay(context.Background(), c, nil, nil)
	defer g.cancel(nil)
	w := webObservation{IP: expectedExit, TZ: "Asia/Tokyo", Lang: "zh-Hans-CN"}
	g.observed = measuredExit(w, country)
	assertBlank := func() {
		t.Helper()
		status := g.snapshot()
		for _, key := range []string{"exitMasked", "zone", "country", "language", "description"} {
			if status[key] != "" {
				t.Errorf("inactive session published %s", key)
			}
		}
	}
	assertBlank()
	g.mode.Store(checking)
	assertBlank()
	g.healthy.Store(time.Now().Add(time.Minute).UnixMilli())
	g.monoAudit.Store(60000)
	g.until.Store(time.Now().Add(time.Minute).UnixMilli())
	g.monoLease.Store(60000)
	g.mode.Store(opened)
	status := g.snapshot()
	data, _ := json.Marshal(status)
	if strings.Contains(string(data), expectedExit) || status["description"] != "9.9.•••.9  /  JP  /  Asia/Tokyo  /  zh-Hans-CN  /  双层规则" ||
		status["language"] != w.Lang || status["zone"] != w.TZ || status["country"] != country || status["exitMasked"] != "9.9.•••.9" {
		t.Fatal("unexpected published observation", status["description"])
	}
	for _, lang := range []string{"", "zh\ntext", "en / JP", strings.Repeat("x", 100)} {
		w.Lang = lang
		if measuredExit(w, country).language != "未知" {
			t.Error("display allowed invalid language")
		}
	}
	g.fail("lease revoked")
	assertBlank()
}
