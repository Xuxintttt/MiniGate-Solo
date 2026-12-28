package main

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"net"
	"sync"
	"sync/atomic"
	"time"
)

// Fixed labels and integer measurements only. These observations cannot issue,
// renew or restore a permit. No DNS payload, remote text or peer identifiers.
type linkSample struct {
	RTT              int64
	Retrans, Packets uint64
}
type checkSample struct {
	Target                   string
	Reason                   string
	Attempts                 int
	Elapsed, FirstMS, LastMS int64
}
type checkError struct {
	cause  error
	sample checkSample
}

func (e *checkError) Error() string {
	suffix := map[string]string{"region": "地区对照", "ip4": "IPv4 出口对照", "dual": "双栈站点出口对照"}[e.sample.Target]
	if suffix != "" {
		return e.cause.Error() + " · " + suffix
	}
	return e.cause.Error()
}
func (e *checkError) Unwrap() error { return e.cause }

type diagnostics struct {
	primary        net.Conn
	handshakeMS    int64
	link           atomic.Pointer[linkSample]
	controls       atomic.Pointer[controlWindow]
	controlRetries atomic.Int64
	stagger        atomic.Bool
	// Accessed only by the single verification loop.
	previousRetrans uint64
	previousRetries int64
}

func (g *relay) recordLink() {
	if x := socketSample(g.primary); x != nil {
		g.link.Store(x)
	}
}
func (g *relay) planChecks(initial bool) {
	g.recordLink()
	retries := g.SampleRetry.Load() + g.controlRetries.Load()
	// Recovery starts a fresh process, so earlier socket counters may be
	// unavailable. Always pace the first verification, then adapt each round.
	weak := initial || retries > g.previousRetries
	if s := g.link.Load(); s != nil {
		weak = weak || s.RTT >= 400 || (s.Retrans >= g.previousRetrans && s.Retrans-g.previousRetrans >= 3)
		g.previousRetrans = s.Retrans
	}
	g.previousRetries = retries
	g.stagger.Store(weak)
}

// Let control DNS and the server proof start first on a slow control link.
// Staggering consumes the same 20-second budget; it does not move the deadline.
func (g *relay) startCheck(ctx context.Context, slot int) error {
	if g.stagger.Load() && slot > 0 {
		timer := time.NewTimer(time.Duration(slot) * 160 * time.Millisecond)
		defer timer.Stop()
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-g.ctx.Done():
			return g.ctx.Err()
		case <-timer.C:
		}
	}
	if ctx.Err() != nil {
		return ctx.Err()
	}
	if !g.authorized(true) {
		return errors.New("原授权已失效")
	}
	return nil
}

func transportKind(e error) string {
	if e == nil {
		return ""
	}
	var cert *tls.CertificateVerificationError
	var host x509.HostnameError
	var invalid x509.CertificateInvalidError
	var unknown x509.UnknownAuthorityError
	var header tls.RecordHeaderError
	if errors.As(e, &cert) || errors.As(e, &host) || errors.As(e, &invalid) || errors.As(e, &unknown) || errors.As(e, &header) {
		return "tls"
	}
	var ne net.Error
	if errors.Is(e, context.DeadlineExceeded) || (errors.As(e, &ne) && ne.Timeout()) {
		return "timeout"
	}
	if errors.Is(e, context.Canceled) {
		return "cancelled"
	}
	return "transport"
}

func (d *checkSample) attempt(began time.Time) {
	d.Attempts++
	d.LastMS = time.Since(began).Milliseconds()
	if d.Attempts == 1 {
		d.FirstMS = d.LastMS
	}
}

func (g *relay) namedSample(ctx context.Context, target string, run sampleFunc) (string, error) {
	info := checkSample{Target: target}
	began := time.Now()
	value, err := g.verifiedSample(ctx, func(sub context.Context, i int) (string, error) {
		start := time.Now()
		v, e := run(sub, i)
		info.attempt(start)
		info.Reason = transportKind(e)
		if sub.Err() != nil && (e == nil || transientTransport(e)) {
			info.Reason = transportKind(sub.Err())
		}
		if e != nil && !transientTransport(e) && info.Reason != "tls" {
			info.Reason = "validation"
		}
		return v, e
	})
	if err == nil {
		return value, nil
	}
	if !g.authorized(true) {
		info.Reason = "permit"
	} else if ctx.Err() != nil {
		info.Reason = transportKind(ctx.Err())
	}
	if info.Reason == "" {
		info.Reason = "unknown"
	}
	info.Elapsed = time.Since(began).Milliseconds()
	return "", &checkError{cause: err, sample: info}
}

// Only describe results observed within this call of checkControls. A second
// matching request is ambiguous: never guess which one produced dig's error.
type controlSlot struct {
	mu   sync.Mutex
	seen int
	last checkSample
}
type controlWindow struct{ ns, ptr controlSlot }

func (w *controlWindow) slot(target string) *controlSlot {
	if w == nil {
		return nil
	}
	switch target {
	case "ns":
		return &w.ns
	case "ptr":
		return &w.ptr
	}
	return nil
}
func (s *controlSlot) begin() {
	if s == nil {
		return
	}
	s.mu.Lock()
	s.seen++
	s.mu.Unlock()
}
func (s *controlSlot) finish(sample checkSample, started time.Time) {
	if s == nil {
		return
	}
	sample.Elapsed = time.Since(started).Milliseconds()
	s.mu.Lock()
	s.last = sample
	s.mu.Unlock()
}
func (s *controlSlot) inspect(target string) checkSample {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.seen != 1 || s.last.Target != target {
		return checkSample{Target: target, Reason: "unknown"}
	}
	return s.last
}
func dnsReason(reason string) string {
	switch reason {
	case "timeout":
		return "本地加密解析等待超时"
	case "permit":
		return "核验许可失效"
	case "upstream":
		return "加密解析上游返回 SERVFAIL"
	case "tls":
		return "加密解析 TLS 验证失败"
	case "http":
		return "加密解析 HTTP 响应异常"
	case "transport":
		return "加密解析传输中断"
	case "invalid":
		return "加密解析响应无效"
	case "cancelled":
		return "本轮请求已取消"
	}
	return "来源未确定"
}
