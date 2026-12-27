package main

import (
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"golang.org/x/crypto/ssh"
	"net"
	"net/netip"
	"os"
	"os/exec"
	"regexp"
	"strings"
	"time"
	_ "time/tzdata"
)

type machine struct {
	DeviceAuth                                                                                             string
	Gateway, Endpoint, Version, ID, PC, Mac, Mask, Nic, User, Zone, Key, Original, CredentialSlot, Country string
	UID                                                                                                    int
}

type record struct {
	KeyProfile                                                                          string
	Version, Mode, PC, Mac, MacUser, MacKey, Host, ServerUser, ServerKey, Exit, Country string
	Port                                                                                int
	MacPassword, Password, Private, Enrollment                                          string
	UsePair                                                                             bool
	Machine                                                                             machine
}

const installation = "/Library/MiniGateSolo"

var profileFail = errors.New("独立凭据暂不可用，等待本机重试")

// Legacy installations keep the original KeyBox and keychain item. A
// configured slot always uses NodeBox, with no fallback to a different node.
func credentialCommand(ctx context.Context, slot string) (*exec.Cmd, error) {
	if slot == "" {
		return exec.CommandContext(ctx, installation+"/KeyBox", "fetch"), nil
	}
	if !idRx.MatchString(slot) {
		return nil, errSettings
	}
	return exec.CommandContext(ctx, installation+"/NodeBox", "fetch", slot), nil
}

