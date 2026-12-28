package main

import (
	"bytes"
	"context"
	"github.com/miekg/dns"
	"io"
	"net/http"
	"strings"
	"testing"
	"time"
)

type dnsMock func(*http.Request) (*http.Response, error)

func (f dnsMock) RoundTrip(q *http.Request) (*http.Response, error) { return f(q) }

func testRelay(t *testing.T, handler func(*relay, *dns.Msg) *dns.Msg) *relay {
	t.Helper()
	c := config{Target: "9.9.9.9"}
	c.Server.Host = "8.8.4.4"
	g := newRelay(context.Background(), c, nil, nil)
	g.tr.RegisterProtocol("https", dnsMock(func(r *http.Request) (*http.Response, error) {
		if r.URL.String() != resolverURL || r.Method != http.MethodPost || r.Header.Get("Content-Type") != "application/dns-message" || r.Header.Get("Accept") != "application/dns-message" {
			t.Fatal("non-pinned request")
		}
		b, e := io.ReadAll(r.Body)
		r.Body.Close()
		var m dns.Msg
		if e != nil || m.Unpack(b) != nil || len(m.Question) != 1 || m.Id != 0 || m.Opcode != 0 || m.CheckingDisabled || m.AuthenticatedData || !m.RecursionDesired || m.IsEdns0() == nil || len(m.IsEdns0().Option) != 0 || len(m.Extra) != 1 || len(m.Ns)+len(m.Answer) != 0 {
			t.Fatal("unsanitized request")
		}
		if handler == nil {
			t.Fatal("unexpected upstream contact")
		}
		response := handler(g, &m)
		if response == nil {
			return &http.Response{StatusCode: 503, Body: http.NoBody}, nil
		}
		raw, err := response.Pack()
		if err != nil {
			t.Fatal(err)
		}
		return &http.Response{StatusCode: 200, Header: http.Header{"Content-Type": []string{"application/dns-message"}}, Body: io.NopCloser(bytes.NewReader(raw))}, nil
	}))
	g.mode.Store(opened)
	g.healthy.Store(time.Now().Add(time.Minute).UnixMilli())
	g.until.Store(g.healthy.Load())
	g.monoAudit.Store(60000)
	g.monoLease.Store(60000)
	t.Cleanup(func() { g.cancel(nil); g.tr.CloseIdleConnections() })
	return g
}

func mockRR(t *testing.T, s string) dns.RR {
	t.Helper()
	rr, e := dns.NewRR(s)
	if e != nil {
		t.Fatal(e)
	}
	return rr
}
func mockReply(t *testing.T, q *dns.Msg, rr ...string) *dns.Msg {
	t.Helper()
	m := new(dns.Msg).SetReply(q)
	for _, s := range rr {
		m.Answer = append(m.Answer, mockRR(t, s))
	}
	return m
}
func sendDNS(t *testing.T, g *relay, query *dns.Msg, tcp bool) *dns.Msg {
	t.Helper()
	b, err := query.Pack()
	if err != nil {
		t.Fatal(err)
	}
	answer := g.dnsReply(b, tcp)
	var m dns.Msg
	if m.Unpack(answer) != nil || !m.Response || m.Id != query.Id || len(m.Question) != 1 || m.Question[0] != query.Question[0] || m.AuthenticatedData || m.Authoritative || !m.RecursionAvailable || m.CheckingDisabled {
		t.Fatalf("bad response for %v", query.Question[0])
	}
	return &m
}
func qDNS(n string, typ uint16) *dns.Msg {
	q := new(dns.Msg).SetQuestion(dns.Fqdn(n), typ)
	q.Id = 47201
	return q
}

