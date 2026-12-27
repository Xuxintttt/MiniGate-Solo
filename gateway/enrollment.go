package main

// Fixed one-host enrollment protocol. The normal relay never starts an install
// without a one-use, locally authorized plan for the current credential slot.
import (
	"bufio"
	"bytes"
	"context"
	_ "embed"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"

	"golang.org/x/crypto/ssh"
	"mini.gateway/guard/exitpolicy"
)

//go:embed server/policy.py
var serverPolicy []byte

var planRx = regexp.MustCompile("^[0-9a-f]{64}$")
var deviceRx = regexp.MustCompile("^[a-zA-Z][a-zA-Z0-9_.-]{0,14}$")
var errSetup = errors.New("未能核实服务器配置，未授予外网许可")
var errCancelSetup = errors.New("已取消，未保存或修改服务器")

type serverPlan struct {
	Status, Error, Hash, NIC, Tx string
	Seconds                      int
	Package, Stale               bool
}
type setupRequest struct{ Host, Exit, ServerUser, Password, Bind string }
type setupEvent struct {
	Kind, Message, Key, Algorithm, NIC string
	Existing, Package, Stale           bool
	Hash, Tx                           string
}
type localApproval struct {
	Slot, Tx, Hash string
	Expires        int64
	Package        bool
}

func serverFailure(code string) error {
	texts := map[string]string{
		"privilege":         "服务器需要 root 或具有免交互 sudo 权限的管理账户",
		"dependencies":      "服务器需要 Linux、systemd、iproute2 与 Python 3.8 或以上",
		"address":           "两个地址须为不同、可用的公网 IPv4",
		"interface":         "两个公网 IPv4 须已由云平台下发到同一张活动网卡，请核实 IP 和网卡状态",
		"dynamic":           "仅支持固定地址，不接管 DHCP 或即将到期的地址",
		"ssh-endpoint":      "当前 SSH 入口与所填地址不一致，请核对公网管理 IP 和 TCP 22",
		"extras":            "检测到其他公网 IPv4，仅允许专用双地址服务器",
		"route":             "仅支持单一静态 IPv4 默认网关，请核对服务器路由",
		"policy":            "检测到额外策略路由，已停止自动初始化",
		"firewall-conflict": "检测到现有过滤规则、防火墙或容器服务，请使用专用空白服务器",
		"occupied":          "已存在同名组件或尚未结束的事务，未覆盖。请等待回退或用控制台核查",
		"nft-missing":       "服务器缺少 nftables，自动安装仅支持可用的 Debian 或 Ubuntu 软件源",
		"nft":               "服务器内核不支持所需 nftables 规则，或权限不足",
		"package":           "安装 nftables 失败，未开始切换路由。请从系统软件源安装后重试",
		"existing":          "现有双层规则与所填地址不符，未覆盖",
		"changed":           "服务器网络或安装条件在预检后变化，请重新预检",
		"timer":             "未能确认独立回退计时器，拒绝继续",
		"route-drift":       "服务器默认路由已被其他程序改动，请从云控制台核查",
		"route-write":       "无法设置首选源地址，已触发回退检查",
		"route-read":        "首选源地址读回不符，保持阻断",
		"foreign":           "保护组件或规则被修改，请从云控制台核查，未覆盖第三方修改",
		"rollback":          "服务器回退尚未确认，请从云控制台检查",
		"rollback-route":    "原路由恢复尚未确认，请从云控制台检查",
		"rollback-nft":      "原过滤状态恢复尚未确认，请从云控制台检查",
		"services":          "服务器启动服务未通过核验，请检查云控制台",
		"owner":             "服务器组件的归属或内容已改变，请从云控制台核查",
		"missing":           "未找到临时配置，可能已自动回退。请先主动断开，再从配置网络重新预检",
		"in-use":            "检测到其他对外服务，双层出站规则可能使其断线，已停止初始化",
		"expired":           "服务器临时配置已超时，请核对回退状态，再从直连重新配置",
		"tx":                "服务器事务不匹配，请核对当前节点",
		"nft-write":         "未成功载入专用防火墙",
		"nft-read":          "服务器双层规则读回不符，未授权",
	}
	if text := texts[code]; text != "" {
		return errors.New(text)
	}
	return errSetup
}

