package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"golang.org/x/crypto/ssh"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"time"
)

var questions = []string{"egress_policy", "proxy_transport", "dns_transport", "guest_settings", "browser_settings", "filesystem_boundary", "management_boundary", "fail_closed", "udp_policy", "ipv6_policy", "exit_consistency"}

type observation struct {
	Challenge, Session                                        string
	Local, Batch                                              bool
	Response                                                  string
	Timezone, Signature, Files                                bool
	Web, Comparison                                           webObservation
	Term, Native, DNS, TCPDNS, Opcode, RawDNS                 string
	Direct, Physical, V6, UDP, Dot, RawTCP, Admin, Host, Meta *bool
}

func deny(results ...*bool) bool {
	for _, v := range results {
		if v == nil || *v {
			return false
		}
	}
	return true
}
func nonce() string { var b [16]byte; rand.Read(b[:]); return hex.EncodeToString(b[:]) }
func (g *relay) guest(ctx context.Context, mode string) (observation, error) {
	var obs observation
	challenge := nonce()
	if e := g.beginProof(challenge); e != nil {
		return obs, e
	}
	out, err := userCommand(ctx, g.cfg.Machine, "/usr/bin/python3", "-I", installation+"/guest.py", mode, challenge)
	if err != nil {
		return obs, fmt.Errorf("用户态检查 %s 失败 · %w", mode, err)
	}
	if json.Unmarshal([]byte(out), &obs) != nil {
		return obs, errors.New("未取得 Mac 终端或 WebKit 证据")
	}
	if mode != "fault" && obs.Response != challenge+".received" {
		return obs, errors.New("Mac 工作区读写证据无效")
	}
	return obs, nil
}
func (g *relay) mark(key, text string) {
	g.state.Lock()
	g.evidence[key] = text
	g.evidenceTime[key] = time.Now().Unix()
	g.state.Unlock()
}
func (g *relay) stage(s string) { g.state.Lock(); g.phase = s; g.state.Unlock(); g.save() }

type exitReport struct {
	maskedIP, country, zone, language, description string
}

var displayLanguage = regexp.MustCompile("^[A-Za-z]{1,8}(-[A-Za-z0-9]{1,8})*$")

// Called only after the exit, country, time zone and both server rules have
// passed this round. Language is display-only, never an admission condition.
func measuredExit(web webObservation, country string) exitReport {
	octets := strings.Split(web.IP, ".")
	if len(octets) != 4 || !validIP(web.IP, false) || !allowedCountry(country) {
		return exitReport{}
	}
	lang := web.Lang
	if len(lang) > 63 || !displayLanguage.MatchString(lang) {
		lang = "未知"
	}
	masked := octets[0] + "." + octets[1] + ".•••." + octets[3]
	text := strings.Join([]string{masked, country, web.TZ, lang, "双层规则"}, "  /  ")
	return exitReport{maskedIP: masked, country: country, zone: web.TZ, language: lang, description: text}
}

