package main

import (
	"bytes"
	"context"
	"encoding/binary"
	"errors"
	"io"
	"mime"
	"net"
	"net/http"
	"net/netip"
	"strings"
	"sync/atomic"
	"time"

	"github.com/miekg/dns"
)

// The pairing protocol and installed Mac guard are still compatible with 2.1.0.
const controllerBuild = "4.7.4"
const ptrControl = "1.1.1.1.in-addr.arpa."
const udpDNSLimit uint16 = 1232

type dnsStats struct {
	browserSample                                          atomic.Pointer[browserReceipt]
	dnsRefused, dnsFail, dnsNoAuthority, dnsNX, lostPermit atomic.Int64
	ctrlNS, ctrlPTR                                        atomic.Int64
	reverseStatus                                          string // protected by relay.state, never store a hostname or IP
	reverseAt                                              time.Time
}

func normalized(name string) string {
	return strings.ToLower(dns.Fqdn(name))
}

// Only full, canonical reverse IPv4 names for public unicast addresses.
// A reverse *query* may refer to the configured exit. This is not a dial permit.
func publicReverse(name string) bool {
	host, ok := strings.CutSuffix(normalized(name), ".in-addr.arpa.")
	if !ok {
		return false
	}
	a, err := netip.ParseAddr(host)
	if err != nil || !a.Is4() {
		return false
	}
	b := a.As4()
	return publicHost(netip.AddrFrom4([4]byte{b[3], b[2], b[1], b[0]}).String())
}

func dnsPublicName(name string, services bool) bool {
	name = strings.TrimSuffix(strings.ToLower(name), ".")
	if name == "" || len(name) > 253 || strings.HasSuffix(name, ".") {
		return false
	}
	if _, e := netip.ParseAddr(name); e == nil {
		return false
	}
	// Service owners such as _dmarc and _sip._tcp can have underscores.
	// Never allow backslash escapes, odd labels, or an underscore in a TLD.
	if services && strings.Contains(name, "_") {
		labels := strings.Split(name, ".")
		for i, l := range labels {
			if !strings.Contains(l, "_") {
				continue
			}
			if i == len(labels)-1 || !strings.HasPrefix(l, "_") || len(l) < 2 || l[1] == '_' {
				return false
			}
			labels[i] = "s" + l[1:]
		}
		name = strings.Join(labels, ".")
	}
	return publicHost(name)
}

func allowedQuestion(q dns.Question) bool {
	if q.Qclass != dns.ClassINET {
		return false
	}
	switch q.Qtype {
	case dns.TypePTR:
		return publicReverse(q.Name)
	case dns.TypeTXT, dns.TypeSRV, dns.TypeCNAME, dns.TypeSVCB, dns.TypeHTTPS, dns.TypeTLSA:
		return dnsPublicName(q.Name, true)
	case dns.TypeA, dns.TypeAAAA, dns.TypeMX, dns.TypeNS, dns.TypeSOA, dns.TypeCAA:
		return dnsPublicName(q.Name, false)
	}
	return false
}

func diagnosticQuestion(q dns.Question) bool {
	if q.Qclass != dns.ClassINET {
		return false
	}
	switch normalized(q.Name) {
	case "example.com.":
		return q.Qtype == dns.TypeA || q.Qtype == dns.TypeNS
	case ptrControl:
		return q.Qtype == dns.TypePTR
	}
	return false
}

