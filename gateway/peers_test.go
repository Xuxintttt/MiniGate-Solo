package main

import (
	"encoding/json"
	"github.com/miekg/dns"
	"net"
	"os"
	"path/filepath"
	"testing"
)

func TestCleanupNames(t *testing.T) {
	for _, s := range []string{"claude.ai.", "API.Anthropic.Com", "login.claude.com."} {
		if !managedName(s) {
			t.Errorf("missed %s", s)
		}
	}
	for _, s := range []string{"claude.ai.invalid", "notclaude.ai", "icloud.com", "claude.com.test.", "example.net"} {
		if managedName(s) {
			t.Errorf("matched unrelated domain %s", s)
		}
	}
}
func TestCleanupAddresses(t *testing.T) {
	path := filepath.Join(t.TempDir(), "peers")
	inputs := []dns.RR{&dns.A{A: net.ParseIP("1.1.1.1")}, &dns.CNAME{Target: "example.com."}, &dns.A{A: net.ParseIP("1.1.1.1")}}
	if e := retainPeers(path, observedAddresses(inputs)); e != nil {
		t.Fatal(e)
	}
	if e := retainPeers(path, []string{"8.8.8.8"}); e != nil {
		t.Fatal(e)
	}
	if e := retainPeers(path, []string{"127.0.0.1"}); e == nil {
		t.Fatal("loopback accepted")
	}
	data, e := os.ReadFile(path)
	var peers []string
	if e != nil || json.Unmarshal(data, &peers) != nil || len(peers) != 2 || peers[1] != "8.8.8.8" {
		t.Fatal("unexpected record")
	}
	if e = os.WriteFile(path, []byte("bad"), 0600); e != nil {
		t.Fatal(e)
	}
	if e := retainPeers(path, []string{"1.1.1.1"}); e == nil {
		t.Fatal("broken record accepted")
	}
}