func TestResolverProtocol(t *testing.T) {
	for _, v := range []struct {
		name   string
		typ    uint16
		record string
	}{
		{"Example.COM", dns.TypeA, "A 8.8.8.8"},
		{"example.com", dns.TypeNS, "NS a.example.net."},
		{"example.com", dns.TypeMX, "MX 0 ."},
		{"example.com", dns.TypeSOA, "SOA a.example.net. dns.example.net. 1 2 3 4 5"},
		{"example.com", dns.TypeCAA, "CAA 0 issue \"example.net\""},
		{"_dmarc.example.com", dns.TypeTXT, "TXT \"value\""},
		{"_sip._tcp.example.com", dns.TypeSRV, "SRV 1 2 443 sip.example.com."},
		{"alias.example.com", dns.TypeCNAME, "CNAME next.example.org."},
		{"9.9.9.9.in-addr.arpa", dns.TypePTR, "PTR dns.example.net."},
		{"example.com", dns.TypeHTTPS, "HTTPS 1 . alpn=\"h2\" ipv4hint=8.8.8.8 ipv6hint=2001:db8::1"},
		{"_443._https.example.com", dns.TypeSVCB, "SVCB 1 edge.example.com. port=443"},
		{"_443._tcp.example.com", dns.TypeTLSA, "TLSA 3 1 1 1234"},
	} {
		t.Run(dns.TypeToString[v.typ], func(t *testing.T) {
			g := testRelay(t, func(_ *relay, q *dns.Msg) *dns.Msg {
				if q.Question[0].Name != normalized(v.name) || q.Question[0].Qtype != v.typ {
					t.Fatal("question changed")
				}
				m := mockReply(t, q, dns.Fqdn(v.name)+" 2000 IN "+v.record)
				m.Extra = []dns.RR{mockRR(t, "a.example.net. 60 IN A 127.0.0.1")}
				m.Authoritative = true
				m.AuthenticatedData = true
				return m
			})
			q := qDNS(v.name, v.typ)
			q.CheckingDisabled = true
			q.AuthenticatedData = true
			q.SetEdns0(4096, true)
			q.IsEdns0().Option = []dns.EDNS0{&dns.EDNS0_NSID{Code: dns.EDNS0NSID, Nsid: "aabb"}, &dns.EDNS0_LOCAL{Code: 65002, Data: []byte("private")}}
			r := sendDNS(t, g, q, false)
			if r.Rcode != 0 || len(r.Answer) != 1 || r.Answer[0].Header().Rrtype != v.typ || r.Answer[0].Header().Ttl != 15 || len(r.Extra) != 1 || r.IsEdns0().UDPSize() != udpDNSLimit || len(r.IsEdns0().Option) != 0 || strings.Contains(r.String(), "ipv6hint=") {
				t.Fatal("record or metadata", r)
			}
		})
	}
}
func TestResolverBoundaries(t *testing.T) {
	g := testRelay(t, nil)
	for _, item := range []struct {
		q   string
		typ uint16
	}{
		{"localhost", 1}, {"internal.lan", 1}, {"mac.local", 1}, {"me.home.arpa", 1}, {"corp.internal", 16}, {"10.0.0.4", 1}, {"invalid..example.com", 1},
		{"1.0.0.127.in-addr.arpa", 12}, {"7.0.0.10.in-addr.arpa", 12}, {"2.0.168.192.in-addr.arpa", 12}, {"1.0.18.198.in-addr.arpa", 12}, {"1.0.64.100.in-addr.arpa", 12},
		{"1.1.1.in-addr.arpa", 12}, {"1.1.1.1.in-addr.arpa", 1}, {"::1.ip6.arpa", 12}, {"4.1.168.192.in-addr.arpa", 12}, {"1.0.254.169.in-addr.arpa", 12},
		{"01.1.1.1.in-addr.arpa", 12}, {"example.com", dns.TypeAXFR}, {"example.com", dns.TypeIXFR}, {"example.com", dns.TypeANY}, {"example.com", dns.TypeOPT},
		{"example.com", dns.TypeTKEY}, {"example.com", dns.TypeTSIG}, {"_demo.local", 16}, {"example.com", 12}, {"_ctl._tcp.private.local", 33},
	} {
		q := qDNS(item.q, item.typ)
		if allowedQuestion(q.Question[0]) {
			t.Fatal("unsafe question", item)
		}
		if strings.Contains(item.q, "..") {
			continue
		}
		r := sendDNS(t, g, q, false)
		if r.Rcode != dns.RcodeRefused || len(r.Answer) != 0 {
			t.Fatal("blocked question", item)
		}
	}
	nonIN := qDNS("example.com.", dns.TypeA)
	nonIN.Question[0].Qclass = dns.ClassCHAOS
	if sendDNS(t, g, nonIN, false).Rcode != dns.RcodeRefused {
		t.Fatal("CHAOS")
	}
	if r := sendDNS(t, g, qDNS("example.com.", dns.TypeAAAA), false); r.Rcode != 0 || len(r.Answer) > 0 {
		t.Fatal("AAAA")
	}
	g.mode.Store(checking)
	for _, q := range []*dns.Msg{qDNS("example.com", 16), qDNS("example.net", 1), qDNS("9.9.9.9.in-addr.arpa", 12), qDNS("example.com", 65)} {
		if sendDNS(t, g, q, false).Rcode != dns.RcodeServerFailure {
			t.Fatal("broad check permit")
		}
	}
	g.mode.Store(locked)
	if sendDNS(t, g, qDNS(ptrControl, 12), false).Rcode != dns.RcodeServerFailure {
		t.Fatal("closed PTR")
	}
	if g.DoH.Load() != 0 || g.dnsRefused.Load() < 20 {
		t.Fatal("missing refusal accounting")
	}
}
func TestResolverPolicyRR(t *testing.T) {
	for _, record := range []string{"A 127.0.0.1", "A 9.9.9.9", "A 8.8.4.4", "A 100.64.0.1", "CNAME admin.local.", "CNAME example.com.", "HTTPS 1 . ipv4hint=192.168.1.1", "HTTPS 1 . port=53", "MX 10 foo.internal.", "NS server.lan."} {
		g := testRelay(t, func(_ *relay, q *dns.Msg) *dns.Msg { return mockReply(t, q, "example.com. 55 IN "+record) })
		typ := dns.StringToType[strings.Fields(record)[0]]
		if typ == dns.TypeCNAME {
			typ = 1
		}
		if r := sendDNS(t, g, qDNS("example.com", typ), false); r.Rcode != dns.RcodeRefused || len(r.Answer) > 0 {
			t.Fatal(record)
		}
	}
	g := testRelay(t, func(_ *relay, q *dns.Msg) *dns.Msg {
		return mockReply(t, q, "unrelated.com. 420 IN A 10.0.0.5", "two.example.org. 1 IN A 8.8.8.8", "one.example.com. 54 IN CNAME two.example.org.", "example.com. 80 IN CNAME one.example.com.")
	})
	if r := sendDNS(t, g, qDNS("example.com", 1), false); len(r.Answer) != 3 || r.Answer[2].Header().Ttl != 1 || strings.Contains(r.String(), "10.0.0.5") {
		t.Fatal("unrelated records or TTL")
	}
	if g.cfg.permitted("9.9.9.9", 443) || g.cfg.permitted("8.8.4.4", 22) || g.cfg.permitted("1.1.1.1", 53) || g.cfg.permitted("1.1.1.1", 853) {
		t.Fatal("management or direct DNS")
	}
}
func TestResolverErrorsAndRetry(t *testing.T) {
	for _, code := range []int{dns.RcodeNameError, dns.RcodeSuccess, dns.RcodeServerFailure, dns.RcodeRefused, dns.RcodeFormatError} {
		g := testRelay(t, func(_ *relay, q *dns.Msg) *dns.Msg {
			m := mockReply(t, q)
			m.Rcode = code
			if code == 0 || code == 3 {
				m.Ns = []dns.RR{mockRR(t, "example.com. 400 IN SOA ns.example.com. admin.example.com. 1 2 3 4 3600"), mockRR(t, "foreign.com. 580 IN NS ns.foreign.com.")}
			} else if code == 2 {
				m.SetEdns0(4096, false)
				m.IsEdns0().Option = []dns.EDNS0{&dns.EDNS0_EDE{InfoCode: 22, ExtraText: "private resolver metadata"}}
			}
			return m
		})
		q := qDNS("test.example.com.", 1)
		q.SetEdns0(1024, false)
		r := sendDNS(t, g, q, false)
		if r.Rcode != code || len(r.Answer) > 0 || g.DoH.Load() != 1 {
			t.Fatal("error discarded or retried", code)
		}
		if (code == 0 || code == 3) && (len(r.Ns) != 1 || r.Ns[0].(*dns.SOA).Minttl != 15 || r.Ns[0].Header().Ttl != 15) {
			t.Fatal("unrelated authority")
		}
		if code == 2 && (g.dnsNoAuthority.Load() != 1 || g.dnsFail.Load() != 1 || len(r.IsEdns0().Option) != 1 || r.IsEdns0().Option[0].(*dns.EDNS0_EDE).InfoCode != 22 || strings.Contains(r.String(), "private")) {
			t.Fatal("bad EDE")
		}
	}
	tries := 0
	g := testRelay(t, func(_ *relay, q *dns.Msg) *dns.Msg {
		tries++
		if tries == 1 {
			return nil
		}
		return mockReply(t, q, "example.com. 30 IN A 8.8.8.8")
	})
	if r := sendDNS(t, g, qDNS("example.com", 1), false); r.Rcode != 0 || len(r.Answer) != 1 || tries != 2 {
		t.Fatal("transient retry")
	}
	for idx, change := range []func(*dns.Msg){
		func(m *dns.Msg) { m.Id = 201 },
		func(m *dns.Msg) { m.Question[0].Name = "other.net." },
		func(m *dns.Msg) { m.Question[0].Qtype = 12 },
		func(m *dns.Msg) { m.Truncated = true },
		func(m *dns.Msg) { m.Response = false },
		func(m *dns.Msg) { m.Opcode = dns.OpcodeUpdate },
		func(m *dns.Msg) { m.Question = nil },
	} {
		bad := testRelay(t, func(_ *relay, q *dns.Msg) *dns.Msg {
			m := mockReply(t, q, "example.com. 3 IN A 8.8.8.8")
			change(m)
			return m
		})
		if r := sendDNS(t, bad, qDNS("example.com", 1), false); r.Rcode != 2 || len(r.Answer) > 0 {
			t.Fatal("malformed reply", idx)
		}
	}
}
func TestResolverExpiry(t *testing.T) {
	for i, stop := range []func(g *relay){
		func(g *relay) { g.monoLease.Store(0) }, func(g *relay) { g.until.Store(0) }, func(g *relay) { g.healthy.Store(0) },
		func(g *relay) { g.monoAudit.Store(0) }, func(g *relay) { g.mode.Store(locked) }, func(g *relay) { g.cancel(nil) },
	} {
		g := testRelay(t, func(g *relay, q *dns.Msg) *dns.Msg {
			stop(g)
			return mockReply(t, q, "example.com. 20 IN TXT \"stale\"")
		})
		if r := sendDNS(t, g, qDNS("example.com.", 16), i%2 == 0); r.Rcode != 2 || len(r.Answer) > 0 || len(r.Ns) > 0 || g.lostPermit.Load() != 1 {
			t.Fatal("stale answer", i)
		}
	}
}
func TestResolverSizeAndEDNS(t *testing.T) {
	g := testRelay(t, func(_ *relay, q *dns.Msg) *dns.Msg {
		m := mockReply(t, q)
		count := 4
		if q.Question[0].Name == "b.example.com." {
			count = 9
		}
		for range count {
			m.Answer = append(m.Answer, mockRR(t, q.Question[0].Name+" 30 IN TXT \""+strings.Repeat("x", 202)+"\""))
		}
		return m
	})
	q := qDNS("example.com", 16)
	if r := sendDNS(t, g, q, false); !r.Truncated || len(r.Answer) != 0 {
		t.Fatal("512 octets")
	}
	q.SetEdns0(1232, false)
	if r := sendDNS(t, g, q, false); r.Truncated || len(r.Answer) != 4 {
		t.Fatal("EDNS")
	}
	q = qDNS("b.example.com", 16)
	q.SetEdns0(4096, false)
	if r := sendDNS(t, g, q, false); !r.Truncated || len(r.Answer) != 0 {
		t.Fatal("path MTU")
	}
	if r := sendDNS(t, g, q, true); r.Truncated || len(r.Answer) != 9 {
		t.Fatal("TCP retry")
	}
	q.IsEdns0().SetVersion(1)
	b, _ := q.Pack()
	if g.answer(b) != nil {
		t.Fatal("EDNS version")
	}
	q = qDNS("example.com", 1)
	q.Extra = []dns.RR{mockRR(t, "example.com. 5 IN A 1.1.1.1")}
	b, _ = q.Pack()
	if g.answer(b) != nil {
		t.Fatal("query extra RR")
	}
}
func TestReverseObservation(t *testing.T) {
	for _, v := range []struct{ kind, expect string }{
		{"absent", ptrAbsent}, {"empty", ptrEmpty}, {"refused", ptrUnknown}, {"upstream", ptrUnknown}, {"nodata", ptrMismatch}, {"mismatch", ptrMismatch}, {"incomplete", ptrForwardUnknown}, {"matched", ptrMatch}, {"unsafe", ptrUnknown},
	} {
		g := testRelay(t, func(g *relay, q *dns.Msg) *dns.Msg {
			s := q.Question[0]
			m := mockReply(t, q)
			if s.Qtype == dns.TypePTR {
				if s.Name != "9.9.9.9.in-addr.arpa." {
					t.Fatal(s.Name)
				}
				switch v.kind {
				case "absent":
					m.Rcode = 3
				case "empty":
				case "refused":
					m.Rcode = 5
				case "upstream":
					m.Rcode = 2
				case "unsafe":
					m = mockReply(t, q, s.Name+" 20 IN PTR printer.local.")
				default:
					m = mockReply(t, q, s.Name+" 20 IN PTR host.example.org.")
				}
			} else {
				if s.Name != "host.example.org." || s.Qtype != 1 {
					t.Fatal("unexpected follow-up")
				}
				switch v.kind {
				case "matched":
					m = mockReply(t, q, s.Name+" 20 IN A 8.8.8.8", s.Name+" 20 IN A 9.9.9.9")
				case "incomplete":
					m.Rcode = 2
				case "mismatch":
					m = mockReply(t, q, s.Name+" 20 IN A 8.8.8.8")
				}
			}
			return m
		})
		if got := g.observeReverse(g.ctx); got != v.expect {
			t.Fatal(v.kind, got)
		}
		if g.cfg.permitted("9.9.9.9", 443) {
			t.Fatal("observation leaked into packet filter")
		}
	}
}

