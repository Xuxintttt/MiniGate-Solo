#!/bin/bash
# Offscreen AppKit test, including the location tab. Output may contain local IPs.
set -euo pipefail
umask 077
base="$(cd "$(dirname "$0")/.." && pwd -P)"
[[ $# == 1 && ! -e "$1" && "$(id -u)" != 0 ]] || exit 2
mkdir -p "$1"
cd "$1"
work="$PWD"
music=("$base/mac/Pulse.swift" "$base/mac/StringMeter.swift" "$base/mac/MusicMeter.swift" "$base/mac/PlayerAudio.swift" "$base/mac/MusicControl.swift" "$base/mac/RouteConcert.swift" "$base/mac/Prince.swift")
cp "$base/mac/App.swift" "$work/main.swift"
clang -Wall -Werror -O2 -target arm64-apple-macosx14.0 -c "$base/mac/DirectoryGate.c" -o "$work/gate.o"
swiftc -D PANEL_TESTS -target arm64-apple-macosx14.0 -import-objc-header "$base/mac/DirectoryGate.h" "$work/gate.o" "$work/main.swift" \
    "$base/mac/SafetyReview.swift" "$base/mac/LocationPrivacy.swift" "$base/mac/PlayerApps.swift" "$base/mac/PlayerTicket.swift" \
    "$base/mac/NetworkSetup.swift" "$base/mac/AccessRules.swift" "$base/mac/FileControl.swift" "$base/mac/PanelLink.swift" "$base/mac/Theme.swift" "$base/mac/Mist.swift" "$base/mac/Scene.swift" "$base/mac/NetworkView.swift" \
    "$base/mac/Icon.swift" "$base/mac/Nebula.swift" "$base/mac/Dawn.swift" "$base/mac/PrinceInk.swift" "$base/mac/PrincePlayer.swift" "${music[@]}" \
    "$base/tests/location_privacy.swift" "$base/tests/panel_ui.swift" -o "$work/ui"
./ui --capture --verify-lock-row
./ui --capture --verify-safety
./ui --capture
