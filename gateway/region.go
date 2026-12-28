package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"mini.gateway/guard/exitpolicy"
	"net/http"
	"strings"
	"time"
)

const maxRegionBody = 4096 // exclusive

var errRegionReadInterrupted = fmt.Errorf("地区采样正文传输中断: %w", errProbeTransient)

func (g *relay) region(ctx context.Context) (string, error) {
	// Keep the shared time limits and permit checks. Retain a bounded reason
	// if the final attempt was interrupted, without exposing response text.
	var last error
	country, err := g.namedSample(ctx, "region", func(attempt context.Context, i int) (string, error) {
		v, e := g.regionOnce(attempt, i)
		last = e
		return v, e
	})
	if err != nil && last == errRegionReadInterrupted && ctx.Err() == nil && g.authorized(true) {
		return "", errors.New("地区采样正文传输中断，重试仍未完成")
	}
	return country, err
}
func (g *relay) regionOnce(ctx context.Context, _ int) (string, error) {
	req, _ := http.NewRequestWithContext(ctx, "GET", "https://1.1.1.1/cdn-cgi/trace", nil)
	req.Header.Set("Cache-Control", "no-cache")
	started := time.Now()
	resp, e := g.tr.RoundTrip(req)
	if e != nil {
		if transientTransport(e) {
			return "", errProbeTransient
		}
		return "", errors.New("固定出口地区连接验证失败")
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return "", fmt.Errorf("地区采样 HTTP 状态异常 (%d)", resp.StatusCode)
	}
	if e := checkDate(resp.Header, started, time.Now()); e != nil {
		return "", e
	}
	if resp.ContentLength >= maxRegionBody {
		return "", errors.New("地区采样正文过长")
	}
	b, e := io.ReadAll(io.LimitReader(resp.Body, maxRegionBody))
	if len(b) >= maxRegionBody {
		return "", errors.New("地区采样正文过长")
	}
	if resp.ContentLength > 0 && (int64(len(b)) > resp.ContentLength || (e == nil && int64(len(b)) != resp.ContentLength)) {
		return "", errors.New("地区采样正文长度不符")
	}
	if e != nil {
		if !transientTransport(e) {
			return "", errors.New("地区采样正文读取失败")
		}
		// A partial response can disprove the configured exit, never prove it.
		if _, conflict := g.cfg.regionFields(string(b)); conflict != nil {
			return "", conflict
		}
		return "", errRegionReadInterrupted
	}
	return g.cfg.observedCountry(string(b))
}
func (c config) regionFields(trace string) (map[string]string, error) {
	m := map[string]string{}
	for _, line := range strings.Split(trace, "\n") {
		k, v, ok := strings.Cut(strings.TrimSpace(line), "=")
		if ok && (k == "ip" || k == "loc") {
			if _, dup := m[k]; dup {
				return nil, errors.New("地区采样重复")
			}
			if (k == "ip" && !c.fixed(v)) || (k == "loc" && (!allowedCountry(v) || v != c.Country)) {
				return nil, errors.New("固定出口地址或国家与规则不符")
			}
			m[k] = v
		}
	}
	return m, nil
}
func (c config) observedCountry(trace string) (string, error) {
	m, err := c.regionFields(trace)
	if err != nil {
		return "", err
	}
	if len(m) != 2 {
		return "", errors.New("固定出口地址或国家与规则不符")
	}
	state, _ := exitpolicy.CheckExitCountry(c.Target, &exitpolicy.Location{IP: m["ip"], CountryCode: m["loc"]})
	if state != exitpolicy.Passed {
		return "", errors.New("原版出口网段核验未通过")
	}
	return m["loc"], nil
}