// One fixed HTTPS resolver, accessed exclusively via the verified SSH transport.
// Reconstruct the wire from a single question. Do not copy the device's EDNS
// options, client subnet, cookies, resolver flags, additional RRs or request ID.
func (g *relay) dnsExchange(ctx context.Context, q dns.Question, permit func() bool) (*dns.Msg, error) {
	return g.exchangeMeasured(ctx, q, permit, nil)
}
func (g *relay) exchangeMeasured(ctx context.Context, q dns.Question, permit func() bool, detail *checkSample) (*dns.Msg, error) {
	if !allowedQuestion(q) || q.Qtype == dns.TypeAAAA {
		return nil, net.ErrClosed
	}
	q.Name = normalized(q.Name)
	m := &dns.Msg{MsgHdr: dns.MsgHdr{RecursionDesired: true}, Question: []dns.Question{q}}
	m.SetEdns0(udpDNSLimit, false)
	wire, err := m.Pack()
	if err != nil {
		return nil, net.ErrClosed
	}
	for i := 0; i < 2; i++ {
		if ctx.Err() != nil || g.ctx.Err() != nil || !permit() {
			return nil, net.ErrClosed
		}
		if detail != nil && i > 0 {
			g.controlRetries.Add(1)
		}
		began := time.Now()
		attempt, cancel := context.WithTimeout(ctx, 4200*time.Millisecond)
		response, retry, e := g.dnsPost(attempt, wire, q, detail)
		expired := attempt.Err()
		cancel()
		if detail != nil {
			detail.attempt(began)
		}
		if e == nil && expired != nil {
			e = expired
			retry = false // An actual (late) response is terminal, never replay a response code.
			if detail != nil {
				detail.Reason = transportKind(e)
			}
		}
		if ctx.Err() != nil || g.ctx.Err() != nil || !permit() {
			return nil, net.ErrClosed
		}
		if e == nil {
			g.DoH.Add(1)
			return response, nil
		}
		if !retry || i == 1 {
			return nil, e
		}
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case <-g.ctx.Done():
			return nil, net.ErrClosed
		case <-time.After(120 * time.Millisecond):
		}
	}
	return nil, net.ErrClosed
}

func (g *relay) dnsPost(ctx context.Context, wire []byte, q dns.Question, detail *checkSample) (*dns.Msg, bool, error) {
	if detail != nil {
		detail.Reason = "invalid"
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, resolverURL, bytes.NewReader(wire))
	if err != nil {
		return nil, false, net.ErrClosed
	}
	req.Header.Set("Content-Type", "application/dns-message")
	req.Header.Set("Accept", "application/dns-message")
	r, err := g.tr.RoundTrip(req)
	if err != nil {
		if detail != nil {
			detail.Reason = transportKind(err)
		}
		return nil, transientTransport(err), net.ErrClosed
	}
	defer r.Body.Close()
	media, _, me := mime.ParseMediaType(r.Header.Get("Content-Type"))
	if r.StatusCode != 200 || me != nil || media != "application/dns-message" {
		if detail != nil {
			detail.Reason = "http"
		}
		return nil, r.StatusCode >= 500 && r.StatusCode <= 599, net.ErrClosed
	}
	raw, e := io.ReadAll(io.LimitReader(r.Body, 65536))
	var reply dns.Msg
	if e != nil {
		if detail != nil {
			detail.Reason = transportKind(e)
		}
		return nil, transientTransport(e), net.ErrClosed
	}
	if len(raw) > 65535 || len(raw) < 12 || binary.BigEndian.Uint16(raw[4:6]) != 1 || reply.Unpack(raw) != nil ||
		!reply.Response || reply.Id != 0 || reply.Opcode != dns.OpcodeQuery || reply.Truncated || reply.Zero ||
		len(reply.Question) != 1 || reply.Question[0].Qtype != q.Qtype || reply.Question[0].Qclass != q.Qclass ||
		!strings.EqualFold(reply.Question[0].Name, q.Name) {
		return nil, false, net.ErrClosed
	}
	if detail != nil {
		detail.Reason = ""
	}
	return &reply, false, nil
}

