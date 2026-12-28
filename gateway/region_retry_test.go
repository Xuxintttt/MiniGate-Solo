package main

import (
	"context"
	"crypto/x509"
	"errors"
	"io"
	"net/http"
	"strings"
	"syscall"
	"testing"
	"time"
)

const goodRegion = "ip=" + expectedExit + "\nloc=KR\n"

type regionReadError struct{ err error }

func (r regionReadError) Read([]byte) (int, error) { return 0, r.err }

type regionFixture struct {
	status int
	trace  string
	end    error
	length int64
	stale  bool
}

func mockRegion(t *testing.T, g *relay, reply func(int) regionFixture) *int {
	t.Helper()
	g.cfg.Country = "KR"
	calls := new(int)
	g.tr.RegisterProtocol("https", dnsMock(func(req *http.Request) (*http.Response, error) {
		if req.Method != "GET" || req.URL.String() != "https://1.1.1.1/cdn-cgi/trace" || req.Header.Get("Cache-Control") != "no-cache" {
			t.Fatal("unexpected region request")
		}
		*calls++
		f := reply(*calls)
		when := time.Now().UTC()
		if f.stale {
			when = when.Add(-time.Minute)
		}
		body := io.Reader(strings.NewReader(f.trace))
		if f.end != nil {
			body = io.MultiReader(body, regionReadError{f.end})
		}
		return &http.Response{StatusCode: f.status, Header: http.Header{"Date": {when.Format(http.TimeFormat)}},
			ContentLength: f.length, Body: io.NopCloser(body)}, nil
	}))
	return calls
}

func TestRegionBodyRetryOnVerifiedTransportOnly(t *testing.T) {
	g := newSampleRelay(t)
	wall, mono := g.until.Load(), g.monoLease.Load()
	calls := mockRegion(t, g, func(i int) regionFixture {
		switch i {
		case 1:
			return regionFixture{status: 200, trace: "ip=" + expectedExit + "\n", end: io.ErrUnexpectedEOF}
		case 2:
			// Even a complete-looking trace cannot authorize on a failed read.
			return regionFixture{status: 200, trace: goodRegion, end: syscall.ECONNRESET}
		}
		return regionFixture{status: 200, trace: goodRegion}
	})
	country, err := g.region(g.ctx)
	if err != nil || country != "KR" || *calls != 3 || g.SampleRetry.Load() != 2 || g.SampleRecovered.Load() != 1 {
		t.Fatalf("unexpected retry result %q %v attempts=%d", country, err, *calls)
	}
	if g.until.Load() != wall || g.monoLease.Load() != mono {
		t.Fatal("probe extended the grant")
	}
}

func TestRegionInvalidEvidenceIsTerminal(t *testing.T) {
	for _, tt := range []struct {
		name   string
		f      regionFixture
		reason string
	}{
		{"redirect", regionFixture{status: 302, trace: goodRegion, end: io.ErrUnexpectedEOF}, "302"},
		{"denied", regionFixture{status: 403, trace: goodRegion, end: io.ErrUnexpectedEOF}, "403"},
		{"busy", regionFixture{status: 429, trace: goodRegion}, "429"},
		{"server", regionFixture{status: 503, trace: goodRegion}, "503"},
		{"stale", regionFixture{status: 200, trace: goodRegion, stale: true, end: io.ErrUnexpectedEOF}, "时钟"},
		{"advertised limit", regionFixture{status: 200, trace: goodRegion, length: 4096, end: io.ErrUnexpectedEOF}, "过长"},
		{"stream limit", regionFixture{status: 200, trace: goodRegion + strings.Repeat("x", 4096-len(goodRegion)), length: -1}, "过长"},
		{"bad length", regionFixture{status: 200, trace: goodRegion, length: 100}, "长度不符"},
		{"empty", regionFixture{status: 200}, "不符"},
		{"missing", regionFixture{status: 200, trace: "ip=" + expectedExit + "\n"}, "不符"},
		{"wrong-ip", regionFixture{status: 200, trace: "ip=" + entryIP + "\nloc=KR"}, "不符"},
		{"wrong-country", regionFixture{status: 200, trace: "ip=" + expectedExit + "\nloc=JP\n"}, "不符"},
		{"duplicate", regionFixture{status: 200, trace: goodRegion + "ip=" + expectedExit}, "重复"},
		{"partial-ip-conflict", regionFixture{status: 200, trace: "ip=" + entryIP, end: io.ErrUnexpectedEOF}, "不符"},
		{"partial-country-conflict", regionFixture{status: 200, trace: "loc=JP", end: context.DeadlineExceeded}, "不符"},
		{"partial-duplicate", regionFixture{status: 200, trace: goodRegion + "loc=KR", end: io.ErrUnexpectedEOF}, "重复"},
		{"unknown read", regionFixture{status: 200, trace: goodRegion, end: errors.New("private transport detail")}, "读取失败"},
		{"cert", regionFixture{status: 200, trace: goodRegion, end: x509.UnknownAuthorityError{}}, "读取失败"},
		{"cancelled", regionFixture{status: 200, trace: goodRegion, end: context.Canceled}, "读取失败"},
	} {
		t.Run(tt.name, func(t *testing.T) {
			g := newSampleRelay(t)
			calls := mockRegion(t, g, func(int) regionFixture { return tt.f })
			got, e := g.region(g.ctx)
			if e == nil || got != "" || *calls != 1 || g.SampleRetry.Load() != 0 || !strings.Contains(e.Error(), tt.reason) ||
				strings.Contains(e.Error(), "private") || strings.Contains(e.Error(), entryIP) {
				t.Fatalf("unexpected outcome %q %v attempts=%d", got, e, *calls)
			}
		})
	}
}

func TestRegionBodyBoundAndExpiredGrant(t *testing.T) {
	g := newSampleRelay(t)
	mockRegion(t, g, func(int) regionFixture {
		return regionFixture{status: 200, trace: goodRegion + strings.Repeat("x", 4095-len(goodRegion)), length: 4095}
	})
	if got, e := g.region(g.ctx); e != nil || got != "KR" {
		t.Fatal("rejected valid 4095-byte trace", e)
	}
	g = newSampleRelay(t)
	calls := mockRegion(t, g, func(int) regionFixture {
		g.monoLease.Store(0)
		return regionFixture{status: 200, trace: goodRegion, end: io.ErrUnexpectedEOF}
	})
	if got, e := g.region(g.ctx); e == nil || got != "" || *calls != 1 || g.SampleRetry.Load() != 0 {
		t.Fatal("retried after expiry")
	}
}

func TestRegionInterruptedBudget(t *testing.T) {
	g := newSampleRelay(t)
	calls := mockRegion(t, g, func(int) regionFixture { return regionFixture{status: 200, end: io.ErrUnexpectedEOF} })
	got, e := g.region(g.ctx)
	if e == nil || got != "" || *calls != 3 || g.SampleRecovered.Load() != 0 || !strings.Contains(e.Error(), "正文传输中断") {
		t.Fatalf("unexpected result %q %v attempts=%d", got, e, *calls)
	}
}
