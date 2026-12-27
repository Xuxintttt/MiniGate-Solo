#!/bin/bash
# Bind the service to this panel build. Verify the enrolled user at runtime.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
umask 077
[[ $# -eq 1 && "$(id -u)" -ge 501 && "$(uname -m)" == arm64 ]] || exit 3
base="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$1"
test ! -e ./PanelActions && test ! -e ./local.minigate.panel-actions.plist || exit 4
/usr/bin/codesign --verify --deep --strict -R='identifier "local.minigate.solo.panel"' "MiniGate Solo.app"
cdhash="$(/usr/bin/codesign -dvvv 'MiniGate Solo.app' 2>&1 | awk -F= '/^CDHash=/{print $2}')"
[[ "$cdhash" =~ ^[a-f0-9]{40}$ ]] || exit 5
/usr/bin/clang -target arm64-apple-macos14.0 -Wall -Werror -O2 -fobjc-arc -framework Security -framework Foundation "-DAPPROVED_CDHASH=\"$cdhash\"" "$base/mac/PanelActions.m" -o PanelActions
/usr/bin/codesign --force --sign - --options runtime --identifier local.minigate.panel-actions PanelActions
/usr/bin/codesign --verify --strict PanelActions
./PanelActions --test-map
cp "$base/mac/local.minigate.panel-actions.plist" .
/usr/bin/plutil -lint local.minigate.panel-actions.plist
shasum -a 256 Panel.zip panel.py PanelActions local.minigate.panel-actions.plist > ACTIONS.sha256
echo "面板签名已绑定到命令服务，运行时核对安装账户。"
