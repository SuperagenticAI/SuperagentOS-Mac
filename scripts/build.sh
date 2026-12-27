#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
mkdir -p .build
binary=.build/saos-mac
xcrun swiftc -target arm64-apple-macos14.0 -module-cache-path "$PWD/.build/cache" \
    -swift-version 5 -warnings-as-errors -parse-as-library Sources/*.swift -o "$binary"
codesign --force --sign - --entitlements scripts/virtualization.plist "$binary"
codesign --verify --strict --verbose=2 "$binary"
codesign -d --xml --entitlements - "$binary" 2>/dev/null | plutil -extract com\\.apple\\.security\\.virtualization raw -o - - | grep -qx true
echo 'Verified ad-hoc signature and virtualization entitlement'
