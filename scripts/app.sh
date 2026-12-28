#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
mode=${1:-debug}
[[ $mode == debug || $mode == release ]] || exit 2
mkdir -p dist
swift build --disable-automatic-resolution -c "$mode" --product SuperagentOS
swift build --disable-automatic-resolution -c "$mode" --product saos-mac
folder=dist
if [[ $mode == release ]]; then folder=dist/release; fi
app="$folder/SuperagentOS.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" .build/SuperagentOS.iconset
xcrun swift -module-cache-path "$PWD/.build/cache" scripts/icon.swift
iconutil --convert icns .build/SuperagentOS.iconset -o "$app/Contents/Resources/SuperagentOS.icns"
cp Assets/Info.plist "$app/Contents/"
cp Assets/SuperagentOS.svg Assets/SwiftTerm-LICENSE.txt LICENSE "$app/Contents/Resources/"
cp Guest/control_guest.py "$app/Contents/Resources/"
install -m 755 ".build/$mode/saos-mac" "$app/Contents/MacOS/saos-mac"
codesign --force --sign - "$app/Contents/MacOS/saos-mac"
cp ".build/$mode/SuperagentOS" "$app/Contents/MacOS/.SuperagentOS.new"
mv -f "$app/Contents/MacOS/.SuperagentOS.new" "$app/Contents/MacOS/SuperagentOS"
codesign --force --sign - --entitlements scripts/virtualization.plist "$app"
codesign --verify --strict --verbose=2 "$app"
codesign -d --xml --entitlements - "$app" 2>/dev/null | plutil -extract com\\.apple\\.security\\.virtualization raw -o - - | grep -qx true
printf 'Built and verified %s\n' "$app"