// Do not offer an unverified IPv6 path via SVCB/HTTPS address hints.
// A record whose mandatory parameters cannot be honored is unusable.
func (c config) serviceBinding(rr *dns.SVCB) (bool, error) {
	if rr.Target != "." && !dnsPublicName(rr.Target, false) {
		return false, net.ErrClosed
	}
	if rr.Priority == 0 && (rr.Target == "." || len(rr.Value) != 0) {
		return false, net.ErrClosed
	}
	keep := make([]dns.SVCBKeyValue, 0, len(rr.Value))
	seen := map[dns.SVCBKey]bool{}
	var required []dns.SVCBKey
	for _, value := range rr.Value {
		if seen[value.Key()] {
			return false, net.ErrClosed
		}
		seen[value.Key()] = true
		switch p := value.(type) {
		case *dns.SVCBIPv6Hint:
			continue
		case *dns.SVCBIPv4Hint:
			for _, ip := range p.Hint {
				if !c.publicIP(ip.String()) {
					return false, net.ErrClosed
				}
			}
		case *dns.SVCBPort:
			if p.Port == 0 || p.Port == 53 || p.Port == 853 {
				return false, net.ErrClosed
			}
		case *dns.SVCBMandatory:
			required = p.Code
		}
		keep = append(keep, value)
	}
	for _, v := range required {
		if !seen[v] || v == dns.SVCB_MANDATORY || v == dns.SVCB_IPV6HINT {
			return false, nil
		}
	}
	rr.Value = keep
	return true, nil
}

func validTarget(s string, root bool) bool { return root && s == "." || dnsPublicName(s, false) }

func (c config) cleanRR(rr dns.RR, exitObservation bool) (bool, error) {
	switch v := rr.(type) {
	case *dns.A:
		if !c.publicIP(v.A.String()) && !(exitObservation && c.fixed(v.A.String())) {
			return false, net.ErrClosed
		}
	case *dns.PTR:
		if !validTarget(v.Ptr, false) {
			return false, net.ErrClosed
		}
	case *dns.NS:
		if !validTarget(v.Ns, false) {
			return false, net.ErrClosed
		}
	case *dns.MX:
		if !validTarget(v.Mx, true) {
			return false, net.ErrClosed
		}
	case *dns.SRV:
		if !validTarget(v.Target, true) {
			return false, net.ErrClosed
		}
	case *dns.SOA:
		if !validTarget(v.Ns, false) {
			return false, net.ErrClosed
		}
		v.Minttl = min(v.Minttl, 15)
	case *dns.SVCB:
		return c.serviceBinding(v)
	case *dns.HTTPS:
		return c.serviceBinding(&v.SVCB)
	case *dns.TXT, *dns.CAA, *dns.TLSA:
	default:
		return false, net.ErrClosed
	}
	return true, nil
}

// Keep a single connected answer chain, irrespective of RR order. Never copy
// authority referrals, additional glue, AD bits or client-dependent options.
func (c config) filtered(q dns.Question, m *dns.Msg, exitObservation bool) ([]dns.RR, []dns.RR, error) {
	if m.Rcode != dns.RcodeSuccess && m.Rcode != dns.RcodeNameError {
		return nil, nil, net.ErrClosed
	}
	owner := normalized(q.Name)
	seen := map[string]bool{}
	var out, soa []dns.RR
	for {
		if seen[owner] || len(seen) > 16 {
			return nil, nil, net.ErrClosed
		}
		seen[owner] = true
		var alias *dns.CNAME
		var match []dns.RR
		for _, rr := range m.Answer {
			if rr.Header().Class != dns.ClassINET || normalized(rr.Header().Name) != owner {
				continue
			}
			if cn, ok := rr.(*dns.CNAME); ok {
				if alias != nil || (!dnsPublicName(cn.Target, q.Qtype != dns.TypeA) && !(q.Qtype == dns.TypePTR && publicReverse(cn.Target))) {
					return nil, nil, net.ErrClosed
				}
				alias = cn
			} else if rr.Header().Rrtype == q.Qtype {
				match = append(match, rr)
			}
		}
		if alias != nil {
			if len(match) > 0 || seen[normalized(alias.Target)] {
				return nil, nil, net.ErrClosed
			}
			a := dns.Copy(alias)
			a.Header().Ttl = min(a.Header().Ttl, 15)
			out = append(out, a)
			owner = normalized(alias.Target)
			if q.Qtype == dns.TypeCNAME {
				break
			}
			continue
		}
		if len(match) > 0 && m.Rcode == dns.RcodeNameError {
			return nil, nil, net.ErrClosed
		}
		for _, r := range match {
			rr := dns.Copy(r)
			keep, e := c.cleanRR(rr, exitObservation)
			if e != nil {
				return nil, nil, e
			}
			if !keep {
				continue
			}
			rr.Header().Ttl = min(rr.Header().Ttl, 15)
			out = append(out, rr)
		}
		// Preserve one related SOA on real negative answers, using a short TTL.
		if len(match) == 0 {
			for _, v := range m.Ns {
				if v.Header().Class != dns.ClassINET || v.Header().Rrtype != dns.TypeSOA || !dns.IsSubDomain(normalized(v.Header().Name), owner) {
					continue
				}
				rr := dns.Copy(v)
				ok, e := c.cleanRR(rr, false)
				if ok && e == nil {
					rr.Header().Ttl = min(rr.Header().Ttl, 15)
					soa = []dns.RR{rr}
					break
				}
			}
		}
		break
	}
	return out, soa, nil
}