func (g *relay) snapshot() map[string]any {
	g.state.Lock()
	defer g.state.Unlock()
	m := make(map[string]string)
	for k, v := range g.evidence {
		m[k] = v
	}
	x := g.readLocal()
	et := map[string]int64{}
	for k, v := range g.evidenceTime {
		et[k] = v
	}
	open := g.available()
	var observed exitReport
	if open {
		observed = g.observed
	}
	return map[string]any{"link": g.link.Load(), "sshMS": g.handshakeMS, "dnsControlRetries": g.controlRetries.Load(), "stagger": g.stagger.Load(), "serverSecurity": g.readSecurity(), "version": version, "build": controllerBuild, "relayPID": os.Getpid(), "instance": fmt.Sprint(g.start.UnixNano()), "dnsSample": g.browserProof(open), "dnsObservation": g.reverseStatus, "dnsFailed": g.dnsFail.Load(), "dnsEDE22": g.dnsNoAuthority.Load(), "dnsRefused": g.dnsRefused.Load(), "dnsNX": g.dnsNX.Load(), "external": g.cfg.Mode != "standard", "checked": et, "active": x.Active || g.activeFlows.Load() > 0, "serial": x.Serial, "events": x.Events, "interval": int(g.interval().Seconds()), "stage": g.phase, "open": open, "beat": true, "time": time.Now().Unix(), "last": g.last, "until": g.until.Load() / 1000,
		"description": observed.description, "country": observed.country, "zone": observed.zone, "language": observed.language, "exitMasked": observed.maskedIP,
		"probeRetries": g.SampleRetry.Load(), "probeRecoveries": g.SampleRecovered.Load(), "dataConnectRetries": g.DataConnectRetry.Load(), "dataDialFailures": g.DataDialErrors.Load(),
		"dnsRefreshes": g.dnsRefreshes.Load(), "dnsRecoveries": g.dnsRecoveries.Load(),
		"dnsWarmRounds": g.warmRounds.Load(), "dnsWarmResolved": g.warmResolved.Load(),
		"udp": g.UDP.Load(), "stun": g.STUN.Load(), "stunProbe": g.DiagnosticSTUN.Load(), "dataHandshakes": g.linkStarts.Load(), "ice": g.iceReport, "denied": g.Other.Load(), "tcp": g.Flows.Load(), "doh": g.DoH.Load(), "dnsBlocked": g.DirectDNS.Load(), "checks": m}
}

const baseDir = installation

var disk sync.Mutex

