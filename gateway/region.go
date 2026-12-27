package main

import (
	"context"
	"errors"
	"io"
	"mini.gateway/guard/exitpolicy"
	"net/http"
	"strings"
	"time"
)

func (g *relay) region(ctx context.Context) (string, error) {
	return g.verifiedSample(ctx, g.regionOnce)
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
	if e := checkDate(resp.Header, started, time.Now()); e != nil {
		return "", e
	}
	b, e := io.ReadAll(io.LimitReader(resp.Body, 4096))
	if e != nil || len(b) >= 4096 || resp.StatusCode != 200 {
		return "", errors.New("地区采样失败")
	}
	return g.cfg.observedCountry(string(b))
}
func (c config) observedCountry(trace string) (string, error) {
	m := map[string]string{}
	for _, line := range strings.Split(trace, "\n") {
		k, v, ok := strings.Cut(strings.TrimSpace(line), "=")
		if ok && (k == "ip" || k == "loc") {
			if _, dup := m[k]; dup {
				return "", errors.New("地区采样重复")
			}
			m[k] = v
		}
	}
	if !c.fixed(m["ip"]) || !allowedCountry(m["loc"]) || m["loc"] != c.Country {
		return "", errors.New("固定出口地址或国家与规则不符")
	}
	state, _ := exitpolicy.CheckExitCountry(c.Target, &exitpolicy.Location{IP: m["ip"], CountryCode: m["loc"]})
	if state != exitpolicy.Passed {
		return "", errors.New("原版出口网段核验未通过")
	}
	return m["loc"], nil
}
