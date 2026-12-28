package main

import (
	"bytes"
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"encoding/json"
	"errors"
	"golang.org/x/crypto/ssh"
	"net"
	"strings"
	"testing"
	"time"
)

func TestProgressBudgetCaps(t *testing.T) {
	for _, c := range []struct {
		at       time.Duration
		received int
		pinned   bool
		want     time.Duration
	}{
		{0, 0, false, 11}, {10, 0, false, 11}, {10, 15, false, 14}, {10, 1024, false, 16},
		{1, 1024, true, 15}, {14, 1900, true, 20}, {100, 4096, true, 20},
	} {
		if got := progressBudget(c.at*time.Second, c.received, c.pinned); got != c.want*time.Second {
			t.Fatal(c, got)
		}
	}
	a, b := net.Pipe()
	defer a.Close()
	defer b.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	w := &observedWire{Conn: a, start: time.Now(), record: newRecord()}
	if e := w.arm(ctx); e != nil {
		t.Fatal(e)
	}
	parent, _ := ctx.Deadline()
	w.acceptedKey()
	if !w.deadline.Equal(parent) {
		t.Fatal("extended caller deadline")
	}
	w.deadline = time.Now().Add(-time.Millisecond)
	prev := w.deadline
	w.progress(time.Now())
	if !w.deadline.Equal(prev) {
		t.Fatal("expired handshake was revived")
	}
}

// A throwaway loopback listener with in-memory keys. No account, SSH daemon,
// external address, remote command handler or production credentials involved.
func TestLocalHandshakeProgress(t *testing.T) {
	for _, which := range []string{"normal", "wrong_host", "refused", "no_response", "slow_authenticated", "cancelled"} {
		t.Run(which, func(t *testing.T) {
			if testing.Short() && (which == "slow_authenticated" || which == "no_response") {
				t.Skip("wall-clock cases")
			}
			t.Parallel()
			signer := func() ssh.Signer {
				_, k, err := ed25519.GenerateKey(rand.Reader)
				if err != nil {
					t.Fatal(err)
				}
				s, e := ssh.NewSignerFromKey(k)
				if e != nil {
					t.Fatal(e)
				}
				return s
			}
			host, client := signer(), signer()
			listener, e := net.Listen("tcp4", "127.0.0.1:0")
			if e != nil {
				t.Fatal(e)
			}
			defer listener.Close()
			cfg := &ssh.ServerConfig{PublicKeyCallback: func(meta ssh.ConnMetadata, k ssh.PublicKey) (*ssh.Permissions, error) {
				if which == "refused" || meta.User() != "fixture" || !bytes.Equal(k.Marshal(), client.PublicKey().Marshal()) {
					return nil, errors.New("denied")
				}
				if which == "slow_authenticated" {
					time.Sleep(11500 * time.Millisecond)
				}
				return nil, nil
			}}
			cfg.AddHostKey(host)
			done := make(chan struct{})
			defer close(done)
			go func() {
				c, err := listener.Accept()
				if err != nil {
					return
				}
				defer c.Close()
				if which == "no_response" || which == "cancelled" {
					<-done
					return
				}
				server, _, _, err := ssh.NewServerConn(c, cfg)
				if err == nil {
					defer server.Close()
					<-done
				}
			}()
			raw, e := net.DialTimeout("tcp4", listener.Addr().String(), time.Second)
			if e != nil {
				t.Fatal(e)
			}
			defer raw.Close()
			key := ssh.FingerprintSHA256(host.PublicKey())
			if which == "wrong_host" {
				key = ssh.FingerprintSHA256(client.PublicKey())
			}
			l := login{Host: "127.0.0.1", Port: 22, Key: key, User: "fixture"}
			ctx, cancel := context.WithCancel(context.Background())
			defer cancel()
			if which == "cancelled" {
				time.AfterFunc(70*time.Millisecond, cancel)
			}
			rec := newRecord()
			start := time.Now()
			c, e := handshake(ctx, raw, l, []ssh.AuthMethod{ssh.PublicKeys(client)}, rec)
			elapsed := time.Since(start)
			if c != nil {
				defer c.Close()
			}
			encoded, err := json.Marshal(rec)
			if err != nil || len(encoded) > 768 || strings.Contains(string(encoded), "127.0.0.1") || strings.Contains(string(encoded), "fixture") || strings.Contains(string(encoded), key) {
				t.Fatal("nonminimal record")
			}
			t.Logf("%s elapsed=%d ms code=%s key=%d limit=%d", which, elapsed.Milliseconds(), rec.Code, rec.KeyMS, rec.LimitMS)
			if which == "normal" || which == "slow_authenticated" {
				if e != nil || c == nil || !rec.Pinned || rec.Code != "connected" || rec.KeyMS < 0 || rec.LimitMS > 20000 || rec.LimitMS < 15000 {
					t.Fatal(e, rec)
				}
				if which == "slow_authenticated" && elapsed < 11*time.Second {
					t.Fatal("missing delay")
				}
				return
			}
			if e == nil || c != nil {
				t.Fatal("unexpected approval")
			}
			switch which {
			case "no_response":
				if rec.Code != "ssh_timeout" || rec.First != -1 || elapsed < 10800*time.Millisecond || elapsed > 13*time.Second {
					t.Fatal(e, rec, elapsed)
				}
			case "wrong_host":
				if rec.Code != "host_key" || rec.Pinned {
					t.Fatal(e, rec)
				}
			case "refused":
				if rec.Code != "auth_denied" || !rec.Pinned {
					t.Fatal(e, rec)
				}
			case "cancelled":
				if elapsed > 2*time.Second {
					t.Fatal(elapsed)
				}
			}
		})
	}
}

func TestWeakPlanDoesNotChangeAdmission(t *testing.T) {
	g := newSampleRelay(t)
	old, mono := g.until.Load(), g.monoLease.Load()
	g.planChecks(false)
	if g.stagger.Load() {
		t.Fatal("strong link")
	}
	g.handshakeMS = 2300
	g.planChecks(true)
	if !g.stagger.Load() {
		t.Fatal("missed paced first round")
	}
	g.planChecks(false)
	if g.stagger.Load() {
		t.Fatal("stale handshake")
	}
	g.link.Store(&linkSample{RTT: 85, Retrans: 8, Packets: 200})
	g.planChecks(false)
	if !g.stagger.Load() {
		t.Fatal("missed new retransmissions")
	}
	g.planChecks(false)
	if g.stagger.Load() {
		t.Fatal("counted old retransmissions again")
	}
	g.controlRetries.Add(1)
	g.planChecks(false)
	if !g.stagger.Load() {
		t.Fatal("missed retries")
	}
	ctx, cancel := context.WithTimeout(g.ctx, 15*time.Millisecond)
	defer cancel()
	if g.startCheck(ctx, 3) == nil {
		t.Fatal("late start")
	}
	g.healthy.Store(0)
	if g.startCheck(g.ctx, 0) == nil || g.available() || old != g.until.Load() || mono != g.monoLease.Load() {
		t.Fatal("admission changed")
	}
}
