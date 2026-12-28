#!/bin/bash
# Local offline Apple Silicon build. Does not install or change any network.
set -euo pipefail
umask 077
base="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$base"
[[ "$(id -u)" != 0 && "$(uname -m)" == arm64 ]] || { echo '请在 Apple 芯片 Mac 上用普通用户编译。'; exit 1; }
if [[ -x "$base/../Toolchain/go/bin/go" ]]; then
  export GOROOT="$base/../Toolchain/go"
  export PATH="$GOROOT/bin:/usr/bin:/bin:/usr/sbin:/sbin"
fi
export GOTOOLCHAIN=local GOPROXY=off GOWORK=off GOENV=off
[[ -f gateway/vendor/modules.txt ]] || { echo '离线源码需包含 gateway/vendor。'; exit 1; }
command -v go >/dev/null || { echo '需要 Go 1.27。'; exit 1; }
go version
mkdir -p Build
stage="$(mktemp -d "$base/Build/Mac.XXXXXXXX")"
mkdir "$stage/Runtime"
run="$stage/Runtime"
export GOCACHE="$base/Build/GoCache"
export GOPATH="$base/Build/LocalGo"
clang -Wall -Werror -O2 -target arm64-apple-macos14.0 -framework Foundation -fobjc-arc tests/location_guard.m -o "$stage/guard-fixtures"
"$stage/guard-fixtures"
python3 -I tests/test_mac_policy.py
python3 -I tests/test_wifi_transition.py
python3 -I tests/test_auto_lease.py
python3 -I tests/test_lease_recovery.py
python3 -I tests/test_cleanup.py
python3 -I tests/test_resilience.py
python3 -I tests/test_security_log.py
python3 -I tests/test_link_quality.py
python3 -I tests/test_watchdog.py
python3 -I tests/test_network_setup.py
python3 -I tests/test_distribution.py
python3 -I tests/test_server_flow.py
clang -O2 -Wall -Wextra -Werror -target arm64-apple-macos14.0 mac/Inventory.c -o "$run/Inventory"
clang -O2 -Wall -Wno-deprecated-declarations -target arm64-apple-macos14.0 -framework CoreFoundation -framework Security mac/KeyBox.c -o "$stage/KeyBox.dev"
clang -O2 -Wall -Werror -Wno-deprecated-declarations -target arm64-apple-macos14.0 -framework CoreFoundation -framework Security mac/NodeBox.c -o "$run/NodeBox"
clang -O2 -Wall -target arm64-apple-macos14.0 -framework SystemConfiguration -framework CoreFoundation mac/location.c -o "$run/location"
swiftc -O -target arm64-apple-macosx14.0 mac/Probe.swift -o "$run/WebProbe"
swiftc -O -target arm64-apple-macosx14.0 mac/Identity.swift -o "$run/Identity"
sign() {
    codesign --force --sign - --identifier "local.minigate.solo.$2" "$1"
    codesign --verify --strict "$1"
}
sign "$run/location" location
sign "$run/WebProbe" probe
sign "$run/Inventory" inventory
sign "$run/Identity" identity
sign "$stage/KeyBox.dev" keybox
sign "$run/NodeBox" nodebox
# Fresh installation only. A paired machine must retain its existing keychain binaries.
cp "$stage/KeyBox.dev" "$run/KeyBox"
python3 -I tools/pins.py "$run"
(
    cd gateway
    gofmt -w integrity.go
    export GOFLAGS="-mod=vendor -buildvcs=false"
    export CGO_ENABLED=0
    go test -count=1 ./...
    go vet ./...
    go build -trimpath -ldflags '-s -w' -o "$run/Relay" .
    if [[ "$*" == "--race" ]];then CGO_ENABLED=1 go test -race -count=1 ./...; fi
)
codesign --verify --strict "$run/Relay"
python3 -I - "$run" <<'PY'
from pathlib import Path
import json,sys,hashlib
p=Path(sys.argv[1])
m=json.loads((p/'pins.json').read_text())
m['Relay']=hashlib.sha256((p/'Relay').read_bytes()).hexdigest()
(p/'manifest.json').write_bytes(json.dumps(m,sort_keys=True).encode())
PY
/bin/bash tools/build-panel.sh "$stage" --test
/bin/bash tools/build-actions.sh "$stage"
cp tools/install.py mac/Disconnect.command "$stage/"
echo "离线构建完成，未安装、不切换网络。输出目录 $stage"