func strictJSON(data []byte, dest any) bool {
	d := json.NewDecoder(bytes.NewReader(data))
	d.DisallowUnknownFields()
	return d.Decode(dest) == nil && d.Decode(new(any)) == io.EOF
}

// Stop at host-key verification before any user authentication packet.
func inspectHost(ctx context.Context, l login) (string, string, error) {
	raw, err := physical(ctx, l)
	if err != nil {
		return "", "", errors.New("管理入口 TCP 22 不可达，请检查 SSH 和云防火墙")
	}
	defer raw.Close()
	stop := context.AfterFunc(ctx, func() { raw.Close() })
	defer stop()
	raw.SetDeadline(time.Now().Add(12 * time.Second))
	var key, alg string
	cfg := &ssh.ClientConfig{User: l.User, HostKeyAlgorithms: hostAlgs(false),
		HostKeyCallback: func(_ string, _ net.Addr, k ssh.PublicKey) error {
			key = ssh.FingerprintSHA256(k)
			alg = k.Type()
			return errors.New("inspection finished")
		}}
	conn, _, _, _ := ssh.NewClientConn(raw, net.JoinHostPort(l.Host, "22"), cfg)
	if conn != nil {
		conn.Close()
	}
	if ctx.Err() != nil || !fingerprint(key) {
		return "", "", errors.New("无法读取 SSH 主机指纹，未提交密码")
	}
	switch alg {
	case ssh.KeyAlgoED25519, ssh.KeyAlgoECDSA256, ssh.KeyAlgoECDSA384, ssh.KeyAlgoECDSA521, ssh.KeyAlgoRSA:
	default:
		return "", "", errSettings
	}
	return key, alg, nil
}

type cappedOutput struct {
	buf      bytes.Buffer
	overflow bool
}

func (w *cappedOutput) Write(data []byte) (int, error) {
	if w.buf.Len()+len(data) > 4096 {
		w.overflow = true
		return 0, io.ErrShortBuffer
	}
	return w.buf.Write(data)
}

func serverInvocation(c config, verb, hash string) (string, error) {
	// Only canonical IPv4, lowercase hexadecimal and literal verbs reach the shell.
	if !validIP(c.Server.Host, false) || !validIP(c.Target, false) || c.Target == c.Server.Host ||
		c.Mode != "cage" || c.Server.Port != 22 || !userRx.MatchString(c.Server.User) {
		return "", errSettings
	}
	var args string
	switch verb {
	case "inspect", "stage":
		args = verb + " " + c.Server.Host + " " + c.Target + " \"$SSH_CONNECTION\""
		if verb == "stage" {
			if !idRx.MatchString(c.Enrollment) || !planRx.MatchString(hash) {
				return "", errSettings
			}
			args += " " + c.Enrollment + " " + hash
		}
	case "verify", "confirm":
		if !idRx.MatchString(c.Enrollment) {
			return "", errSettings
		}
		args = verb + " " + c.Enrollment
	default:
		return "", errSettings
	}
	prefix := "export PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C; "
	prefix += "if [ ! -x /usr/bin/python3 ]; then echo '{\"error\":\"dependencies\"}'; exit 1; fi; "
	prefix += "if [ \"$(id -u)\" != 0 ]; then sudo -n true 2>/dev/null || { echo '{\"error\":\"privilege\"}'; exit 1; }; set -- sudo -n --; else set --; fi; "
	return prefix + "exec \"$@\" /usr/bin/python3 -I -c 'import sys;SOURCE=sys.stdin.buffer.read(131073);exec(compile(SOURCE,\"minigate-server\",\"exec\"))' " + args, nil
}

