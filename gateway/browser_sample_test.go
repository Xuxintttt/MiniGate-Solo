package main

import (
	"context"
	"crypto/sha256"
	"fmt"
	"github.com/miekg/dns"
	"strings"
	"testing"
	"time"
)

func TestBrowserSampleIsBounded(t *testing.T) {
	g := newRelay(context.Background(), config{}, nil, nil)
	defer g.cancel(nil)
	token := "abcdef0123456789abcdef0123456789"
	q := dns.Question{Name: "solo-check-" + token + ".example.com.", Qtype: dns.TypeA, Qclass: dns.ClassINET}
	for _, name := range []string{"example.net.", "abc." + q.Name, strings.Replace(q.Name, "a", "z", 1), q.Name + "invalid.", strings.Replace(q.Name, "check", "other", 1)} {
		v := q
		v.Name = name
		g.noteBrowserQuery(v, dns.RcodeNameError)
	}
	for _, typ := range []uint16{dns.TypeAAAA, dns.TypeHTTPS, dns.TypeTXT} {
		v := q
		v.Qtype = typ
		g.noteBrowserQuery(v, dns.RcodeSuccess)
	}
	g.noteBrowserQuery(q, dns.RcodeServerFailure)
	g.noteBrowserQuery(q, dns.RcodeRefused)
	if g.browserProof(true) != "" {
		t.Fatal("unrelated response counted")
	}
	g.noteBrowserQuery(q, dns.RcodeNameError)
	want := fmt.Sprintf("%x", sha256.Sum256([]byte(token)))
	if g.browserProof(true) != want || g.browserProof(false) != "" || g.snapshot()["dnsSample"] != "" {
		t.Fatal("sample visibility")
	}
	g.browserSample.Store(&browserReceipt{want, time.Now().Add(-26 * time.Second)})
	if g.browserProof(true) != "" || g.browserSample.Load() != nil {
		t.Fatal("late receipt")
	}
}

func TestBrowserReceiptFromActualDNSPath(t *testing.T) {
	for _, tcp := range []bool{false, true} {
		g := testRelay(t, func(g *relay, q *dns.Msg) *dns.Msg {
			m := mockReply(t, q)
			m.Rcode = dns.RcodeNameError
			return m
		})
		q := qDNS("solo-check-0123456789abcdef0123456789abcdef.example.com.", dns.TypeA)
		sendDNS(t, g, q, tcp)
		if g.browserProof(true) == "" || g.DoH.Load() != 1 {
			t.Fatal("missing DoH receipt")
		}
		g.mode.Store(locked)
		if g.snapshot()["dnsSample"] != "" {
			t.Fatal("stale session")
		}
	}
	g := testRelay(t, nil)
	g.mode.Store(checking)
	q := qDNS("solo-check-0123456789abcdef0123456789abcdef.example.com.", dns.TypeA)
	sendDNS(t, g, q, false)
	if g.browserProof(true) != "" || g.DoH.Load() != 0 {
		t.Fatal("browser test must not bypass admission")
	}
}
