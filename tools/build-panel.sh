#!/bin/bash
# /bin/bash tools/build-panel.sh <new staging directory> [--test]
# Offline, UI only. The standalone update consists of Panel.zip, panel.py,
# update-panel.command and SHA256SUMS. Keep the .app and iconset for preview.
set -euo pipefail
umask 077
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
base="$(cd "$(dirname "$0")/.." && pwd -P)"
if [[ $# -lt 1 || $# -gt 2 || -z "$1" || ( $# -eq 2 && "$2" != --test ) ]]; then
    echo '用法  /bin/bash tools/build-panel.sh 新输出目录 [--test]' >&2
    exit 2
fi
[[ "$(id -u)" != 0 && "$(uname -m)" == arm64 && "$(uname -s)" == Darwin ]] || {
    echo '请在 Apple 芯片 Mac 上用普通用户编译。' >&2
    exit 1
}
mkdir -p -- "$1"
cd -- "$1"
app='MiniGate Solo.app'
for output in "$app" Badge.iconset Panel.zip update-panel.command panel.py SHA256SUMS; do
    if [[ -e "$output" || -L "$output" ]]; then
        echo "输出已存在，请选新目录。$output" >&2
        exit 1
    fi
done
work="$(mktemp -d "$PWD/.panel-build.XXXXXXXX")"
trap 'rm -f "$work/gate.o" "$work/main.swift" "$work/network-test" "$work/mist-test" "$work/music-test" "$work/print-icon" "$work/prince-test"; rmdir "$work"' EXIT
music=("$base/mac/Pulse.swift" "$base/mac/StringMeter.swift" "$base/mac/MusicMeter.swift" "$base/mac/PlayerAudio.swift" "$base/mac/MusicControl.swift" "$base/mac/RouteConcert.swift" "$base/mac/Prince.swift")
if [[ "${2:-}" == --test ]]; then
    swiftc -parse-as-library -target arm64-apple-macosx14.0 \
        "$base/mac/Theme.swift" "$base/mac/NetworkView.swift" "${music[@]}" \
        "$base/tests/network_view.swift" -o "$work/network-test"
    "$work/network-test"
    swiftc -parse-as-library -O -target arm64-apple-macosx14.0 \
        "$base/mac/Pulse.swift" "$base/mac/StringMeter.swift" "$base/mac/MusicMeter.swift" "$base/mac/PlayerAudio.swift" "$base/tests/music_meter.swift" -o "$work/music-test"
    "$work/music-test"
    /bin/bash "$base/tests/test-player-apps.sh"
    swiftc -parse-as-library -O -target arm64-apple-macosx14.0 \
        "$base/mac/Mist.swift" "$base/tests/mist_field.swift" -o "$work/mist-test"
    "$work/mist-test"
    swiftc -parse-as-library -O -target arm64-apple-macosx14.0 \
        "$base/mac/Theme.swift" "$base/mac/Prince.swift" "$base/mac/PrinceInk.swift" \
        "$base/tests/prince_motion.swift" -o "$work/prince-test"
    "$work/prince-test"
fi

mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$base/mac/Info.plist" "$app/Contents/Info.plist"
cp "$base/mac/App.swift" "$work/main.swift"
clang -Wall -Werror -O2 -target arm64-apple-macosx14.0 -c "$base/mac/DirectoryGate.c" -o "$work/gate.o"
swiftc -O -target arm64-apple-macosx14.0 -import-objc-header "$base/mac/DirectoryGate.h" "$work/gate.o" "$work/main.swift" \
    "$base/mac/SafetyReview.swift" "$base/mac/LocationPrivacy.swift" "$base/mac/PlayerApps.swift" "$base/mac/PlayerTicket.swift" \
    "$base/mac/NetworkSetup.swift" "$base/mac/AccessRules.swift" "$base/mac/FileControl.swift" "$base/mac/PanelLink.swift" "$base/mac/Theme.swift" "$base/mac/Mist.swift" "$base/mac/Scene.swift" "$base/mac/NetworkView.swift" \
    "$base/mac/Icon.swift" "$base/mac/Nebula.swift" "$base/mac/Dawn.swift" "$base/mac/PrinceInk.swift" "$base/mac/PrincePlayer.swift" "${music[@]}" \
    -o "$app/Contents/MacOS/MiniGate Solo"
swiftc -O -parse-as-library -D BUILD_ICON -target arm64-apple-macosx14.0 \
    "$base/mac/Icon.swift" -o "$work/print-icon"
"$work/print-icon"
original="/Applications/MiniGate Solo.app/Contents/Resources/AppIcon.icns"
if [[ -f "$original" && ! -L "$original" ]]; then
    cp "$original" "$app/Contents/Resources/AppIcon.icns"
    cmp "$original" "$app/Contents/Resources/AppIcon.icns"
else
    iconutil -c icns Badge.iconset -o "$app/Contents/Resources/AppIcon.icns"
fi
codesign --force --sign - --options runtime "$app"
codesign --verify --deep --strict "$app"
ditto -c -k --keepParent --noextattr --noqtn "$app" Panel.zip
cp "$base/tools/panel.py" "$base/tools/update-panel.command" .
chmod 755 update-panel.command
shasum -a 256 Panel.zip panel.py update-panel.command > SHA256SUMS
/bin/zsh ./update-panel.command --check
echo "面板构建完成，未安装。输出目录 $PWD"