func (c config) serverStep(ctx context.Context, client *ssh.Client, verb, hash string) (serverPlan, error) {
	var result serverPlan
	cmd, err := serverInvocation(c, verb, hash)
	if err != nil || len(serverPolicy) > 131072 {
		return result, errSettings
	}
	stop := context.AfterFunc(ctx, func() { client.Close() })
	defer stop()
	s, err := client.NewSession()
	if err != nil {
		return result, errSetup
	}
	defer s.Close()
	var output cappedOutput
	s.Stdin = bytes.NewReader(serverPolicy)
	s.Stdout = &output
	s.Stderr = io.Discard
	err = s.Run(cmd)
	if ctx.Err() != nil || output.overflow || !strictJSON(output.buf.Bytes(), &result) {
		return serverPlan{}, errSetup
	}
	if result.Error != "" {
		return serverPlan{}, serverFailure(result.Error)
	}
	if err != nil {
		return serverPlan{}, errSetup
	}
	switch verb {
	case "inspect":
		if result.Status == "existing" {
			return result, nil
		}
		if result.Status == "plan" && planRx.MatchString(result.Hash) && deviceRx.MatchString(result.NIC) && result.Seconds == 180 {
			return result, nil
		}
	case "stage", "verify", "confirm":
		if result.Tx == c.Enrollment && ((verb != "confirm" && result.Status == "staged") || (verb != "stage" && result.Status == "confirmed")) {
			return result, nil
		}
	}
	return serverPlan{}, errSetup
}

func (r setupRequest) config() (config, error) {
	if !validIP(r.Bind, true) || !validIP(r.Host, false) || !validIP(r.Exit, false) || r.Exit == r.Host ||
		!userRx.MatchString(r.ServerUser) || r.Password == "" || len(r.Password) > 2048 || strings.ContainsAny(r.Password, "\x00\r\n") {
		return config{}, errSettings
	}
	// Early rejection for known-denied prefixes only. Actual country proof is
	// mandatory later, via TLS through the SSH path.
	if state, _ := exitpolicy.CheckExitCountry(r.Exit, nil); state == exitpolicy.Failed {
		return config{}, errors.New("所填出口不符合固定出口地址范围要求")
	}
	return config{Mode: "cage", Country: "KR", Target: r.Exit, Server: login{User: r.ServerUser, Secret: r.Password, Host: r.Host, Bind: r.Bind, Port: 22}}, nil
}

// The provisional server must permit the same SSH direct-tcpip request
// used by the TLS region probe. No application payload is sent here.
func forwardingPreflight(ctx context.Context, client *ssh.Client) error {
	sub, cancel := context.WithTimeout(ctx, 8*time.Second)
	defer cancel()
	probe, err := client.DialContext(sub, "tcp", "1.1.1.1:443")
	if err == nil {
		probe.Close()
		return nil
	}
	var reason *ssh.OpenChannelError
	if errors.As(err, &reason) && reason.Reason == ssh.Prohibited {
		return errors.New("SSH 登录成功，但服务器禁止所需的 TCP 转发。未修改服务器，请核对账户权限")
	}
	return errors.New("SSH 检测通道无法连接 HTTPS 检测端点，未修改服务器")
}

func reviewServer(ctx context.Context, c config, known string, ask func(setupEvent) bool) (setupEvent, error) {
	var zero setupEvent
	key, alg, err := inspectHost(ctx, c.Server)
	if err != nil {
		return zero, err
	}
	if known != "" && key != known {
		return zero, errors.New("SSH 主机公钥与已有节点不同，已停止，未提交密码")
	}
	if !ask(setupEvent{Kind: "fingerprint", Key: key, Algorithm: alg}) {
		return zero, errCancelSetup
	}
	c.Server.Key = key
	client, err := connect(ctx, c.Server)
	if err != nil {
		return zero, err
	}
	defer client.Close()
	sub, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	plan, err := c.serverStep(sub, client, "inspect", "")
	if err != nil {
		return zero, err
	}
	if err = forwardingPreflight(sub, client); err != nil {
		return zero, err
	}
	existing := plan.Status == "existing"
	if existing {
		if err = c.serverProof(sub, client); err != nil {
			return zero, err
		}
	}
	// No SSH session needs to stay open while the operator considers the plan.
	client.Close()
	if !ask(setupEvent{Kind: "plan", Existing: existing, NIC: plan.NIC, Package: plan.Package, Stale: plan.Stale}) {
		return zero, errCancelSetup
	}
	answer := setupEvent{Kind: "approved", Key: key, Package: plan.Package}
	if !existing {
		answer.Tx = nonce()
		answer.Hash = plan.Hash
	}
	return answer, nil
}

