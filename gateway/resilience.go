package main

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"golang.org/x/crypto/ssh"
	"io"
	"net"
	"net/http"
	"syscall"
	"time"
)

// A failed transport handshake is not evidence of a wrong exit. Only retry
// before obtaining any usable HTTP response. A mismatched address, an invalid
// certificate, invalid evidence or an expired lease is always terminal.
var errProbeTransient = errors.New("temporary probe connection error")
var errConnectTransient = errors.New("SSH 连接在传输前中断")

type openFunc func(context.Context, string) (net.Conn, func(), error)

// One retry is safe up to the point we return the new channel to acceptTCP.
// Never reconnect an established stream or replay a byte of application data.
func (g *relay) dialWithRetry(ctx context.Context, addr string, open openFunc) (net.Conn, func(), error) {
	for i := 0; i < 2; i++ {
		if ctx.Err() != nil || !g.available() {
			break
		}
		if i == 1 {
			g.DataConnectRetry.Add(1)
		}
		c, release, e := open(ctx, addr)
		if e == nil {
			if ctx.Err() == nil && g.available() {
				return c, release, nil
			}
			c.Close()
			release()
			break
		}
		if !errors.Is(e, errConnectTransient) || i > 0 || !g.available() || ctx.Err() != nil {
			break
		}
		select {
		case <-g.ctx.Done():
		case <-ctx.Done():
		case <-time.After(140 * time.Millisecond):
		}
	}
	g.DataDialErrors.Add(1)
	return nil, nil, net.ErrClosed
}

func transientTransport(err error) bool {
	if err == nil || errors.Is(err, context.Canceled) {
		return false
	}
	var badCert *tls.CertificateVerificationError
	var hostname x509.HostnameError
	var invalid x509.CertificateInvalidError
	var unknown x509.UnknownAuthorityError
	var record tls.RecordHeaderError
	if errors.As(err, &badCert) || errors.As(err, &hostname) || errors.As(err, &invalid) || errors.As(err, &unknown) || errors.As(err, &record) {
		return false
	}
	var open *ssh.OpenChannelError
	if errors.As(err, &open) {
		return open.Reason == ssh.ConnectionFailed || open.Reason == ssh.ResourceShortage
	}
	var ne net.Error
	if errors.As(err, &ne) && ne.Timeout() {
		return true
	}
	for _, v := range []error{errProbeTransient, context.DeadlineExceeded, io.EOF, io.ErrUnexpectedEOF, syscall.ETIMEDOUT, syscall.ECONNREFUSED, syscall.ECONNRESET, syscall.ECONNABORTED, syscall.EPIPE} {
		if errors.Is(err, v) {
			return true
		}
	}
	return false
}

type sampleFunc func(context.Context, int) (string, error)

func (g *relay) verifiedSample(ctx context.Context, attempt sampleFunc) (string, error) {
	return g.sample(ctx, attempt, []time.Duration{3800 * time.Millisecond, 4600 * time.Millisecond, 5800 * time.Millisecond}, 200*time.Millisecond)
}
func (g *relay) sample(ctx context.Context, attempt sampleFunc, budgets []time.Duration, pause time.Duration) (string, error) {
	// A retry never changes the existing grants or time limits, not even
	// temporarily. The caller must still complete the full evidence round.
	for i, budget := range budgets {
		if ctx.Err() != nil || !g.authorized(true) {
			return "", errors.New("核验许可已过期")
		}
		sub, cancel := context.WithTimeout(ctx, budget)
		value, err := attempt(sub, i)
		expired := sub.Err()
		cancel()
		if ctx.Err() != nil || !g.authorized(true) {
			return "", errors.New("核验期间原许可失效")
		}
		if err == nil && expired == nil {
			if i > 0 {
				g.SampleRecovered.Add(1)
			}
			return value, nil
		}
		if err == nil {
			err = expired
		}
		if !transientTransport(err) {
			return "", err
		}
		if i+1 == len(budgets) {
			break
		}
		g.SampleRetry.Add(1)
		select {
		case <-g.ctx.Done():
			return "", context.Cause(g.ctx)
		case <-ctx.Done():
			return "", ctx.Err()
		case <-time.After(pause * time.Duration(i+1)):
		}
	}
	return "", errors.New("独立出口采样重试仍未取得响应")
}
func (g *relay) ownProbe(ctx context.Context, host string) (string, error) {
	if !probeHost(host) {
		return "", errSettings
	}
	target := "ip4"
	if host == "api64.ipify.org" {
		target = "dual"
	}
	return g.namedSample(ctx, target, func(ctx context.Context, i int) (string, error) {
		tr := &http.Transport{Proxy: nil, DisableKeepAlives: true, TLSClientConfig: &tls.Config{MinVersion: tls.VersionTLS12},
			DialContext: func(_ context.Context, _, addr string) (net.Conn, error) {
				if addr != host+":443" {
					return nil, errSettings
				}
				return g.probeDialFrom(ctx, host, i)
			}}
		defer tr.CloseIdleConnections()
		req, _ := http.NewRequestWithContext(ctx, "GET", "https://"+host+"/", nil)
		req.Header.Set("Cache-Control", "no-cache")
		started := time.Now()
		r, e := tr.RoundTrip(req)
		if e != nil {
			if transientTransport(e) {
				return "", errProbeTransient
			}
			return "", errors.New("独立出口采样无法验证连接或解析结果")
		}
		defer r.Body.Close()
		if e = checkDate(r.Header, started, time.Now()); e != nil {
			return "", e
		}
		if r.StatusCode != http.StatusOK {
			return "", errors.New("出口核验 HTTP 状态异常")
		}
		b, e := io.ReadAll(io.LimitReader(r.Body, 65))
		if e != nil || len(b) > 64 {
			return "", errors.New("出口响应不完整")
		}
		return g.verifySampleIP(string(b))
	})
}
