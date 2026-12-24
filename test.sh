#!/bin/bash
# Runs the checks in DevTools.swift from a temporary build. Other options: ./test.sh --hardwaretest
set -euo pipefail
cd "$(dirname "$0")"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
swiftc -swift-version 5 -target "$(uname -m)-apple-macosx14.0" -D DEVTOOLS Sources/*.swift -o "$T/TrackDeck"
"$T/TrackDeck" "${@:---selftest}"
