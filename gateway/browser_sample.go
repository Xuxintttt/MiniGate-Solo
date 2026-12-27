package main

import (
	"crypto/sha256"
	"encoding/hex"
	"strings"
	"time"

	"github.com/miekg/dns"
)

// The panel opens one local, script-free document. An answer (including
// NXDOMAIN) for its exact one-use name is evidence of a protected lookup,
// never evidence about *all* browser traffic or an alternate DoH client.
type browserReceipt struct {
	tag  string
	when time.Time
}

func (g *relay) noteBrowserQuery(q dns.Question, rcode int) {
	if q.Qtype != dns.TypeA || q.Qclass != dns.ClassINET || (rcode != dns.RcodeSuccess && rcode != dns.RcodeNameError) {
		return
	}
	const pre, post = "solo-check-", ".example.com."
	if len(q.Name) != len(pre)+32+len(post) {
		return
	}
	name := strings.ToLower(q.Name)
	if !strings.HasPrefix(name, pre) || !strings.HasSuffix(name, post) {
		return
	}
	token := name[len(pre) : len(pre)+32]
	if _, err := hex.DecodeString(token); err != nil {
		return
	}
	hash := sha256.Sum256([]byte(token))
	g.browserSample.Store(&browserReceipt{hex.EncodeToString(hash[:]), time.Now()})
}

func (g *relay) browserProof(open bool) string {
	if !open {
		return ""
	}
	got := g.browserSample.Load()
	if got == nil {
		return ""
	}
	if age := time.Since(got.when); age < 0 || age > 25*time.Second {
		g.browserSample.CompareAndSwap(got, nil)
		return ""
	}
	return got.tag
}
