package main

import (
	"bytes"
	"context"
	"crypto/tls"
	"crypto/x509"
	"encoding/binary"
	"encoding/json"
	"errors"
	"golang.org/x/crypto/ssh"
	"io"
	"net"
	"sync"
	"syscall"
	"testing"
	"time"
)

func newSampleRelay(t *testing.T) *relay {
	t.Helper()
	g := newRelay(context.Background(), example, nil, nil)
	t.Cleanup(func() { g.cancel(context.Canceled) })
	g.mode.Store(opened)
	g.until.Store(time.Now().Add(40 * time.Second).UnixMilli())
	g.monoLease.Store(40000)
	g.healthy.Store(time.Now().Add(9 * time.Second).UnixMilli())
	g.monoAudit.Store(9000)
	return g
}

var mockBudget = []time.Duration{time.Second, time.Second, time.Second}

func TestRetryBeforeResponseDoesNotExtendGrant(t *testing.T) {
	g := newSampleRelay(t)
	until, mon := g.until.Load(), g.monoLease.Load()
	n := 0
	ip, err := g.sample(g.ctx, func(ctx context.Context, i int) (string, error) {
		n++
		if !g.available() || i != n-1 {
			t.Fatal("old grant lost during transient check")
		}
		if i == 0 {
			return "", &net.OpError{Op: "read", Err: syscall.ECONNRESET}
		}
		if i == 1 {
			return "", io.EOF
		}
		return g.verifySampleIP(expectedExit)
	}, mockBudget, 0)
	if err != nil || ip != expectedExit || n != 3 || g.SampleRetry.Load() != 2 || g.SampleRecovered.Load() != 1 || g.until.Load() != until || g.monoLease.Load() != mon {
		t.Fatal("invalid renewal semantics", n, err)
	}
}
func TestNoRetryForPolicyAndIdentityErrors(t *testing.T) {
	g := newSampleRelay(t)
	_, mismatch := g.verifySampleIP("1.1.1.1")
	for _, e := range []error{mismatch, errSettings, context.Canceled, tls.RecordHeaderError{}, x509.UnknownAuthorityError{}, x509.HostnameError{}, &ssh.OpenChannelError{Reason: ssh.Prohibited}, errors.New("invalid data"), errors.New("clock mismatch")} {
		n := 0
		_, got := g.sample(g.ctx, func(context.Context, int) (string, error) { n++; return "", e }, mockBudget, 0)
		if got == nil || n != 1 {
			t.Fatalf("retried an invalid result: %T", e)
		}
	}
}
func TestRetryBudgetAndExpiredGrant(t *testing.T) {
	g := newSampleRelay(t)
	calls := 0
	_, e := g.sample(g.ctx, func(context.Context, int) (string, error) { calls++; return "", context.DeadlineExceeded }, mockBudget, 0)
	if e == nil || calls != 3 || g.SampleRecovered.Load() != 0 {
		t.Fatal("accepted missing sample")
	}
	for _, which := range []string{"wall", "monotonic", "audit", "cancel", "locked"} {
		g := newSampleRelay(t)
		calls := 0
		_, e = g.sample(g.ctx, func(context.Context, int) (string, error) {
			calls++
			switch which {
			case "wall":
				g.until.Store(time.Now().UnixMilli())
			case "monotonic":
				g.monoLease.Store(0)
			case "audit":
				g.healthy.Store(0)
			case "cancel":
				g.cancel(context.Canceled)
			case "locked":
				g.mode.Store(locked)
			}
			return "", io.EOF
		}, mockBudget, 0)
		if e == nil || calls != 1 || g.available() {
			t.Fatal("permit survived", which)
		}
	}
}
func TestLateProbeResponseMustNotAuthorize(t *testing.T) {
	g := newSampleRelay(t)
	_, err := g.sample(g.ctx, func(ctx context.Context, i int) (string, error) {
		<-ctx.Done()
		return expectedExit, nil
	}, []time.Duration{time.Millisecond}, 0)
	if err == nil {
		t.Fatal("late response accepted")
	}
}

func TestFreshFlowRetryIsPreDataOnly(t *testing.T) {
	g := newSampleRelay(t)
	n := 0
	l, r := net.Pipe()
	defer r.Close()
	got, done, e := g.dialWithRetry(g.ctx, "tcp", func(context.Context, string) (net.Conn, func(), error) {
		n++
		if n == 1 {
			return nil, nil, errConnectTransient
		}
		return l, func() { l.Close() }, nil
	})
	if e != nil || got != l || n != 2 || g.DataConnectRetry.Load() != 1 || g.DataDialErrors.Load() != 0 {
		t.Fatal(n, e)
	}
	done()
	if n != 2 {
		t.Fatal("replayed a stream")
	}
}
func TestNeverRetryIdentityOrExpiredFlow(t *testing.T) {
	for _, fail := range []error{errors.New("公钥改变"), errors.New("SSH 身份验证被拒绝"), errSettings, errConnectTransient} {
		g := newSampleRelay(t)
		n := 0
		c, _, e := g.dialWithRetry(g.ctx, "tcp", func(context.Context, string) (net.Conn, func(), error) {
			n++
			if fail == errConnectTransient {
				g.monoLease.Store(0)
			}
			return nil, nil, fail
		})
		if c != nil || e == nil || n != 1 || g.DataDialErrors.Load() != 1 || g.DataConnectRetry.Load() != 0 {
			t.Fatal(n, e)
		}
	}
}