func writeStatus(o any) {
	disk.Lock()
	defer disk.Unlock()

	d, _ := json.Marshal(o)
	path := "/private/var/run/minigate-solo.status"
	if os.WriteFile(path+".new", d, 0644) == nil {
		_ = os.Chmod(path+".new", 0644)
		_ = os.Rename(path+".new", path)
	}
}
func (g *relay) save() { writeStatus(g.snapshot()) }
func (g *relay) launch() error {
	ch := exec.Command("/usr/bin/python3", "-I", installation+"/guard.py", "bridge")
	input, err := ch.StdinPipe()
	if err != nil {
		return err
	}
	output, err := ch.StdoutPipe()
	if err != nil {
		return err
	}
	ch.Stderr = os.Stderr
	// Reserve fd 3 for status and challenge requests. Large downloads must
	// never put the heartbeat behind a backlog of IP packets.
	readControl, writeControl, err := os.Pipe()
	if err != nil {
		return err
	}
	ch.ExtraFiles = []*os.File{readControl}
	g.pipe = input
	g.control = writeControl
	if err := ch.Start(); err != nil {
		readControl.Close()
		writeControl.Close()
		return errors.New("本地隧道进程启动失败")
	}
	readControl.Close()
	g.child = ch
	evidence := make(chan audit, 2)
	go g.network(output, evidence)
	select {
	case <-g.ctx.Done():
		return context.Cause(g.ctx)
	case <-time.After(14 * time.Second):
		return errors.New("Mac 防火墙检查超时")
	case <-evidence:
	}
	go func() {
		ticker := time.NewTicker(1500 * time.Millisecond)
		defer ticker.Stop()
		for {
			msg := g.snapshot()
			if g.notify(msg) != nil {
				g.fail("网关心跳中断")
				return
			}
			writeStatus(msg)
			select {
			case <-g.ctx.Done():
				return
			case <-ticker.C:
			}
		}
	}()
	go func() {
		tick := time.NewTicker(200 * time.Millisecond)
		defer tick.Stop()
		for {
			select {
			case <-g.ctx.Done():
				return
			case <-tick.C:
				if !g.auditFresh() || g.mode.Load() == opened && !g.available() {
					g.fail("健康检查或放行许可已过期")
					return
				}
				if exists("pause") {
					g.fail("已手动暂停")
					return
				}
				if exists("recheck") || exists("stop") || !exists("enabled") {

					g.fail("重新验证")
					return
				}
			}
		}
	}()
	return nil
}
func exists(name string) bool { _, err := os.Stat(filepath.Join(baseDir, name)); return err == nil }
func (g *relay) testDeny() error {
	g.stage("保持断网 · 测试代理故障、UDP 和直连")
	before := g.readLocal()
	ctx, cancel := context.WithTimeout(g.ctx, 22*time.Second)
	defer cancel()
	o, e := g.guest(ctx, "fault")
	if e != nil {
		return e
	}
	after, e := g.receipt(ctx)
	if e != nil {
		return e
	}
	if e := g.roundProof(o, before, after, true); e != nil {
		return e
	}
	if !deny(o.Direct, o.Physical) || g.Other.Load() == 0 {
		return errors.New("公网绕行测试未通过")
	}
	g.mark("egress_policy", "全进程默认拒绝，Wi-Fi 无物理网关，公网直连被拒绝")
	if !deny(o.Host, o.Admin, o.Meta) || g.Management.Load() < 1 {
		return errors.New("宿主或链路本地管理端口未隔离")
	}
	g.mark("management_boundary", "管理端口、文件共享端口和元数据探针均被拒绝，局域网只保留受限配对功能")
	if !deny(o.UDP) || g.UDPProbe.Load() < 1 {
		return errors.New("没有取得 UDP 网关拒绝记录")
	}
	g.mark("udp_policy", "网关收到并丢弃 UDP 3478 探针，公网 UDP 全部禁止")
	if !deny(o.V6) {
		return errors.New("公网 IPv6 探针异常")
	}
	g.mark("ipv6_policy", "无可用公网 IPv6 路由或全局地址，物理口与网关拒绝 IPv6")
	if !deny(o.RawTCP, o.Dot) || o.RawDNS != "blocked" || g.DirectDNS.Load() < 3 {
		return errors.New("DNS 53 / 853 直连测试未通过")
	}
	if o.Web.Result != "denied" || o.Term != "denied" || o.DNS != "fail" || o.TCPDNS != "fail" || g.FaultTCP.Load() < 2 || g.FaultDNS.Load() < 2 {
		return fmt.Errorf("代理故障证据不完整 · 网页 %t 终端 %t DNS %t TCPDNS %t 计数 %d/%d", o.Web.Result == "denied", o.Term == "denied", o.DNS == "fail", o.TCPDNS == "fail", g.FaultTCP.Load(), g.FaultDNS.Load())
	}
	g.mark("fail_closed", "放行前拒绝 HTTPS 与解析，终端、WebKit、UDP/TCP DNS 分别实测失败")
	return nil
}
func (g *relay) verify(initial bool) error {
	stage := "正在复核固定出口"
	if initial {
		stage = "仅检测通道开放 · 执行 11 项检查"
		g.mode.Store(checking)
	}
	g.planChecks(initial)
	g.stage(stage)
	before := g.readLocal()
	ctx, cancel := context.WithTimeout(g.ctx, verificationBudget)
	defer cancel()
	c, e := loadConfig()
	if e != nil || !g.cfg.same(c) {
		return errSettings
	}
	type part struct {
		o       observation
		country string
		err     error
	}
	const parts = 7
	results := make(chan part, parts)
	mode := "periodic"
	if initial {
		mode = "initial"
	}
	pc := g.Proxy.Load()
	flows := g.Flows.Load()
	go func() { results <- part{err: trustedMac(ctx, g.cfg)} }()
	go func() {
		if err := g.startCheck(ctx, 1); err != nil {
			results <- part{err: err}
			return
		}
		country, e := g.region(ctx)
		results <- part{country: country, err: e}
	}()
	go func() { results <- part{err: g.cfg.serverProof(ctx, g.up)} }()
	for i, h := range []string{"api.ipify.org", "api64.ipify.org"} {
		go func() {
			if err := g.startCheck(ctx, i+2); err != nil {
				results <- part{err: err}
				return
			}
			_, e := g.ownProbe(ctx, h)
			results <- part{err: e}
		}()
	}
	go func() { o, e := g.guest(ctx, mode); results <- part{o: o, err: e} }()
	var o observation
	var country string
	go func() { results <- part{err: g.proveResolver(ctx)} }()
	for i := 0; i < parts; i++ {
		select {
		case <-ctx.Done():
			return errors.New("检查超时，未续期")
		case res := <-results:
			if res.err != nil {
				return res.err
			}
			if res.country != "" {
				country = res.country
			}
			if res.o.Term != "" {
				o = res.o
				if (o.Term != "denied" && !g.cfg.fixed(o.Term)) || (o.Web.IP != "" && !g.cfg.fixed(o.Web.IP)) || (o.Comparison.IP != "" && !g.cfg.fixed(o.Comparison.IP)) || (o.Native != "" && o.Native != "denied" && !g.cfg.fixed(o.Native)) {
					return errors.New("检测到出口不一致，立即撤销")
				}
			}
		}
	}
	if e := o.Web.pageFailure("web"); e != nil {
		return e
	}
	if e := g.finalObservation(ctx, before, o); e != nil {
		return e
	}
	if !initial {
		if e := o.Comparison.pageFailure("compare"); e != nil {
			return e
		}
	}
	if country == "" || country != g.cfg.Country {
		return errors.New("出口国家或地区与保存值不符")
	}
	if !o.Timezone || !zoneOffsetMatches(g.cfg.Machine.Zone, before.UTC, before.Offset) {
		return errors.New("Mac 时区或 UTC 偏移与保存值不符")
	}
	g.mark("guest_settings", g.cfg.Machine.Zone+" · 本机、守护进程和 HTTPS 时钟已核对")
	if !o.Web.settings(g.cfg.Machine, before.Offset) || (!initial && !o.Comparison.settings(g.cfg.Machine, before.Offset)) {
		return errors.New("WebKit 时区、UTC 偏移、平台或浏览器标识读回未通过")
	}
	g.mark("browser_settings", "WebKit · Mac · "+o.Web.TZ+" · UTC 偏移已核对")
	if o.Term == "denied" || o.Web.Result != "ok" || g.Proxy.Load()-pc < 2 {
		return errors.New("检测通道没有取得有效出口")
	}
	if !g.cfg.fixed(o.Term) || !g.cfg.fixed(o.Web.IP) {
		return errors.New("终端或浏览器出口不一致，保持断网")
	}
	if !initial {
		if o.Native == "denied" || o.Native == "" || o.Comparison.IP == "" || g.Flows.Load()-flows < 2 {
			return errors.New("普通应用的整机出口未能复核")
		}
		if !g.cfg.fixed(o.Native) || !g.cfg.fixed(o.Comparison.IP) {
			return errors.New("整机转发出口不一致")
		}
		g.mark("proxy_transport", "WebKit 与终端各测两条路径，固定出口一致")
	} else {
		g.mark("proxy_transport", "仅核验域名可用的独立检测通道，终端及 WebKit 实测通过")
	}
	if o.DNS != "answer" || o.TCPDNS != "answer" || o.Opcode != "blocked" {
		return errors.New("DNS 解析或异常请求检查失败")
	}
	g.mark("dns_transport", "隧道 DoH · A / NS / 公网 PTR 对照通过，直连 53 / 853 被拒绝")
	if !o.Files || !o.Signature {
		return errors.New("专用目录、网络挂载或官方签名未通过")
	}
	g.mark("filesystem_boundary", "本轮工作区挑战、目录权限、共享挂载、官方签名通过")
	g.mark("egress_policy", "主规则与子规则、物理网卡、路由和独立守护已核对")
	g.mark("management_boundary", "本轮局域网、回环控制端口、虚拟管理和元数据请求已拒绝")
	g.mark("ipv6_policy", "无公网 IPv6 地址和路由，本轮 IPv6 探针已拒绝")
	g.mark("udp_policy", "6 端口与 STUN 已拦截 · "+o.Web.candidateLabel())
	g.mark("exit_consistency", "多路静态 IPv4、地区与服务器双层规则已核对")
	if c2, e := loadConfig(); e != nil || !g.cfg.same(c2) {
		return errSettings
	}
	if initial && c.Enrollment != "" {
		// Authorize permanent changes only after every independent proof.
		// Never hold the evidence lock during SSH I/O or freeze heartbeats.
		g.state.Lock()
		e := g.admissionReady(initial)
		g.state.Unlock()
		if e != nil {
			return e
		}
		g.stage("11 项证据齐全 · 正在确认服务器规则")
		if e = c.checkEnrollment(ctx, g.up, true); e != nil {
			return e
		}
		if e = c.serverProof(ctx, g.up); e != nil {
			return e
		}
		if after, e := loadConfig(); e != nil || !g.cfg.same(after) {
			return errSettings
		}
	}
	g.state.Lock()
	if e := g.admissionReady(initial); e != nil {
		g.state.Unlock()
		return e
	}
	if ctx.Err() != nil {
		g.state.Unlock()
		return errors.New("核验超时，未授权")
	}
	g.iceReport = o.Web.report(initial)
	g.observed = measuredExit(o.Web, country)
	g.last = time.Now().UTC().Format(time.RFC3339)
	lease := g.interval() + 25*time.Second
	g.until.Store(time.Now().Add(lease).UnixMilli())
	g.monoLease.Store(time.Since(g.start).Milliseconds() + lease.Milliseconds())
	g.mode.Store(opened)
	g.state.Unlock()
	g.refreshReverse()
	g.recordLink()
	g.stage("整机已放行 · 固定 IPv4")
	return nil
}

