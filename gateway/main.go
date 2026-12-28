package main

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
	"time"
)

func logEvent(name string, o map[string]any) {
	disk.Lock()
	defer disk.Unlock()
	path := filepath.Join(installation, "Private", "history.jsonl")
	if st, e := os.Stat(path); e == nil && st.Size() > 3*1024*1024 {
		os.Rename(path, path+".old")
	}
	f, e := os.OpenFile(path, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0600)
	if e == nil {
		defer f.Close()
		delete(o, "serverSecurity") // dynamic counters do not belong to the detailed history
		delete(o, "dnsSample")      // one-use browser correlation is never written to history
		o["event"] = name
		o["time"] = time.Now().Unix()
		json.NewEncoder(f).Encode(o)
	}
}
func offline(msg string) {
	writeStatus(map[string]any{"open": false, "stage": msg, "time": time.Now().Unix()})
}

// Read independently of network probes, which may be waiting for a timeout.
func (g *relay) watchProfile(interval time.Duration) {
	tick := time.NewTicker(interval)
	defer tick.Stop()
	for {
		select {
		case <-g.ctx.Done():
			return
		case <-tick.C:
			c, e := loadConfig()
			if e != nil || !g.cfg.same(c) {
				g.fail("已保存的配置无法读取或发生变化，重新核验")
				return
			}
		}
	}
}

// Leave the full 20-second verification window plus two seconds for ticker
// granularity and scheduling. A switch to idle must not defer renewal of a
// shorter active lease. This is scheduling only: verify owns both deadlines.
const verificationBudget = 20 * time.Second
const renewalLead = verificationBudget + 2*time.Second

func (g *relay) renewalDue(now, completed time.Time) bool {
	wallLeft := g.until.Load() - now.UnixMilli()
	monoLeft := g.monoLease.Load() - now.Sub(g.start).Milliseconds()
	return min(wallLeft, monoLeft) <= renewalLead.Milliseconds() ||
		now.Sub(completed) >= g.interval()
}

