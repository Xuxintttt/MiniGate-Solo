package main

import (
	"bytes"
	"context"
	"crypto/x509"
	"errors"
	"fmt"
	"github.com/miekg/dns"
	"io"
	"net/http"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

const digOK = ";; ->>HEADER<<- opcode: QUERY, status: NOERROR, id: 3269\n;; flags: qr rd ra; QUERY: 1, ANSWER: 1, AUTHORITY: 0, ADDITIONAL: 0\n\n;; ANSWER SECTION:\n"
const digNS = "example.com.\t15\tIN\tNS\tns.example.com.\n"
const digPTR = ptrControl + " 12 IN PTR one.one.one.one.\n"

func TestControlsRequireBothFreshAndMatching(t *testing.T) {
	for _, tc := range []string{"ok", "timeout", "missing-ns", "missing-ptr", "stale-ns", "stale-ptr", "wrong-name", "wrong-type", "bad-target", "invalid-header", "not-unique", "NXDOMAIN", "SERVFAIL", "REFUSED", "cancelled", "expired", "late-reply"} {
		t.Run(tc, func(t *testing.T) {
			g := newSampleRelay(t)
			g.ctrlNS.Add(30)
			g.ctrlPTR.Add(45)
			lease := g.until.Load()
			ctx, cancel := context.WithCancel(g.ctx)
			defer cancel()
			var n atomic.Int32
			hook := func(ctx context.Context, _ machine, exe string, args ...string) (string, error) {
				n.Add(1)
				if exe != "/usr/bin/dig" || len(args) != 10 || args[0] != "@"+dnsIP || args[2] != "+time=10" || args[3] != "+tries=1" || args[5] != "+comments" {
					return "", errors.New("unexpected args")
				}
				switch args[len(args)-1] {
				case "NS":
					if args[len(args)-2] != "example.com." {
						return "", errors.New("bad NS")
					}
					if tc != "stale-ns" {
						g.ctrlNS.Add(1)
					}
					switch tc {
					case "timeout":
						return digOK + digNS, context.DeadlineExceeded
					case "missing-ns":
						return digOK, nil
					case "wrong-type":
						return digOK + digPTR, nil
					case "wrong-name":
						return digOK + "other.example.net. 60 IN NS ns.example.com.", nil
					case "bad-target":
						return digOK + "example.com. 60 IN NS localhost.", nil
					case "invalid-header":
						return digNS, nil
					case "not-unique":
						return digOK + digOK + digNS, nil
					case "NXDOMAIN", "SERVFAIL", "REFUSED":
						return strings.Replace(digOK, "NOERROR", tc, 1) + digNS, nil
					case "cancelled":
						cancel()
					case "expired":
						g.monoLease.Store(0)
					case "late-reply":
						g.healthy.Store(0)
					}
					return digOK + digNS, nil
				case "PTR":
					if args[len(args)-2] != ptrControl {
						return "", errors.New("bad PTR")
					}
					if tc != "stale-ptr" {
						g.ctrlPTR.Add(1)
					}
					if tc == "missing-ptr" {
						return digOK, nil
					}
					return digOK + digPTR, nil
				}
				return "", errors.New("unexpected type")
			}
			err := g.checkControls(ctx, hook)
			if (err == nil) != (tc == "ok") || n.Load() > 2 || g.until.Load() != lease {
				t.Fatal(tc, err, n.Load())
			}
		})
	}
}

// Exercise the real relay DNS path using a local in-memory HTTPS transport.
// The first upstream NS response misses its deadline, then the next succeeds
// after the old five-second caller would already have disconnected.
func TestDNSControlSecondTrySurvivesFiveSeconds(t *testing.T) {
	if testing.Short() {
		t.Skip("real timeout budget")
	}
	g := newSampleRelay(t)
	g.healthy.Store(time.Now().Add(30 * time.Second).UnixMilli())
	g.monoAudit.Store(30000)
	var ns, ptr atomic.Int32
	g.tr.RegisterProtocol("https", dnsMock(func(r *http.Request) (*http.Response, error) {
		raw, e := io.ReadAll(r.Body)
		r.Body.Close()
		var q dns.Msg
		if e != nil || r.URL.String() != resolverURL || q.Unpack(raw) != nil || len(q.Question) != 1 {
			return nil, errors.New("bad request")
		}
		rr := digNS
		if q.Question[0].Qtype == dns.TypeNS {
			if ns.Add(1) == 1 {
				<-r.Context().Done()
				return nil, r.Context().Err()
			}
			select {
			case <-r.Context().Done():
				return nil, r.Context().Err()
			case <-time.After(1050 * time.Millisecond):
			}
		} else {
			ptr.Add(1)
			rr = digPTR
		}
		record, e := dns.NewRR(strings.TrimSpace(rr))
		if e != nil {
			return nil, e
		}
		a := new(dns.Msg)
		a.SetReply(&q)
		a.Answer = []dns.RR{record}
		b, e := a.Pack()
		if e != nil {
			return nil, e
		}
		return &http.Response{StatusCode: 200, Header: http.Header{"Content-Type": []string{"application/dns-message"}}, Body: io.NopCloser(bytes.NewReader(b))}, nil
	}))
	began := time.Now()
	wall, mono := g.until.Load(), g.monoLease.Load()
	err := g.checkControls(g.ctx, func(ctx context.Context, _ machine, _ string, args ...string) (string, error) {
		kind := uint16(dns.TypeNS)
		if args[len(args)-1] == "PTR" {
			kind = dns.TypePTR
		}
		req := new(dns.Msg)
		req.SetQuestion(args[len(args)-2], kind)
		raw, e := req.Pack()
		if e != nil {
			return "", e
		}
		var m dns.Msg
		if m.Unpack(g.dnsReply(raw, false)) != nil || m.Rcode != dns.RcodeSuccess || len(m.Answer) != 1 {
			return "", fmt.Errorf("DNS failed: %d", m.Rcode)
		}
		return digOK + m.Answer[0].String(), nil
	})
	if err != nil || ns.Load() != 2 || ptr.Load() != 1 || time.Since(began) < 5*time.Second || g.until.Load() != wall || g.monoLease.Load() != mono || !g.available() {
		t.Fatal(err, ns.Load(), ptr.Load(), time.Since(began))
	}
}

func TestNoRetryOnInvalidResolverCertificate(t *testing.T) {
	g := newSampleRelay(t)
	calls := 0
	g.tr.RegisterProtocol("https", dnsMock(func(*http.Request) (*http.Response, error) { calls++; return nil, x509.UnknownAuthorityError{} }))
	r := sendDNS(t, g, qDNS("example.com.", dns.TypeNS), false)
	if calls != 1 || r.Rcode != dns.RcodeServerFailure || g.ctrlNS.Load() != 0 {
		t.Fatal("non-transient failure was retried or accepted")
	}
}