var errNX = errors.New("not found")

// Used by the controller's fixed HTTPS proof endpoints only.
func (g *relay) resolve(ctx context.Context, h string) ([]netip.Addr, error) {
	q := dns.Question{Name: normalized(h), Qtype: dns.TypeA, Qclass: dns.ClassINET}
	reply, e := g.dnsExchange(ctx, q, func() bool { return g.ctx.Err() == nil && probeHost(h) })
	if e != nil {
		return nil, e
	}
	if reply.Rcode == dns.RcodeNameError {
		return nil, errNX
	}
	answer, _, e := g.cfg.filtered(q, reply, false)
	if e != nil {
		return nil, e
	}
	var ips []netip.Addr
	for _, rr := range answer {
		if a, ok := rr.(*dns.A); ok {
			ip, valid := netip.AddrFromSlice(a.A)
			if !valid || !ip.Unmap().Is4() {
				return nil, net.ErrClosed
			}
			ips = append(ips, ip.Unmap())
		}
	}
	return ips, nil
}

func (g *relay) answer(raw []byte) []byte { return g.dnsReply(raw, false) }

func packDNS(m *dns.Msg, limit uint16, tcp bool) []byte {
	m.Compress = true
	b, err := m.Pack()
	if err == nil && len(b) <= 65535 && (tcp || len(b) <= int(limit)) {
		return b
	}
	m.Answer = nil
	m.Ns = nil
	m.Truncated = true
	b, err = m.Pack()
	if err != nil || (!tcp && len(b) > int(limit)) {
		return nil
	}
	return b
}

