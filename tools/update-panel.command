#!/bin/zsh
# Keep this script beside Panel.zip, panel.py and UTF-8 SHA256SUMS.
# Required lines in SHA256SUMS (as produced by shasum -a 256):
# <64 hexadecimal digits>  Panel.zip
# <64 hexadecimal digits>  panel.py
# Use --check for an unprivileged, offline validation in a temporary folder.
set -eu
umask 077
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
cd "$(dirname "$0")"
if [[ $# -gt 1 || ( $# -eq 1 && "$1" != --check ) ]]; then
    echo '用法  双击更新面板，或在终端附加 --check 仅做检查。' >&2
    exit 2
fi

# Pin the existing, reviewed installer independently of the archive manifest.
installer=589d9c3eb024f55c90b82d1d0bf25daf4da89e5ae20cc1063f0c65a8dac97f32
panel="$(/usr/bin/python3 -I - "$installer" "$(basename "$0")" <<'PY'
from pathlib import Path
import hashlib, io, plistlib, re, subprocess, sys, tempfile, zipfile

def require(ok, message):
    if not ok:
        raise SystemExit(message)

def read(name):
    p = Path(name)
    require(p.is_file() and not p.is_symlink(), "缺少文件或路径无效 · " + name)
    return p.read_bytes()

pins = {}
for line in read("SHA256SUMS").decode("utf-8-sig").splitlines():
    match = re.fullmatch(r"([A-Fa-f0-9]{64}) [ *](.+)", line)
    if match and match[2] in {"panel.py", "Panel.zip", sys.argv[2]}:
        name = match[2]
        require(name not in pins, "校验清单中存在重复项 · " + name)
        pins[name] = match[1].lower()
require(pins.get("panel.py") == sys.argv[1] and "Panel.zip" in pins, "面板更新清单不匹配")
for name, pin in pins.items():
    data = read(name)
    require(hashlib.sha256(data).hexdigest() == pin, "校验失败 · " + name)
    if name == "Panel.zip":
        raw = data

app = "MiniGate Solo.app"
expected = {app + "/Contents/" + x for x in (
    "Info.plist", "Resources/AppIcon.icns", "MacOS/MiniGate Solo", "_CodeSignature/CodeResources")}
with tempfile.TemporaryDirectory() as tmp, zipfile.ZipFile(io.BytesIO(raw)) as archive:
    files = [e for e in archive.infolist() if not e.is_dir()]
    require(len(files) == len(expected) and {e.filename for e in files} == expected, "面板文件不完整")
    for entry in files:
        require(0 < entry.file_size < 8000000, "组件尺寸不符合安装要求")
        out = Path(tmp) / entry.filename
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_bytes(archive.read(entry))
        out.chmod(0o755 if "/MacOS/" in entry.filename else 0o644)
    bundle = Path(tmp) / app
    info = plistlib.loads((bundle / "Contents/Info.plist").read_bytes())
    require(info.get("CFBundleIdentifier") == "local.minigate.solo.panel", "面板标识不匹配")
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", bundle], check=True)
    print("MiniGate Solo 面板 " + info["CFBundleShortVersionString"] + " 校验通过。", file=sys.stderr)
print(pins["Panel.zip"])
PY
)"
if [[ "${1:-}" == --check ]]; then
    echo '检查完成，未安装。'
    exit 0
fi

echo '仅更新「应用程序」中的 MiniGate Solo 面板和图标。不会重启应用、切换网络或改动网关。'
echo '已打开的面板会继续显示旧版。下次正常启动时生效。连接中按 ⌘Q 会请求恢复直连，请勿为更新而退出。'
printf '确认更新请输入 YES 并回车，其他输入取消。安装时需要本机管理员授权 > '
read -r answer
[[ "$answer" == YES ]] || exit 0

# Recheck both bytestrings after authorization. panel.py verifies Panel.zip
# in memory before staging the signed bundle and rolling back on failure.
/usr/bin/sudo /usr/bin/python3 -I -c '
import hashlib, sys
from pathlib import Path
base, pin, archive = Path(sys.argv[1]), sys.argv[2], sys.argv[3]
tool = base / "panel.py"
raw = tool.read_bytes()
if hashlib.sha256(raw).hexdigest() != pin:
    raise SystemExit("安装器已变化，未安装。")
sys.argv = [str(tool), str(base / "Panel.zip"), archive]
exec(compile(raw, str(tool), "exec"), {"__name__": "__main__", "__file__": str(tool)})
' "$PWD" "$installer" "$panel"
echo '面板更新完成。原有网络模式保持不变。'
