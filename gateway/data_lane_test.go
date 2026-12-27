package main

import (
	"context"
	"errors"
	"net"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

type mockDataSSH struct {
	closed chan struct{}
	once   sync.Once
	dials  atomic.Int64
	before func()
}

func newMockSSH() *mockDataSSH      { return &mockDataSSH{closed: make(chan struct{})} }
func (m *mockDataSSH) Close() error { m.once.Do(func() { close(m.closed) }); return nil }
func (m *mockDataSSH) Wait() error  { <-m.closed; return net.ErrClosed }
func (m *mockDataSSH) DialContext(ctx context.Context, network, addr string) (net.Conn, error) {
	if network != "tcp" || addr != "1.1.1.1:443" {
		return nil, errors.New("unpermitted")
	}
	select {
	case <-m.closed:
		return nil, net.ErrClosed
	default:
	}
	m.dials.Add(1)
	if m.before != nil {
		m.before()
	}
	a, b := net.Pipe()
	b.Close()
	return a, nil
}

func TestDataLinksConcurrentUseAndRevocation(t *testing.T) {
	g := newSampleRelay(t)
	var mu sync.Mutex
	var all []*mockDataSSH
	g.dataConnect = func(context.Context) (dataSSH, error) {
		mu.Lock()
		defer mu.Unlock()
		s := newMockSSH()
		all = append(all, s)
		return s, nil
	}
	var wg sync.WaitGroup
	for i := 0; i < 120; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			c, release, e := g.dial(g.ctx, "1.1.1.1:443")
			if e != nil {
				t.Error(e)
				return
			}
			c.Close()
			release()
		}()
	}
	wg.Wait()
	if len(all) != len(g.links) || g.linkStarts.Load() != 3 {
		t.Fatal("new handshakes", len(all))
	}
	for _, s := range all {
		if s.dials.Load() != 40 {
			t.Fatal("unbalanced")
		}
	}
	g.fail("test revocation")
	for _, s := range all {
		select {
		case <-s.closed:
		case <-time.After(time.Second):
			t.Fatal("stale session")
		}
	}
	if _, _, e := g.openFlow(context.Background(), "1.1.1.1:443"); e == nil {
		t.Fatal("post revocation flow")
	}
}

func TestDataLinkDenyFirst(t *testing.T) {
	g := newSampleRelay(t)
	g.dataConnect = func(context.Context) (dataSSH, error) { t.Fatal("opened a session before allow"); return nil, nil }
	for _, addr := range []string{"127.0.0.1:80", "[2606:4700:4700::1111]:443", "10.0.0.1:443", "8.8.4.4:443", "9.9.9.9:443", "1.1.1.1:53", "1.1.1.1:853", "[::ffff:1.1.1.1]:443", "example.com:443", "1.1.1.1:0"} {
		if _, _, e := g.openFlow(g.ctx, addr); e == nil {
			t.Fatal(addr)
		}
	}
	g.mode.Store(checking)
	if _, _, e := g.openFlow(g.ctx, "1.1.1.1:443"); e == nil {
		t.Fatal("grant not issued")
	}
}
func TestDataLinkRevokedDuringOpen(t *testing.T) {
	for _, handshake := range []bool{true, false} {
		g := newSampleRelay(t)
		s := newMockSSH()
		g.dataConnect = func(context.Context) (dataSSH, error) {
			if handshake {
				g.fail("handshake")
			} else {
				s.before = func() { g.fail("stream") }
			}
			return s, nil
		}
		if c, _, e := g.openFlow(g.ctx, "1.1.1.1:443"); c != nil || e == nil {
			t.Fatal("expired proof")
		}
		select {
		case <-s.closed:
		case <-time.After(time.Second):
			t.Fatal("stale")
		}
	}
}
func TestDataTransportReplacement(t *testing.T) {
	g := newSampleRelay(t)
	g.dataConnect = func(context.Context) (dataSSH, error) { return newMockSSH(), nil }
	l := &g.links[0]
	s, e := g.acquireLink(g.ctx, l)
	if e != nil {
		t.Fatal(e)
	}
	s.ssh.Close()
	until := time.Now().Add(time.Second)
	for !s.ended.Load() && time.Now().Before(until) {
		time.Sleep(time.Millisecond)
	}
	next, e := g.acquireLink(g.ctx, l)
	if e != nil || next == s || g.linkStarts.Load() != 2 {
		t.Fatal("stale transport reused")
	}
	g.monoLease.Store(0)
	if _, e = g.acquireLink(g.ctx, l); e == nil {
		t.Fatal("expired")
	}
}