func run(parent context.Context, c config) (err error) {
	ctx, cancel := context.WithCancelCause(parent)
	defer cancel(context.Canceled)
	if err := trustedMac(ctx, c); err != nil {
		return err
	}
	if err := prepareApproved(ctx, c); err != nil {
		return err
	}
	if c.Enrollment != "" {
		offline("正在重新连接 SSH，核验服务器和独立出口")
	} else {
		offline("正在核验 SSH 主机身份与独立出口")
	}
	attempt := newRecord()
	stopProgress := reportDial(ctx, attempt, offline)
	up, e := connectObserved(ctx, c.Server, attempt)
	stopProgress()
	attempt.publish()
	if e != nil {
		if errors.Is(e, errConnectTransient) {
			switch attempt.Code {
			case "tcp_timeout":
				return errors.New("出口 · TCP 建连超时")
			case "ssh_timeout":
				if attempt.Pinned {
					return errors.New("出口 · SSH 握手超时，已确认主机指纹")
				}
				if attempt.First < 0 {
					return errors.New("出口 · SSH 握手超时，未收到首字节")
				}
				return errors.New("出口 · SSH 握手超时，尚未核对指纹")
			}
		}
		return errors.New("出口 · " + e.Error())
	}
	defer up.Close()
	if err := c.checkEnrollment(ctx, up, false); err != nil {
		return err
	}
	g := newRelay(ctx, c, nil, up)
	g.primary = attempt.conn
	g.handshakeMS = attempt.SSH
	g.recordLink()
	stop := context.AfterFunc(g.ctx, func() { up.Close() })
	defer stop()
	defer func() {
		if reason := context.Cause(g.ctx); reason != nil {
			err = reason
		}
		g.mode.Store(locked)
		if v := socketSample(attempt.conn); v != nil {
			attempt.Link = v
		} else {
			attempt.Link = g.link.Load()
		}
		var fault *checkError
		if errors.As(err, &fault) {
			attempt.Check = &fault.sample
		}
		attempt.publish()
		g.cancel(err)
		up.Close()
		g.tr.CloseIdleConnections()
		reason := "连接结束"
		if err != nil {
			reason = err.Error()
		}
		offline(reason)
		logEvent("closed", map[string]any{"stage": reason, "open": false, "tcp": g.Flows.Load(), "udp": g.UDP.Load(), "stun": g.STUN.Load(), "check": attempt.Check, "link": attempt.Link})
	}()
	go g.watchProfile(time.Second)

	go watchLink(g, up)

	go func() { up.Wait(); g.fail("出口 SSH 已中断") }()
	if e = trustedMac(ctx, c); e != nil {
		return e
	}
	defer func() { g.recordLink(); g.cancel(err); g.stopBridge() }()
	if e = g.launch(); e != nil {
		return e
	}
	if e = g.testDeny(); e != nil {
		return e
	}
	if e = g.verify(true); e != nil {
		return e
	}
	logEvent("open", g.snapshot())
	if c.Machine.DeviceAuth == keyedDevice {
		go g.watchServer(up)
	}
	go g.warmClientDNS()
	started := time.Now()
	completed := started
	tick := time.NewTicker(time.Second)
	defer tick.Stop()
	for {
		select {
		case <-g.ctx.Done():
			return context.Cause(g.ctx)
		case <-tick.C:
			if time.Since(started) >= 24*time.Hour {
				return errors.New("24 小时已到，重新全检")
			}
			if !g.renewalDue(time.Now(), completed) {
				continue
			}
			if err = g.verify(false); err != nil {
				return err
			}
			// A slow successful round has just provided fresh evidence. Do not
			// immediately start a second round on a queued tick.
			completed = time.Now()
			logEvent("renew", g.snapshot())
		}
	}
}
func critical(msg string) bool {
	for _, part := range []string{"规则不匹配", "公钥", "身份验证", "出口不一致", "地址或国家", "规则不符", "与保存值不符", "WebRTC 候选异常"} {
		if strings.Contains(msg, part) {
			return true
		}
	}
	return false
}
func heartbeat(ctx context.Context) {
	const path = "/private/var/run/minigate-solo.relay"
	ticker := time.NewTicker(time.Second)
	defer ticker.Stop()
	for {
		data, err := json.Marshal(map[string]any{"pid": os.Getpid(), "utc": float64(time.Now().UnixMilli()) / 1000})
		if err == nil && os.WriteFile(path+".tmp", data, 0600) == nil {
			_ = os.Rename(path+".tmp", path)
		}
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		}
	}
}
func main() {
	if os.Geteuid() != 0 {
		return
	}
	if len(os.Args) == 2 && os.Args[1] == "--review-server" {
		if e := reviewCLI(); e != nil {
			json.NewEncoder(os.Stdout).Encode(setupEvent{Kind: "error", Message: e.Error()})
			os.Exit(1)
		}
		return
	}
	if len(os.Args) == 2 && os.Args[1] == "--verify" {
		c, e := loadConfig()
		if e == nil {
			e = trustedMac(context.Background(), c)
		}
		if e != nil {
			println(e.Error())
			os.Exit(1)
		}
		println("配置及组件校验通过")
		return
	}
	if len(os.Args) != 1 || !exists("enabled") || exists("stop") {
		return
	}
	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	go heartbeat(ctx)
	defer cancel()
	go func() {
		tick := time.NewTicker(200 * time.Millisecond)
		defer tick.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-tick.C:
				if !exists("enabled") || exists("stop") || exists("recheck") {
					cancel()
					return
				}
			}
		}
	}()
	offline("正在核对本机配置和系统钥匙串")
	c, e := loadConfig()
	if e == nil {
		e = run(ctx, c)
	}
	if ctx.Err() != nil {
		offline("整机转发已停止")
		return
	}
	if e != nil {
		var proc *exec.ExitError
		msg := e.Error()
		if errors.As(e, &proc) {
			msg = "本机核验进程已停止"
		}
		if critical(msg) {
			msg += " · 需要重新核对配置"
		}
		offline(msg + " · 已阻断直连，稍后自动重试")
		logEvent("retry", map[string]any{"stage": msg, "open": false})
		os.Exit(1)
	}
}