func TestFlowClosedOnLateGrant(t *testing.T) {
	g := newSampleRelay(t)
	clean := false
	l, r := net.Pipe()
	defer r.Close()
	got, _, e := g.dialWithRetry(g.ctx, "tcp", func(context.Context, string) (net.Conn, func(), error) {
		g.healthy.Store(0)
		return l, func() { clean = true }, nil
	})
	if got != nil || !clean || e == nil {
		t.Fatal("late flow connected")
	}
}

func TestResolverWarmupOnlyAfterFullGrant(t *testing.T) {
	for _, mode := range []int32{locked, checking, opened} {
		g := newSampleRelay(t)
		g.mode.Store(mode)
		var mu sync.Mutex
		calls := map[string]int{}
		g.warmup(g.ctx, dnsCare{ready: func() bool { return true }, system: func(host string) lookupState {
			mu.Lock()
			defer mu.Unlock()
			calls[host]++
			if host != "chatgpt.com" || calls[host] > 1 {
				return publicAnswer
			}
			return emptyAnswer
		}}, []time.Duration{0, 0, 0})
		if mode != opened && len(calls) > 0 {
			t.Fatal("queried while closed")
		}
		if mode == opened && (calls["chatgpt.com"] != 2 || len(calls) != 3 || calls[clientHosts[1]] != 1 || calls[clientHosts[2]] != 1 || g.warmResolved.Load() != 3 || g.warmRounds.Load() != 2) {
			t.Fatal(calls)
		}
	}
	g := newSampleRelay(t)
	g.warmup(g.ctx, dnsCare{ready: func() bool { return false }, system: func(string) lookupState { t.Error("client inactive"); return unknownAnswer }}, []time.Duration{0})
	if g.warmRounds.Load() != 0 {
		t.Fatal("app missing")
	}
	if !g.cfg.systemAnswer("name: example\nip_address: 8.8.8.8\n") || g.cfg.systemAnswer("ip_address: 127.0.0.1") || g.cfg.systemAnswer("no answer") || g.cfg.systemAnswer("ip_address: 8.8.8.8\nip_address: 192.168.0.5") {
		t.Fatal("unsafe DNS answer")
	}
}

type bufferCloser struct{ bytes.Buffer }

func (b *bufferCloser) Close() error { return nil }
func TestHeartbeatSeparateFromBlockedPacketPipe(t *testing.T) {
	g := newSampleRelay(t)
	rd, wr := io.Pipe()
	g.pipe = wr
	var control bufferCloser
	g.control = &control
	result := make(chan error, 1)
	go func() { result <- g.send(make([]byte, 1420)) }()
	first := make([]byte, 1)
	if _, err := io.ReadFull(rd, first); err != nil {
		t.Fatal(err)
	}
	done := make(chan error, 1)
	go func() { done <- g.notify(map[string]any{"beat": true}) }()
	select {
	case err := <-done:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(time.Second):
		t.Fatal("heartbeat waited for payload")
	}
	if _, err := io.CopyN(io.Discard, rd, 1421); err != nil {
		t.Fatal(err)
	}
	if err := <-result; err != nil {
		t.Fatal(err)
	}
	_ = rd.Close()
	_ = wr.Close()
	raw := control.Bytes()
	if len(raw) < 3 || int(binary.BigEndian.Uint16(raw)) != len(raw)-2 || string(raw[2:]) != "{\"beat\":true}" {
		t.Fatal("control frame corrupted")
	}
}
func TestConcurrentControlFrames(t *testing.T) {
	g := newSampleRelay(t)
	var control bufferCloser
	g.control = &control
	var group sync.WaitGroup
	for i := 0; i < 90; i++ {
		group.Add(1)
		go func(i int) {
			defer group.Done()
			if g.notify(map[string]int{"serial": i}) != nil {
				t.Error("notify failed")
			}
		}(i)
	}
	group.Wait()
	seen := map[int]bool{}
	for control.Len() > 0 {
		var n uint16
		if binary.Read(&control, binary.BigEndian, &n) != nil {
			t.Fatal("frame length")
		}
		d := map[string]int{}
		if json.Unmarshal(control.Next(int(n)), &d) != nil || seen[d["serial"]] {
			t.Fatal("bad frame")
		}
		seen[d["serial"]] = true
	}
	if len(seen) != 90 {
		t.Fatal("frame count")
	}
}
