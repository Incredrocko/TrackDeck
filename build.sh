#!/bin/bash
# Builds TrackDeck.app next to this script. Needs only Apple's Command Line Tools.
# DEV=1 ./build.sh includes the test options in DevTools.swift; do not leave that build installed.
set -euo pipefail
cd "$(dirname "$0")"
APP=TrackDeck.app
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
build() { swiftc -O -swift-version 5 -target "$(uname -m)-apple-macosx14.0" "$@" Sources/*.swift; }
build ${DEV:+-D DEVTOOLS} -o "$APP/Contents/MacOS/TrackDeck"
cat > "$APP/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.trackdeck</string>
<key>CFBundleName</key><string>TrackDeck</string>
<key>CFBundleExecutable</key><string>TrackDeck</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.4</string>
<key>CFBundleVersion</key><string>5</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
P
if [ ! -f "$APP/Contents/Resources/AppIcon.icns" ]; then
  T=$(mktemp -d); S="$T/AppIcon.iconset"; mkdir "$S"
  build -D DEVTOOLS -o "$T/dev"
  "$T/dev" --icon "$T/i.png"
  for n in 16 32 128 256 512; do
    sips -z $n $n "$T/i.png" --out "$S/icon_${n}x${n}.png" >/dev/null
    sips -z $((n*2)) $((n*2)) "$T/i.png" --out "$S/icon_${n}x${n}@2x.png" >/dev/null
  done
  iconutil -c icns "$S" -o "$APP/Contents/Resources/AppIcon.icns"
fi
# Signing with the same certificate each time lets macOS keep the Accessibility permission across builds.
ID=$(security find-identity -p codesigning | awk '/"TrackDeck Local Signing"/ { print $2; exit }')
[ -n "$ID" ] || echo "No TrackDeck certificate: Accessibility will have to be allowed again after this build."
# The hardened runtime stops other programs loading code into TrackDeck and using its permission.
codesign --force --options runtime --sign "${ID:--}" "$APP"
echo "Built $PWD/$APP"
