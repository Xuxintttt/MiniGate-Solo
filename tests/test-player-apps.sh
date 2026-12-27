#!/bin/bash
# Optional --silent-output also checks Core Audio discovery on a Mac with an output device.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -f "$work/fixture" "$work/test"; rmdir "$work"' EXIT
swiftc -target arm64-apple-macosx14.0 tests/player_fixture.swift -o "$work/fixture"
swiftc -parse-as-library -target arm64-apple-macosx14.0 \
    mac/{Theme,Pulse,StringMeter,MusicMeter,PlayerAudio,PlayerApps,PlayerTicket}.swift \
    tests/player_apps.swift -o "$work/test"
"$work/test" "$work/fixture" "$@"