func (g *relay) dnsReply(raw []byte, tcp bool) []byte {
	var request dns.Msg
	if len(raw) < 12 || len(raw) > 4096 || binary.BigEndian.Uint16(raw[4:6]) != 1 || binary.BigEndian.Uint32(raw[6:10]) != 0 || binary.BigEndian.Uint16(raw[10:12]) > 1 ||
		request.Unpack(raw) != nil || request.Response || request.Truncated || request.Opcode != dns.OpcodeQuery || request.Zero || request.Rcode != 0 ||
		len(request.Question) != 1 || len(request.Answer) > 0 || len(request.Ns) > 0 || len(request.Extra) > 1 {
		return nil
	}
	q := request.Question[0]
	r := &dns.Msg{MsgHdr: dns.MsgHdr{Id: request.Id, Response: true, RecursionDesired: request.RecursionDesired, RecursionAvailable: true}, Question: request.Question}
	limit := uint16(512)
	if len(request.Extra) > 0 {
		opt := request.IsEdns0()
		if opt == nil || opt.Hdr.Name != "." || opt.Version() != 0 {
			return nil
		}
		limit = min(udpDNSLimit, max(limit, opt.UDPSize()))
		r.SetEdns0(udpDNSLimit, false)
	}
	purpose := diagnosticQuestion(q)
	permit := func() bool { return g.authorized(purpose) }
	var detail *checkSample
	budget := replyBudget(q)
	if budget == controlReplyBudget {
		target := "ns"
		if q.Qtype == dns.TypePTR {
			target = "ptr"
		}
		slot := g.controls.Load().slot(target)
		if slot == nil {
			budget = dnsReplyBudget
		}
		if slot != nil {
			detail = &checkSample{Target: target}
			slot.begin()
			began := time.Now()
			defer func() { slot.finish(*detail, began) }()
		}
	}
	deny := func(code int) []byte {
		r.Answer = nil
		r.Ns = nil
		r.Rcode = code
		if opt := r.IsEdns0(); opt != nil {
			opt.Option = nil
		}
		return packDNS(r, limit, tcp)
	}
	if !permit() {
		if detail != nil {
			detail.Reason = "permit"
		}
		g.FaultDNS.Add(1)
		return deny(dns.RcodeServerFailure)
	}
	if !allowedQuestion(q) {
		g.dnsRefused.Add(1)
		return deny(dns.RcodeRefused)
	}
	if q.Qtype == dns.TypeAAAA {
		return packDNS(r, limit, tcp)
	}
	ctx, cancel := context.WithTimeout(g.ctx, budget)
	defer cancel()
	upstream, e := g.exchangeMeasured(ctx, q, permit, detail)
	if e != nil || ctx.Err() != nil || !permit() {
		if detail != nil {
			if !permit() {
				detail.Reason = "permit"
			} else if ctx.Err() != nil {
				detail.Reason = transportKind(ctx.Err())
			} else if detail.Reason == "" {
				detail.Reason = "unknown"
			}
		}
		if !permit() {
			g.lostPermit.Add(1)
		} else {
			g.dnsFail.Add(1)
		}
		return deny(dns.RcodeServerFailure)
	}
	switch upstream.Rcode {
	case dns.RcodeSuccess, dns.RcodeNameError:
		r.Answer, r.Ns, e = g.cfg.filtered(q, upstream, false)
		if e != nil {
			g.dnsRefused.Add(1)
			return deny(dns.RcodeRefused)
		}
		r.Rcode = upstream.Rcode
		if r.Rcode == dns.RcodeNameError {
			g.dnsNX.Add(1)
		}
	case dns.RcodeServerFailure, dns.RcodeRefused, dns.RcodeFormatError, dns.RcodeNotImplemented:
		if detail != nil && upstream.Rcode == dns.RcodeServerFailure {
			detail.Reason = "upstream"
		}
		r.Rcode = upstream.Rcode
		g.dnsFail.Add(1)
		if opt := upstream.IsEdns0(); opt != nil {
			for _, v := range opt.Option {
				if ext, ok := v.(*dns.EDNS0_EDE); ok {
					if ext.InfoCode == dns.ExtendedErrorCodeNoReachableAuthority {
						g.dnsNoAuthority.Add(1)
					}
					if dst := r.IsEdns0(); dst != nil {
						dst.Option = []dns.EDNS0{&dns.EDNS0_EDE{InfoCode: ext.InfoCode}}
					}
					break
				}
			}
		}
	default:
		g.dnsFail.Add(1)
		return deny(dns.RcodeServerFailure)
	}
	b := packDNS(r, limit, tcp)
	if !permit() || ctx.Err() != nil {
		if detail != nil {
			if !permit() {
				detail.Reason = "permit"
			} else {
				detail.Reason = transportKind(ctx.Err())
			}
		}
		g.lostPermit.Add(1)
		r.Truncated = false
		return deny(dns.RcodeServerFailure)
	}
	if !purpose && !r.Truncated && len(b) > 0 && g.available() {
		g.noteBrowserQuery(q, r.Rcode)
	}
	if managedName(q.Name) && r.Rcode == dns.RcodeSuccess && !r.Truncated && len(b) > 0 {
		if retainPeers(peerPath, observedAddresses(r.Answer)) != nil {
			g.fail("本机退出检查记录不可用")
			return deny(dns.RcodeServerFailure)
		}
	}
	if purpose && r.Rcode == dns.RcodeSuccess && !r.Truncated && len(b) > 0 {
		for _, a := range r.Answer {
			if a.Header().Rrtype != q.Qtype {
				continue
			}
			switch q.Qtype {
			case dns.TypeNS:
				g.ctrlNS.Add(1)
			case dns.TypePTR:
				g.ctrlPTR.Add(1)
			}
			break
		}
	}
	return b
}
