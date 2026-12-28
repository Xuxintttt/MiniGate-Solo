package main

import (
	"testing"
	"time"
)

func TestRenewalDue(t *testing.T) {
	for _, tc := range []struct {
		name            string
		active          bool
		wall, mono, due time.Duration
	}{
		{"active", true, 40, 40, 15},
		{"idle", false, 55, 55, 30},
		{"active to idle", false, 40, 40, 18},
		{"idle to active", true, 55, 55, 15},
		{"wall earlier", false, 35, 55, 13},
		{"monotonic earlier", false, 55, 34, 12},
	} {
		t.Run(tc.name, func(t *testing.T) {
			g := newSampleRelay(t)
			completed := g.start.Add(7 * time.Minute)
			if tc.active {
				g.activeFlows.Store(1)
			}
			wall := completed.Add(tc.wall * time.Second).UnixMilli()
			mono := completed.Add(tc.mono * time.Second).Sub(g.start).Milliseconds()
			g.until.Store(wall)
			g.monoLease.Store(mono)
			due := completed.Add(tc.due * time.Second)
			if g.renewalDue(due.Add(-time.Millisecond), completed) || !g.renewalDue(due, completed) {
				t.Fatalf("expected transition at %v", due.Sub(completed))
			}
			if g.until.Load() != wall || g.monoLease.Load() != mono {
				t.Fatal("the scheduler changed the grant")
			}
		})
	}
}

func TestSlowRenewalDoesNotLoop(t *testing.T) {
	g := newSampleRelay(t)
	g.activeFlows.Store(1)
	completed := g.start.Add(19 * time.Second)
	g.until.Store(completed.Add(40 * time.Second).UnixMilli())
	g.monoLease.Store((59 * time.Second).Milliseconds())
	if g.renewalDue(completed, completed) || g.renewalDue(completed.Add(time.Second), completed) {
		t.Fatal("a queued tick must not renew immediately after a slow success")
	}
	if !g.renewalDue(completed.Add(15*time.Second), completed) {
		t.Fatal("active cadence lost")
	}
	g.monoLease.Store(0)
	if !g.renewalDue(completed, completed) || g.available() {
		t.Fatal("expired lease was not kept closed")
	}
}
