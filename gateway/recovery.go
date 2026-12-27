package main

import (
	"context"
	"github.com/miekg/dns"
	"os/exec"
	"slices"
	"strconv"
	"strings"
	"time"
)

// The only names used by this check. No browser history, URLs, account
// material or application state are read. Numeric counters are local only.
var clientHosts = [...]string{"chatgpt.com", "persistent.oaistatic.com", "ws.chatgpt.com"}

type lookupState int

const (
	unknownAnswer lookupState = iota
	emptyAnswer
	publicAnswer
)

type dnsCare struct {
	ready   func() bool
	system  func(string) lookupState
	tunnel  func(string) bool
	refresh func() bool
}

func (g *relay) warmClientDNS() {
	ctx, cancel := context.WithTimeout(g.ctx, 35*time.Second)
	defer cancel()
	m := g.cfg.Machine
	ready := func() bool {
		if ctx.Err() != nil || !g.available() || !exists("enabled") || exists("stop") || exists("pause") || exists("recheck") || m.UID < 501 {
			return false
		}
		return exec.CommandContext(ctx, "/usr/bin/pgrep", "-u", strconv.Itoa(m.UID), "-x", "ChatGPT").Run() == nil
	}
	system := func(host string) lookupState {
		sub, stop := context.WithTimeout(ctx, 3100*time.Millisecond)
		defer stop()
		raw, e := userCommand(sub, m, "/usr/bin/dscacheutil", "-q", "host", "-a", "name", host)
		if e != nil || sub.Err() != nil {
			return unknownAnswer
		}
		if raw == "" {
			return emptyAnswer
		}
		if g.cfg.systemAnswer(raw) {
			return publicAnswer
		}
		return unknownAnswer
	}
	refresh := func() bool {
		// HUP prompts a cache reload. Never stop or restart a service. Limit
		// the selection to the system account and exact daemon name.
		if !ready() || !g.available() {
			return false
		}
		sub, stop := context.WithTimeout(ctx, 2*time.Second)
		defer stop()
		return exec.CommandContext(sub, "/usr/bin/killall", "-HUP", "-u", "_mdnsresponder", "mDNSResponder").Run() == nil
	}
	g.warmup(ctx, dnsCare{ready, system, g.tunnelAnswer, refresh}, []time.Duration{800 * time.Millisecond, 2300 * time.Millisecond, 1400 * time.Millisecond, 4200 * time.Millisecond, 7 * time.Second})
}
func (c config) systemAnswer(raw string) bool {
	found := false
	for _, line := range strings.Split(raw, "\n") {
		key, val, ok := strings.Cut(line, ":")
		if ok && strings.TrimSpace(key) == "ip_address" {
			if !c.publicIP(strings.TrimSpace(val)) {
				return false
			}
			found = true
		}
	}
	return found
}
func (g *relay) tunnelAnswer(host string) bool {
	if !slices.Contains(clientHosts[:], host) || !g.available() {
		return false
	}
	q := new(dns.Msg).SetQuestion(dns.Fqdn(host), dns.TypeA)
	raw, e := q.Pack()
	if e != nil {
		return false
	}
	var r dns.Msg
	// Use exactly the same tunnel-only DoH exchange, alias filtering and
	// permit checks as ordinary application DNS. Never use a backup resolver.
	if r.Unpack(g.dnsReply(raw, true)) != nil || !g.available() || !r.Response || r.Truncated || r.Id != q.Id || r.Rcode != dns.RcodeSuccess || len(r.Question) != 1 || r.Question[0] != q.Question[0] {
		return false
	}
	ips := 0
	for _, rr := range r.Answer {
		if a, ok := rr.(*dns.A); ok {
			if !g.cfg.publicIP(a.A.String()) {
				return false
			}
			ips++
		}
	}
	return ips > 0
}
func (g *relay) warmup(ctx context.Context, care dnsCare, delays []time.Duration) {
	type result struct {
		host  string
		state lookupState
	}
	alive := func() bool { return ctx.Err() == nil && g.available() }
	pending := make(map[string]int)
	reset := func() {
		for _, host := range clientHosts {
			pending[host] = 0
		}
	}
	reset()
	tried, refreshed := false, false
	for step, pause := range delays {
		select {
		case <-ctx.Done():
			return
		case <-g.ctx.Done():
			return
		case <-time.After(pause):
		}
		if !alive() || !care.ready() {
			return
		}
		results := make(chan result, len(pending))
		for host := range pending {
			go func() {
				state := unknownAnswer
				if alive() {
					state = care.system(host)
				}
				results <- result{host, state}
			}()
		}
		for n := len(pending); n > 0; n-- {
			select {
			case <-ctx.Done():
				return
			case <-g.ctx.Done():
				return
			case r := <-results:
				switch r.state {
				case publicAnswer:
					delete(pending, r.host)
				case emptyAnswer:
					pending[r.host]++
				default:
					pending[r.host] = 0
				}
			}
		}
		if !alive() {
			return
		}
		g.warmRounds.Add(1)
		g.warmResolved.Store(int64(len(clientHosts) - len(pending)))
		if len(pending) == 0 {
			if refreshed {
				g.dnsRecoveries.Add(1)
			}
			return
		}
		if tried || step == len(delays)-1 {
			continue
		}
		for _, host := range clientHosts {
			// Check again after the tunnel answers. A naturally recovered
			// name or an ambiguous local error never triggers a reload.
			if pending[host] < 2 || !alive() || !care.ready() || !care.tunnel(host) || !alive() {
				continue
			}
			if care.system(host) != emptyAnswer {
				pending[host] = 0
				continue
			}
			if !alive() || !care.ready() || !g.available() {
				return
			}
			tried = true
			refreshed = care.refresh()
			if refreshed {
				g.dnsRefreshes.Add(1)
				g.warmResolved.Store(0)
				reset()
			}
			break
		}
	}
}