func reviewCLI() error {
	if exists("enabled") || exists("stop") || exists("pause") {
		return errSettings
	}
	scanner := bufio.NewScanner(os.Stdin)
	scanner.Buffer(make([]byte, 4096), 24576)
	var request setupRequest
	if !scanner.Scan() || !strictJSON(scanner.Bytes(), &request) {
		return errSettings
	}
	clear(scanner.Bytes())
	c, err := request.config()
	if err != nil {
		return err
	}
	known := ""
	if exists("machine.json") {
		old, err := loadConfig()
		if err != nil {
			return err
		}
		if old.Server.Host == c.Server.Host {
			known = old.Server.Key
		}
	}
	enc := json.NewEncoder(os.Stdout)
	ctx, cancel := context.WithTimeout(context.Background(), 330*time.Second)
	defer cancel()
	approved, err := reviewServer(ctx, c, known, func(event setupEvent) bool {
		return enc.Encode(event) == nil && scanner.Scan() && scanner.Text() == event.Kind+"-accepted" &&
			!exists("enabled") && !exists("stop") && ctx.Err() == nil
	})
	if err != nil {
		return err
	}
	return enc.Encode(approved)
}

func (c config) consumeApproval(path string, now int64) (localApproval, error) {
	if c.Enrollment == "" {
		return localApproval{}, nil
	}
	st, err := os.Lstat(path)
	if os.IsNotExist(err) {
		return localApproval{}, nil
	}
	if err != nil || !st.Mode().IsRegular() || st.Mode().Perm()&0077 != 0 || st.Size() > 1024 || !ownedApproval(st) {
		return localApproval{}, errSettings
	}
	data, err := os.ReadFile(path)
	var permit localApproval
	if err != nil || !strictJSON(data, &permit) || !idRx.MatchString(permit.Tx) || !idRx.MatchString(permit.Slot) ||
		permit.Tx != c.Enrollment || permit.Slot != c.Machine.CredentialSlot || !planRx.MatchString(permit.Hash) ||
		permit.Expires <= now || permit.Expires > now+120 {
		return localApproval{}, errors.New("本次初始化授权已失效，请重新预检")
	}
	if os.Remove(path) != nil {
		return localApproval{}, errSetup
	}
	return permit, nil
}

func prepareApproved(ctx context.Context, c config) error {
	if c.Enrollment == "" {
		return nil
	}
	if !exists("enabled") || exists("stop") || exists("recheck") || exists("pause") {
		return errSettings
	}
	permit, err := c.consumeApproval(filepath.Join(installation, "Private", "setup-intent.json"), time.Now().Unix())
	if err != nil || permit.Hash == "" {
		return err
	}
	if latest, err := loadConfig(); err != nil || !c.same(latest) {
		return errSettings
	}
	timeout := 55 * time.Second
	step := "正在初始化服务器和限时回退保护"
	if permit.Package {
		timeout = 230 * time.Second
		step = "正在安装 nftables 并配置限时回退保护"
	}
	// No open lease exists yet. Refresh just the closed progress message
	// while the server operates, then join before the next phase writes status.
	progress := make(chan struct{})
	finished := make(chan struct{})
	offline("已阻断直连 · " + step)
	go func() {
		defer close(finished)
		start := time.Now()
		ticker := time.NewTicker(2 * time.Second)
		defer ticker.Stop()
		for {
			select {
			case <-ticker.C:
				offline(fmt.Sprintf("已阻断直连 · %s · %d 秒", step, int(time.Since(start).Seconds())))
			case <-progress:
				return
			}
		}
	}()
	defer func() { close(progress); <-finished }()
	sub, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	client, err := connect(sub, c.Server)
	if err != nil {
		return err
	}
	defer client.Close()
	_, err = c.serverStep(sub, client, "stage", permit.Hash)
	if err != nil {
		return err
	}

	return nil
}

func (c config) checkEnrollment(ctx context.Context, client *ssh.Client, confirm bool) error {
	if c.Enrollment == "" {
		return nil
	}
	verb := "verify"
	if confirm {
		verb = "confirm"
	}
	sub, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	_, err := c.serverStep(sub, client, verb, "")
	if err != nil {
		return errors.New("服务器初始化未确认，保持阻断 · " + err.Error())
	}
	return nil
}
