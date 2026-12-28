package main

import (
	"context"
	"errors"
	"strconv"
	"strings"
	"time"

	"github.com/miekg/dns"
)

// In addition to guest.py's A probes over UDP and TCP, require a response of
// the requested type on macOS and the corresponding server-side observation.
// Only these public controls are allowed before the grant. Never challenge
// against the actual ISP PTR or a third-party DNS-leak testing service.
// Ordinary requests keep their original limit. The two fixed controls have
// room for 4.2s + 120ms + 4.2s inside the existing verification deadline.
const dnsReplyBudget = 7 * time.Second
const controlReplyBudget = 9 * time.Second
const controlSeconds = int(controlReplyBudget/time.Second) + 1

func replyBudget(q dns.Question) time.Duration {
	if diagnosticQuestion(q) && (q.Qtype == dns.TypeNS || q.Qtype == dns.TypePTR) {
		return controlReplyBudget
	}
	return dnsReplyBudget
}

type controlQuery func(context.Context, machine, string, ...string) (string, error)

type resolverControl struct {
	name, kind string
	count      func() int64
}

func (g *relay) proveResolver(ctx context.Context) error {
	return g.checkControls(ctx, userCommand)
}

func controlStatus(output string) string {
	status := ""
	for _, line := range strings.Split(output, "\n") {
		if !strings.HasPrefix(line, ";; ->>HEADER<<-") {
			continue
		}
		if status != "" {
			return "INVALID"
		}
		fields := strings.Fields(line)
		for i, word := range fields {
			if word == "status:" && i+1 < len(fields) {
				if status != "" {
					return "INVALID"
				}
				status = strings.TrimSuffix(fields[i+1], ",")
			}
		}
		if status == "" {
			return "INVALID"
		}
	}
	switch status {
	case "NOERROR", "SERVFAIL", "NXDOMAIN", "REFUSED", "FORMERR", "NOTIMP":
		return status
	}
	return "INVALID"
}

func (g *relay) checkControls(parent context.Context, query controlQuery) error {
	if parent.Err() != nil || !g.authorized(true) {
		return errors.New("DNS 对照开始前许可已失效")
	}
	ctx, cancel := context.WithTimeout(parent, time.Duration(controlSeconds+1)*time.Second)
	defer cancel()
	controls := []resolverControl{{"example.com.", "NS", g.ctrlNS.Load}, {ptrControl, "PTR", g.ctrlPTR.Load}}
	window := new(controlWindow)
	if !g.controls.CompareAndSwap(nil, window) {
		return errors.New("DNS 对照已在进行")
	}
	defer g.controls.CompareAndSwap(window, nil)
	finished := make(chan error, len(controls))
	for _, c := range controls {
		go func() {
			started := time.Now()
			before := c.count()
			text, err := query(ctx, g.cfg.Machine, "/usr/bin/dig", "@"+dnsIP, "+nosearch", "+time="+strconv.Itoa(controlSeconds), "+tries=1", "+noall", "+comments", "+answer", "+noedns", c.name, c.kind)
			failure := func(why, reason string) error {
				target := strings.ToLower(c.kind)
				detail := window.slot(target).inspect(target)
				if reason != "" {
					detail.Reason = reason
				}
				if detail.Reason == "" {
					detail.Reason = "unknown"
				}
				if detail.Elapsed == 0 {
					detail.Elapsed = time.Since(started).Milliseconds()
				}
				if why == "返回 SERVFAIL" {
					why += " · " + dnsReason(detail.Reason)
				}
				return &checkError{cause: errors.New("DNS " + c.kind + " 对照" + why), sample: detail}
			}
			switch code := controlStatus(text); {
			case !g.authorized(true):
				finished <- failure("原许可失效", "permit")
			case ctx.Err() != nil:
				finished <- failure("对照进程超时", "command")
			case err != nil:
				finished <- failure("命令未完成", "command")
			case code == "SERVFAIL":
				finished <- failure("返回 SERVFAIL", "")
			case code != "NOERROR":
				finished <- failure("返回 "+code, "rcode")
			case !controlRecord(text, c.name, c.kind):
				finished <- failure("缺少有效记录", "record")
			case c.count() <= before:
				finished <- failure("缺少本轮隧道证据", "evidence")
			default:
				finished <- nil
			}
		}()
	}
	for range controls {
		select {
		case <-ctx.Done():
			return errors.New("DNS 对照超时，未续期")
		case <-g.ctx.Done():
			return errors.New("DNS 对照期间网关中断")
		case err := <-finished:
			if err != nil {
				return err
			}
		}
	}
	if ctx.Err() != nil || !g.authorized(true) {
		return errors.New("DNS 对照结束时原许可已失效")
	}
	return nil
}

func controlRecord(text, name, kind string) bool {
	found := false
	for _, line := range strings.Split(text, "\n") {
		line = strings.TrimSpace(line)
		if line == "" || strings.HasPrefix(line, ";") {
			continue
		}
		parts := strings.Fields(line)
		if len(parts) != 5 || !strings.EqualFold(parts[0], name) || parts[2] != "IN" ||
			parts[3] != kind || !strings.HasSuffix(parts[4], ".") || !dnsPublicName(parts[4], false) {
			return false
		}
		if _, err := strconv.ParseUint(parts[1], 10, 32); err != nil {
			return false
		}
		found = true
	}
	return found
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