// The old combined answer fixture is also checked as two independent results.
func controlAnswers(text string) bool {
	rows := strings.Split(strings.TrimSpace(text), "\n")
	return len(rows) == 2 && controlRecord(rows[0], "example.com.", "NS") && controlRecord(rows[1], ptrControl, "PTR")
}
func TestResolverCheckOnly(t *testing.T) {
	g := testRelay(t, func(_ *relay, q *dns.Msg) *dns.Msg {
		if q.Question[0].Qtype == dns.TypeNS {
			return mockReply(t, q, "example.com. 50 IN NS ns.example.com.")
		}
		return mockReply(t, q, ptrControl+" 5 IN PTR one.one.one.one.")
	})
	g.mode.Store(checking)
	if sendDNS(t, g, qDNS(ptrControl, dns.TypePTR), false).Rcode != 0 || sendDNS(t, g, qDNS("example.com", dns.TypeNS), false).Rcode != 0 || g.ctrlNS.Load() != 1 || g.ctrlPTR.Load() != 1 {
		t.Fatal("missing control")
	}
	good := "example.com.\t15\tIN NS ns.example.com.\n" + ptrControl + " 2 IN PTR one.one.one.one.\n"
	if !controlAnswers(good) {
		t.Fatal("valid control")
	}
	for _, bad := range []string{"", strings.ReplaceAll(good, "IN NS", "IN A"), strings.ReplaceAll(good, "one.one.one.one.", "localhost."), strings.ReplaceAll(good, ptrControl, "1.2.3.4.in-addr.arpa.")} {
		if controlAnswers(bad) {
			t.Fatal("invalid control")
		}
	}
}
