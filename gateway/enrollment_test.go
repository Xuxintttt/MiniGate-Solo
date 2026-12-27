package main

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestServerReviewInput(t *testing.T) {
	r := setupRequest{Host: entryIP, Exit: expectedExit, Bind: "192.168.55.19", ServerUser: "operator", Password: "dummy"}
	c, err := r.config()
	if err != nil || c.Country != "KR" || c.Server.Port != 22 || c.Mode != "cage" {
		t.Fatal("bad preset")
	}
	for _, mutate := range []func(*setupRequest){
		func(a *setupRequest) { a.Host = a.Exit },
		func(a *setupRequest) { a.Host = "127.0.0.1" },
		func(a *setupRequest) { a.Host = "example.org" },
		func(a *setupRequest) { a.Exit = "114.114.114.114" },
		func(a *setupRequest) { a.Bind = "1.1.1.1" },
		func(a *setupRequest) { a.ServerUser = "test\nname" },
		func(a *setupRequest) { a.Password = "" },
	} {
		rr := r
		mutate(&rr)
		if _, err := rr.config(); err == nil {
			t.Fatal("accepted invalid wizard request")
		}
	}
	const malformed = `{"ServerUser":"ignored","AdminPassword":"should never reach Relay"}`
	if strictJSON([]byte(malformed), &r) || strictJSON([]byte("{}{}"), &r) {
		t.Fatal("untrusted field accepted")
	}
}

func TestServerCommandsAreClosed(t *testing.T) {
	c := config{Mode: "cage", Target: expectedExit, Server: login{Host: entryIP, Port: 22, User: "operator", Secret: "not-an-argument"}, Enrollment: nonce()}
	hash := strings.Repeat("b", 64)
	for _, verb := range []string{"inspect", "stage", "verify", "confirm"} {
		cmd, e := serverInvocation(c, verb, hash)
		if e != nil || strings.Contains(cmd, c.Server.Secret) || strings.Contains(cmd, c.Server.User) {
			t.Fatalf("bad %s command", verb)
		}
	}
	for _, verb := range []string{"restore", "expire", "shell", "shutdown", "stage; echo x"} {
		if _, e := serverInvocation(c, verb, hash); e == nil {
			t.Fatal("unexpected command allowed", verb)
		}
	}
	for _, bad := range []string{"-x", ";id", "$(id)", "abc\n", "", hash + "a"} {
		if _, e := serverInvocation(c, "stage", bad); e == nil {
			t.Fatal("bad plan accepted")
		}
		d := c
		d.Enrollment = bad
		if _, e := serverInvocation(d, "confirm", hash); e == nil {
			t.Fatal("bad transaction accepted")
		}
		d = c
		d.Target = bad
		if _, e := serverInvocation(d, "inspect", ""); e == nil {
			t.Fatal("bad IP accepted")
		}
	}
	if len(serverPolicy) == 0 || len(serverPolicy) > 131072 {
		t.Fatal("SSH stream size")
	}
	var w cappedOutput
	if _, err := w.Write(make([]byte, 4097)); err == nil || !w.overflow {
		t.Fatal("oversized response accepted")
	}
}
func TestAdmissionEvidence(t *testing.T) {
	c := config{}
	r := newRelay(context.Background(), c, nil, nil)
	defer r.cancel(context.Canceled)
	if len(questions) != 11 {
		t.Fatal("changed check count")
	}
	for _, id := range questions {
		r.mark(id, "real test placeholder")
	}
	if err := r.completeEvidence(); err != nil {
		t.Fatal(err)
	}
	for _, id := range questions {
		delete(r.evidence, id)
		if r.completeEvidence() == nil {
			t.Fatal("missing evidence", id)
		}
		r.evidence[id] = "ok"
	}
	r.mark("extra", "unknown")
	if r.completeEvidence() == nil {
		t.Fatal("unexpected evidence")
	}
	if r.available() {
		t.Fatal("collecting evidence cannot itself open the gateway")
	}
}
func TestSingleUseServerApproval(t *testing.T) {
	if os.Geteuid() != 0 {
		t.Skip("privileged fixture runs in the isolated Linux lab")
	}
	path := filepath.Join(t.TempDir(), "approval")
	now := time.Now().Unix()
	c := config{Enrollment: nonce(), Machine: machine{CredentialSlot: nonce()}}
	a := localApproval{Slot: c.Machine.CredentialSlot, Tx: c.Enrollment, Hash: strings.Repeat("d", 64), Expires: now + 120}
	for _, mutate := range []func(*localApproval){
		func(x *localApproval) { x.Slot = nonce() },
		func(x *localApproval) { x.Tx = nonce() },
		func(x *localApproval) { x.Expires = now },
		func(x *localApproval) { x.Expires = now + 121 },
		func(x *localApproval) { x.Hash = "bad" },
	} {
		b := a
		mutate(&b)
		data, _ := json.Marshal(b)
		if err := os.WriteFile(path, data, 0600); err != nil {
			t.Fatal(err)
		}
		if _, err := c.consumeApproval(path, now); err == nil {
			t.Fatal("invalid permit accepted")
		}
	}
	data, _ := json.Marshal(a)
	if err := os.WriteFile(path, data, 0600); err != nil {
		t.Fatal(err)
	}
	if hash, err := c.consumeApproval(path, now); err != nil || hash.Hash != a.Hash {
		t.Fatal("fresh permit failed", err)
	}
	if hash, err := c.consumeApproval(path, now); err != nil || hash.Hash != "" {
		t.Fatal("replayed approval")
	}
}

func TestSourceAndNFTReadback(t *testing.T) {
	raw := `1.1.1.1 via 8.8.4.1 dev ens18 src 9.9.9.9 uid 0
223.5.5.5 via 8.8.4.1 dev ens18 src 9.9.9.9 uid 0
table inet cage_residential {
 chain cage_output {
  type filter hook output priority 0; policy drop;
  oifname "lo" accept
  ip saddr 9.9.9.9 accept
  ip saddr 8.8.4.4 ct direction 1 tcp sport 22 ct state 0x2 accept
  ip6 daddr { fe80::/10, ff02::/16 } icmpv6 type { 133, 135, 136 } accept
  reject with icmpx 3
 }
 chain cage_post {
  type filter hook postrouting priority 110; policy drop;
  oifname "lo" accept
  ip saddr 9.9.9.9 accept
  ip saddr 8.8.4.4 ct direction 1 tcp sport 22 ct state 0x2 accept
  ip6 daddr { fe80::/10, ff02::/16 } icmpv6 type { 133, 135, 136 } accept
  drop
 }
}`
	if !example.rulesValid(raw) {
		t.Fatal("valid rules rejected")
	}
	for _, replacement := range [][2]string{{"1.1.1.1", "1.1.1.2"}, {"223.5.5.5", "1.1.1.1"}, {"src 9.9.9.9", "src 9.9.9.9 src 8.8.4.4"}, {"ct direction 1", "ct direction 0"}, {"110", "100"}, {"policy drop", "policy accept"}, {"tcp sport 22", "tcp sport 21"}, {"oifname", "counter packets 1 bytes abc oifname"}} {
		if example.rulesValid(strings.Replace(raw, replacement[0], replacement[1], 1)) {
			t.Fatal("invalid rules allowed", replacement)
		}
	}
}
