#!/bin/bash
# Builds build/tellyou.app. Run ./build.sh, then: open build/tellyou.app
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release

app=build/tellyou.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp .build/release/tellyou "$app/Contents/MacOS/tellyou"
cp Info.plist "$app/Contents/Info.plist"
mkdir -p "$app/Contents/Resources"
cp assets/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
cp -R Languages "$app/Contents/Resources/Languages"
cp assets/tray.svg "$app/Contents/Resources/tray.svg"

# Ad-hoc signature with a fixed designated requirement. By default macOS ties granted
# permissions to the exact binary hash, so every rebuild would lose them; tying them
# to the bundle identifier keeps them across rebuilds.
codesign --force --sign - -r='designated => identifier "local.tellyou"' "$app"
echo "Built $app"