func loadConfig() (c config, err error) {
	data, e := os.ReadFile(installation + "/machine.json")
	if e != nil || json.Unmarshal(data, &c.Machine) != nil {
		return c, profileFail
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	cmd, e := credentialCommand(ctx, c.Machine.CredentialSlot)
	if e != nil {
		return c, e
	}
	raw, e := cmd.Output()
	defer clear(raw)
	if e != nil || len(raw) > 16384 {
		return c, profileFail
	}
	var r record
	if json.Unmarshal(raw, &r) != nil || r.Version != version || r.Mode != "cage" || !validTransport(r, c.Machine) || r.Host != c.Machine.Endpoint || r.Exit == r.Host || r.MacPassword != "" {
		return c, errSettings
	}
	m := c.Machine
	r.Machine = m
	r.Mac = m.Mac
	r.PC = m.PC
	r.MacKey = m.Key
	r.MacUser = m.User
	if e = r.checkMac(); e != nil {
		return c, e
	}
	if e = r.checkServer(); e != nil {
		return c, e
	}
	if !sameNet(m.Mac, m.Gateway, m.Mask) || !nicRx.MatchString(m.Nic) {
		return c, errSettings
	}
	c.Server = login{User: r.ServerUser, Secret: r.Password, Private: r.Private, Host: r.Host, Bind: m.Mac, Key: r.ServerKey, Port: r.Port}
	c.Mode = r.Mode
	if r.Enrollment != "" && (!idRx.MatchString(r.Enrollment) || !idRx.MatchString(m.CredentialSlot) || r.Country != "KR" || m.Zone != "Asia/Seoul") {
		return c, errSettings
	}
	c.Enrollment = r.Enrollment
	c.Target = r.Exit
	c.Country = r.Country
	c.finger = sha256.Sum256(append(data, raw...))
	return c, nil
}

const keyedDevice = "mgsolo-v1"

// A profile is either password-based or bound to the dedicated key slot.
// Missing or conflicting enrollment must fail closed, never try the other method.
func validTransport(r record, m machine) bool {
	if m.DeviceAuth == "" && r.KeyProfile == "" {
		return r.Password != "" && r.Private == ""
	}
	if m.DeviceAuth != keyedDevice || r.KeyProfile != keyedDevice || !idRx.MatchString(m.CredentialSlot) || r.ServerUser != "mgsolo" || r.Password != "" || r.Private == "" || r.Enrollment != "" {
		return false
	}
	k, err := ssh.ParsePrivateKey([]byte(r.Private))
	return err == nil && k.PublicKey().Type() == ssh.KeyAlgoED25519
}
func validIP(s string, lan bool) bool {
	a, e := netip.ParseAddr(s)
	if e != nil || !a.Is4() || a.String() != s {
		return false
	}
	if lan {
		return a.IsPrivate()
	}
	return publicHost(s)
}
func fingerprint(s string) bool {
	v, ok := strings.CutPrefix(s, "SHA256:")
	if !ok {
		return false
	}
	b, e := base64.RawStdEncoding.DecodeString(v)
	return e == nil && len(b) == 32 && base64.RawStdEncoding.EncodeToString(b) == v
}
func sameNet(a, b, mask string) bool {
	if !validIP(a, true) || !validIP(b, true) || a == b || net.ParseIP(mask).To4() == nil {
		return false
	}
	m := net.IPMask(net.ParseIP(mask).To4())
	k, _ := m.Size()
	if k < 8 || k > 30 {
		return false
	}
	aa := net.ParseIP(a).To4()
	bb := net.ParseIP(b).To4()
	n := aa.Mask(m)
	if !n.Equal(bb.Mask(m)) {
		return false
	}
	e := append(net.IP(nil), n...)
	for i := range e {
		e[i] |= ^m[i]
	}
	return !n.Equal(aa) && !n.Equal(bb) && !e.Equal(aa) && !e.Equal(bb)
}

var userRx = regexp.MustCompile("^[a-zA-Z0-9_][a-zA-Z0-9_.-]{0,62}$")
var codeRx = regexp.MustCompile("^[A-Z]{2}$")
var idRx = regexp.MustCompile("^[0-9a-f]{32}$")
var nicRx = regexp.MustCompile("^en[0-9]{1,3}$")
var zoneRx = regexp.MustCompile("^[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+)*$")

// ISO 3166-1 alpha-2. The existing exit policy separately denies mainland
// addresses, including a matching IPv4 prefix with a different reported code.
const isoCountries = " " + "AD AE AF AG AI AL AM AO AQ AR AS AT AU AW AX AZ BA BB BD BE BF BG BH BI " +
	"BJ BL BM BN BO BQ BR BS BT BV BW BY BZ CA CC CD CF CG CH CI CK CL CM CN " +
	"CO CR CU CV CW CX CY CZ DE DJ DK DM DO DZ EC EE EG EH ER ES ET FI FJ FK " +
	"FM FO FR GA GB GD GE GF GG GH GI GL GM GN GP GQ GR GS GT GU GW GY HK HM " +
	"HN HR HT HU ID IE IL IM IN IO IQ IR IS IT JE JM JO JP KE KG KH KI KM KN " +
	"KP KR KW KY KZ LA LB LC LI LK LR LS LT LU LV LY MA MC MD ME MF MG MH MK " +
	"ML MM MN MO MP MQ MR MS MT MU MV MW MX MY MZ NA NC NE NF NG NI NL NO NP " +
	"NR NU NZ OM PA PE PF PG PH PK PL PM PN PR PS PT PW PY QA RE RO RS RU RW " +
	"SA SB SC SD SE SG SH SI SJ SK SL SM SN SO SR SS ST SV SX SY SZ TC TD TF " +
	"TG TH TJ TK TL TM TN TO TR TT TV TW TZ UA UG UM US UY UZ VA VC VE VG VI " +
	"VN VU WF WS YE YT ZA ZM ZW" + " "

func allowedCountry(code string) bool {
	return codeRx.MatchString(code) && code != "CN" && strings.Contains(isoCountries, " "+code+" ")
}

func configuredZone(name string) (*time.Location, error) {
	if name == "Local" || len(name) > 125 || !zoneRx.MatchString(name) {
		return nil, errSettings
	}
	return time.LoadLocation(name)
}

func zoneOffsetMatches(name string, atMillis int64, offset int) bool {
	location, err := configuredZone(name)
	if err != nil || atMillis <= 0 {
		return false
	}
	_, seconds := time.UnixMilli(atMillis).In(location).Zone()
	return offset == -seconds/60
}

func (r record) checkMac() error {
	m := r.Machine
	if !validIP(r.PC, true) || !validIP(r.Mac, true) || !sameNet(r.PC, r.Mac, m.Mask) {
		return errors.New("本机地址和局域网管理地址冲突")
	}
	if !fingerprint(r.MacKey) || !userRx.MatchString(r.MacUser) {
		return errors.New("Mac 登录名或主机公钥指纹无效")
	}
	if m.Version != version || m.User != r.MacUser || m.UID < 501 || m.PC != r.PC || m.Mac != r.Mac || m.Key != r.MacKey || !idRx.MatchString(m.ID) || !nicRx.MatchString(m.Nic) {
		return errors.New("本机身份与网络快照不符")
	}
	if _, e := configuredZone(m.Zone); e != nil {
		return errors.New("Mac 时区无法识别")
	}
	return nil
}
func (r record) checkServer() error {
	if r.Mode != "cage" {
		return errors.New("需要已核准的固定出口配置")
	}
	if !validIP(r.Host, false) || r.Port < 1 || r.Port > 65535 || !userRx.MatchString(r.ServerUser) {
		return errors.New("请核对 SSH 服务器的公网 IPv4、端口和用户名")
	}
	if !fingerprint(r.ServerKey) {
		return errors.New("请用独立可信来源核对服务器的 SHA256 主机指纹")
	}
	if r.ServerKey == r.MacKey {
		return errors.New("两端主机身份不能相同")
	}
	if r.Machine.Country != "" && r.Machine.Country != r.Country {
		return errors.New("本机登记的出口国家或地区与钥匙串不符")
	}
	if !validIP(r.Exit, false) || !allowedCountry(r.Country) {
		return errors.New("请独立填写允许的静态公网 IPv4 和两字母国家地区代码，请遵守原 Cage 出口约束")
	}
	if r.Mode == "cage" && r.Port != 22 {
		return errSettings
	}
	if r.Mode != "cage" && r.Private == "" && r.Password == "" {
		return errors.New("请输入 SSH 密码或选择私钥")
	}
	return nil
}
func (c config) same(d config) bool {
	return c.finger == d.finger && c.Mac == d.Mac && c.Server == d.Server && c.Mode == d.Mode && c.Enrollment == d.Enrollment && c.Machine == d.Machine && c.Target == d.Target && c.Country == d.Country
}
func hostAlgs(mac bool) []string {
	if mac {
		return []string{ssh.KeyAlgoED25519}
	}
	return []string{ssh.KeyAlgoED25519, ssh.KeyAlgoECDSA256, ssh.KeyAlgoECDSA384, ssh.KeyAlgoECDSA521, ssh.KeyAlgoRSASHA512, ssh.KeyAlgoRSASHA256}
}
func methods(l login) ([]ssh.AuthMethod, error) {
	if l.Private == "" {
		if l.Secret == "" {
			return nil, errors.New("缺少 SSH 身份验证信息")
		}
		return []ssh.AuthMethod{ssh.Password(l.Secret)}, nil
	}
	var k ssh.Signer
	var e error
	if l.Secret != "" {
		k, e = ssh.ParsePrivateKeyWithPassphrase([]byte(l.Private), []byte(l.Secret))
	} else {
		k, e = ssh.ParsePrivateKey([]byte(l.Private))
	}
	if e != nil {
		return nil, errors.New("无法读取私钥，检查 OpenSSH 格式和密钥口令")
	}
	return []ssh.AuthMethod{ssh.PublicKeys(k)}, nil
}
