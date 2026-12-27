package main

import (
	"context"
	"errors"
	"strings"
	"time"

	"github.com/miekg/dns"
)

// In addition to guest.py's A probes over UDP and TCP, require a response of
// the requested type on macOS and the corresponding server-side observation.
// Only these public controls are allowed before the grant. Never challenge
// against the actual ISP PTR or a third-party DNS-leak testing service.
const controlCmd = "/usr/bin/env -i HOME=/var/empty PATH=/usr/bin:/bin /usr/bin/dig @" + dnsIP + " +nosearch +time=5 +tries=1 +noall +answer +noedns example.com. NS " + ptrControl + " PTR"

func controlAnswers(text string) bool {
	var ns, ptr bool
	for _, line := range strings.Split(text, "\n") {
		parts := strings.Fields(line)
		if len(parts) != 5 || parts[2] != "IN" || !strings.HasSuffix(parts[4], ".") || !dnsPublicName(parts[4], false) {
			continue
		}
		if strings.EqualFold(parts[0], "example.com.") && parts[3] == "NS" {
			ns = true
		}
		if strings.EqualFold(parts[0], ptrControl) && parts[3] == "PTR" {
			ptr = true
		}
	}
	return ns && ptr
}

func (g *relay) proveResolver(ctx context.Context) error {
	oldNS, oldPTR := g.ctrlNS.Load(), g.ctrlPTR.Load()
	text, err := userCommand(ctx, g.cfg.Machine, "/usr/bin/dig", "@"+dnsIP, "+nosearch", "+time=5", "+tries=1", "+noall", "+answer", "+noedns", "example.com.", "NS", ptrControl, "PTR")
	if err != nil || !controlAnswers(text) || g.ctrlNS.Load() <= oldNS || g.ctrlPTR.Load() <= oldPTR {
		return errors.New("公网 NS 或 PTR 对照未通过，保持断网")
	}
	return nil
}

// Informational only. A missing provider record is distinct from an unhealthy
// resolver, a refused request and a verified PTR with a nonmatching forward RR.
const (
	ptrAbsent         = "出口无 PTR（NXDOMAIN）"
	ptrEmpty          = "出口无 PTR（空应答）"
	ptrUnknown        = "出口反查暂未取得结论"
	ptrForwardUnknown = "有 PTR，正查未取得结论"
	ptrMismatch       = "有 PTR，正查未返回出口"
	ptrMatch          = "出口正反解一致"
)

func (g *relay) observeReverse(ctx context.Context) string {
	rev, e := dns.ReverseAddr(g.cfg.Target)
	if e != nil || !publicReverse(rev) {
		return ptrUnknown
	}
	q := dns.Question{Name: rev, Qtype: dns.TypePTR, Qclass: dns.ClassINET}
	reply, e := g.dnsExchange(ctx, q, g.available)
	if e != nil {
		return ptrUnknown
	}
	answer, _, e := g.cfg.filtered(q, reply, false)
	if e != nil {
		return ptrUnknown
	}
	if reply.Rcode == dns.RcodeNameError {
		return ptrAbsent
	}
	names := map[string]bool{}
	for _, rr := range answer {
		if p, ok := rr.(*dns.PTR); ok {
			names[normalized(p.Ptr)] = true
		}
	}
	if len(names) == 0 {
		if len(answer) != 0 {
			return ptrUnknown
		}
		return ptrEmpty
	}
	uncertain := false
	n := 0
	for name := range names {
		n++
		if n > 4 || ctx.Err() != nil {
			return ptrForwardUnknown
		}
		fq := dns.Question{Name: name, Qtype: dns.TypeA, Qclass: dns.ClassINET}
		pos, e := g.dnsExchange(ctx, fq, g.available)
		if e != nil {
			uncertain = true
			continue
		}
		records, _, e := g.cfg.filtered(fq, pos, true)
		if e != nil {
			uncertain = true
			continue
		}
		addresses := 0
		for _, rr := range records {
			if a, ok := rr.(*dns.A); ok {
				addresses++
				if g.cfg.fixed(a.A.String()) {
					return ptrMatch
				}
			}
		}
		if addresses == 0 && len(records) > 0 && pos.Rcode != dns.RcodeNameError {
			uncertain = true
		}
	}
	if uncertain {
		return ptrForwardUnknown
	}
	return ptrMismatch
}

func (g *relay) refreshReverse() {
	g.state.Lock()
	if !g.reverseAt.IsZero() && time.Since(g.reverseAt) < 5*time.Minute {
		g.state.Unlock()
		return
	}
	g.reverseAt = time.Now()
	g.reverseStatus = "出口反查中"
	g.state.Unlock()
	go func() {
		ctx, cancel := context.WithTimeout(g.ctx, 10*time.Second)
		defer cancel()
		status := g.observeReverse(ctx)
		if !g.available() {
			return
		}
		g.state.Lock()
		g.reverseStatus = status
		g.state.Unlock()
	}()
}