// Caller holds state. Both confirmation and the final transition to opened
// must observe an exact, fresh set of eleven results.
func (g *relay) completeEvidence() error {
	for _, id := range questions {
		if g.evidence[id] == "" {
			return fmt.Errorf("缺少必检项 %s", id)
		}
	}
	if len(g.evidence) != len(questions) {
		return errors.New("检测清单不完整")
	}
	return nil
}

func (g *relay) admissionReady(initial bool) error {
	if err := g.completeEvidence(); err != nil {
		return err
	}
	if !g.auditFresh() || g.ctx.Err() != nil || (!initial && !g.available()) || (initial && g.mode.Load() != checking) || exists("pause") || exists("stop") || exists("recheck") || !exists("enabled") {
		return errors.New("原授权已失效")
	}
	return nil
}
func watchLink(g *relay, s *ssh.Client) {
	t := time.NewTicker(5 * time.Second)
	defer t.Stop()
	for {
		select {
		case <-g.ctx.Done():
			return
		case <-t.C:
		}
		result := make(chan error, 1)
		go func() { _, _, e := s.SendRequest("keepalive@openssh.com", true, nil); result <- e }()
		select {
		case <-g.ctx.Done():
			return
		case e := <-result:
			if e == nil {
				continue
			}
		case <-time.After(6 * time.Second):
		}
		g.fail("SSH 通道失去响应")
		return
	}
}

func (g *relay) finalObservation(ctx context.Context, before audit, o observation) error {
	after, e := g.receipt(ctx)
	if e != nil {
		return e
	}
	if e = g.roundProof(o, before, after, false); e != nil {
		return e
	}
	if before.Offset != after.Offset {
		return errors.New("系统时间设置发生变化")
	}
	return nil
}

func (g *relay) stopBridge() {
	if g.child == nil {
		return
	}
	g.cancel(context.Canceled)
	_ = g.control.Close()
	_ = g.pipe.Close()
	done := make(chan struct{})
	go func() { g.child.Wait(); close(done) }()
	select {
	case <-done:
	case <-time.After(4 * time.Second):
		g.child.Process.Kill()
		<-done
	}
}
