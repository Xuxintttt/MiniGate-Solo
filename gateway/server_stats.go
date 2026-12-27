package main

import (
	"context"
	"encoding/json"
	"errors"
	"golang.org/x/crypto/ssh"
	"io"
	"strings"
	"time"
)

// Read-only transport, used only after the original admission checks.
// A missing, stale or malformed response is never used to grant access.
type serverStats struct {
	data     map[string]int64
	received time.Time
}

var summaryFields = []string{"version", "since", "updated", "failed", "invalid", "penalties", "blocked", "active", "mac", "admin", "unknown", "other", "maxstart", "errors", "lastAlert", "lastMac", "lastAdmin"}

func decodeStats(raw string, now time.Time) (*serverStats, error) {
	var fields map[string]json.RawMessage
	if len(raw) == 0 || len(raw) > 2048 || json.Unmarshal([]byte(raw), &fields) != nil || len(fields) != len(summaryFields) {
		return nil, errors.New("invalid server metrics")
	}
	out := make(map[string]int64)
	for _, n := range summaryFields {
		var v int64
		b, ok := fields[n]
		if !ok || string(b) == "null" || json.Unmarshal(b, &v) != nil || v < 0 || v > 1<<52 {
			return nil, errors.New("invalid metric")
		}
		out[n] = v
	}
	if out["version"] != 1 || out["since"] <= 0 || out["since"] > out["updated"] || out["updated"] < now.Unix()-45 || out["updated"] > now.Unix()+10 {
		return nil, errors.New("stale metrics")
	}
	for _, k := range []string{"lastAlert", "lastMac", "lastAdmin"} {
		if out[k] > out["updated"]+1 {
			return nil, errors.New("invalid timestamp")
		}
	}
	return &serverStats{data: out, received: now}, nil
}
func (g *relay) readSecurity() map[string]int64 {
	d := g.security.Load()
	if d == nil || !g.available() || g.cfg.Machine.DeviceAuth != keyedDevice || time.Since(d.received) > 50*time.Second || time.Now().Unix()-d.data["updated"] > 65 {
		return nil
	}
	return d.data
}
func (g *relay) watchServer(up *ssh.Client) {
	for g.ctx.Err() == nil {
		ctx, cancel := context.WithTimeout(g.ctx, 6*time.Second)
		info := fetchStats(ctx, up)
		cancel()
		g.security.Store(info)
		select {
		case <-g.ctx.Done():
			return
		case <-time.After(30 * time.Second):
		}
	}
}
func fetchStats(ctx context.Context, up *ssh.Client) *serverStats {
	s, err := up.NewSession()
	if err != nil {
		return nil
	}
	defer s.Close()
	stop := context.AfterFunc(ctx, func() { s.Close() })
	defer stop()
	pipe, err := s.StdoutPipe()
	if err != nil || s.Start("minigate-status-v1") != nil {
		return nil
	}
	raw, err := io.ReadAll(io.LimitReader(pipe, 2049))
	if err != nil || len(raw) > 2048 || s.Wait() != nil || ctx.Err() != nil {
		return nil
	}
	v, _ := decodeStats(strings.TrimSpace(string(raw)), time.Now())
	return v
}
