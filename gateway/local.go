package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
)

// The WebKit test and workspace read/write challenge always run as the owner,
// inside their GUI session. No untrusted commands or environment are accepted.
func userCommand(ctx context.Context, m machine, exe string, args ...string) (string, error) {
	if m.UID < 501 || !userRx.MatchString(m.User) || (exe != "/usr/bin/dig" && exe != "/usr/bin/python3" && exe != "/usr/bin/dscacheutil") {
		return "", errSettings
	}
	if exe == "/usr/bin/dscacheutil" && (len(args) != 5 || args[0] != "-q" || args[1] != "host" || args[2] != "-a" || args[3] != "name" || !slices.Contains(clientHosts[:], args[4])) {
		return "", errSettings
	}
	a := []string{"asuser", strconv.Itoa(m.UID), "/usr/bin/sudo", "-n", "-H", "-u", "#" + strconv.Itoa(m.UID), "--", exe}
	cmd := exec.CommandContext(ctx, "/bin/launchctl", append(a, args...)...)
	cmd.Dir = "/"
	cmd.WaitDelay = 2000000000
	raw, e := cmd.Output()
	if ctx.Err() != nil {
		return "", errors.New("用户态组件超时")
	}
	if e != nil {
		if x, ok := e.(*exec.ExitError); ok {
			return "", errors.New("普通用户检查进程退出码 " + strconv.Itoa(x.ExitCode()))
		}
	}
	if e != nil || len(raw) > 65536 {
		return "", errors.New("无法以普通用户身份执行本轮检查")
	}
	return strings.TrimSpace(string(raw)), nil
}
func trustedMac(ctx context.Context, c config) error {
	required := []string{"Identity", "Inventory", "KeyBox", "NodeBox", "WebProbe", "browser.js", "cleanup.py", "guard.py", "guest.py", "local.minigate.solo.plist", "location", "network.py", "policy.py", "release.py", "runtime/psutil/__init__.py", "runtime/psutil/_common.py", "runtime/psutil/_ntuples.py", "runtime/psutil/_psosx.py", "runtime/psutil/_psposix.py", "runtime/psutil/_psutil_osx.abi3.so", "solo.py"}
	for _, n := range required {
		if len(bundleFiles[n]) != 64 {
			return errors.New("本机清单缺少组件")
		}
	}
	if len(bundleFiles) != len(required) {
		return errors.New("组件清单不完整")
	}
	for name, hash := range bundleFiles {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		file := filepath.Join(installation, name)
		s, e := os.Lstat(file)
		if e != nil || !s.Mode().IsRegular() || s.Mode().Perm()&0022 != 0 || s.Size() > 32<<20 {
			return errors.New("本机文件类型或权限异常")
		}
		b, e := os.ReadFile(file)
		h := sha256.Sum256(b)
		if e != nil || hex.EncodeToString(h[:]) != hash {
			return errors.New("单机网关组件与发行包不符")
		}
	}
	out, err := exec.CommandContext(ctx, "/usr/bin/stat", "-f", "%u", "/dev/console").Output()
	if err != nil || strings.TrimSpace(string(out)) != strconv.Itoa(c.Machine.UID) {
		return errors.New("等待已配对用户登录 Mac 桌面")
	}
	return nil
}
