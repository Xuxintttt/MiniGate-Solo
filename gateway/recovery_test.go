package main

import (
	"context"
	"github.com/miekg/dns"
	"sync/atomic"
	"testing"
	"time"
)

func TestRepairRequiresRepeatedNegativesAndPositiveTunnel(t *testing.T) {
	for _, mode := range []string{"repair", "all empty", "normal", "intermittent", "ambiguous", "no tunnel", "lost grant", "recovered before HUP", "signal failed", "persistent", "stopped", "canceled"} {
		t.Run(mode, func(t *testing.T) {
			g := newSampleRelay(t)
			lease, mono := g.until.Load(), g.monoLease.Load()
			ctx, cancel := context.WithCancel(g.ctx)
			defer cancel()
			var calls, refresh, checked atomic.Int32
			care := dnsCare{
				ready: func() bool { return mode != "stopped" },
				system: func(host string) lookupState {
					if host != "chatgpt.com" && mode != "all empty" {
						return publicAnswer
					}
					k := calls.Add(1)
					if mode == "ambiguous" {
						return unknownAnswer
					}
					if mode == "intermittent" && k%2 == 0 {
						return unknownAnswer
					}
					if mode == "normal" || (mode == "recovered before HUP" && k >= 3) {
						return publicAnswer
					}
					if refresh.Load() > 0 && mode != "persistent" && mode != "signal failed" {
						return publicAnswer
					}
					return emptyAnswer
				},
				tunnel: func(host string) bool {
					if calls.Load() < 2 {
						t.Error("tunnel queried before repeat failure")
					}
					checked.Add(1)
					if mode == "lost grant" {
						g.mode.Store(locked)
					}
					if mode == "canceled" {
						cancel()
					}
					return mode != "no tunnel"
				},
				refresh: func() bool {
					if !g.available() || checked.Load() < 1 || calls.Load() < 3 {
						t.Error("premature repair")
					}
					refresh.Add(1)
					return mode != "signal failed"
				},
			}
			g.warmup(ctx, care, []time.Duration{0, 0, 0, 0, 0})
			var want, done, ok int64
			switch mode {
			case "repair", "all empty":
				want, done, ok = 1, 1, 1
			case "persistent":
				want, done = 1, 1
			case "signal failed":
				want = 1
			}
			if int64(refresh.Load()) != want || g.dnsRefreshes.Load() != done || g.dnsRecoveries.Load() != ok {
				t.Fatal("refresh counts", refresh.Load(), g.dnsRefreshes.Load(), g.dnsRecoveries.Load())
			}
			if g.until.Load() != lease || g.monoLease.Load() != mono {
				t.Fatal("lease changed")
			}
			if mode == "stopped" && calls.Load() != 0 {
				t.Fatal("queried inactive app")
			}
		})
	}
}
func TestCacheRepairOnlyUsesFilteredTunnelAnswers(t *testing.T) {
	for _, item := range []struct {
		rr string
		ok bool
	}{
		{"chatgpt.com. 11 IN A 93.184.216.34", true},
		{"wrong.example. 11 IN A 93.184.216.34", false},
		{"chatgpt.com. 11 IN A 192.168.0.111", false},
		{"chatgpt.com. 11 IN A 9.9.9.9", false},
		{"chatgpt.com. 11 IN A 8.8.4.4", false},
		{"chatgpt.com. 11 IN A 127.0.0.1", false},
		{"chatgpt.com. 11 IN AAAA ::1", false},
		{"chatgpt.com. 11 IN CNAME other.example.", false},
		{"", false},
	} {
		g := testRelay(t, func(g *relay, q *dns.Msg) *dns.Msg {
			if item.rr == "" {
				return new(dns.Msg).SetRcode(q, dns.RcodeNameError)
			}
			return mockReply(t, q, item.rr)
		})
		if g.tunnelAnswer("chatgpt.com") != item.ok {
			t.Errorf("bad response for %q", item.rr)
		}
	}
	g := testRelay(t, nil)
	if g.tunnelAnswer("unrelated.example") {
		t.Fatal("unknown host")
	}
	g.mode.Store(checking)
	if g.tunnelAnswer("chatgpt.com") {
		t.Fatal("request in protected transition")
	}
}
