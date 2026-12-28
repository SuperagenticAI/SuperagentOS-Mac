#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
# Package an existing scripts/app.sh release build. No submission or publication.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 022
app=dist/release/SuperagentOS.app
bin="$app/Contents/MacOS/SuperagentOS"
cli="$app/Contents/MacOS/saos-mac"
version=$(plutil -extract CFBundleShortVersionString raw -o - "$app/Contents/Info.plist")
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
for executable in "$bin" "$cli"; do
    [[ -x "$executable" && $(lipo -archs "$executable") == arm64 ]] || {
        echo "Missing or invalid arm64 executable: $executable" >&2
        exit 1
    }
done
cmp Assets/Info.plist "$app/Contents/Info.plist"
cmp Guest/control_guest.py "$app/Contents/Resources/control_guest.py"
dmg="SuperagentOS-$version-arm64.dmg"
stage=$(mktemp -d "$PWD/.build/package.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
codesign --verify --deep --strict "$app"
if LC_ALL=C grep -aEq -- '--control-test|SAOS_TEST_HOME|--self-test|--apple-image|--test-stall|--official|Local v0\.6\.0 preview|patchConsole' "$bin"; then
    echo 'Refusing to distribute a debug or legacy build' >&2
    exit 1
fi
identity=${DEVELOPER_ID_APPLICATION:--}
stamp=(--timestamp=none)
if [[ $identity != - ]]; then
    stamp=(--timestamp)
fi
# Local builds use a private umask. Installed bundles must also work for other Mac users.
chmod -R u+rwX,go+rX,go-w "$app"
codesign --force --sign "$identity" "${stamp[@]}" --options runtime "$cli"
codesign --force --sign "$identity" "${stamp[@]}" --options runtime \
    --entitlements scripts/virtualization.plist "$app"
codesign --verify --deep --strict --verbose=2 "$app"
codesign -d --xml --entitlements - "$app" 2>/dev/null | \
    plutil -extract com\\.apple\\.security\\.virtualization raw -o - - | grep -qx true
for target in "$cli" "$app"; do
    details=$(codesign -dv --verbose=4 "$target" 2>&1)
    grep -E 'flags=.*runtime' <<< "$details"
    if [[ $identity != - ]]; then
        grep -q '^Authority=Developer ID Application:' <<< "$details"
    fi
done
mkdir "$stage/volume"
ditto --noextattr --noqtn "$app" "$stage/volume/SuperagentOS.app"
ln -s /Applications "$stage/volume/Applications"
hdiutil create -quiet -srcfolder "$stage/volume" -volname SuperagentOS -fs HFS+ \
    -format UDZO "$stage/$dmg"
codesign --sign "$identity" "${stamp[@]}" "$stage/$dmg"
codesign --verify --strict --verbose=2 "$stage/$dmg"
hdiutil verify -quiet "$stage/$dmg"
mv "$stage/$dmg" "dist/release/$dmg"
cd dist/release
# Stapling changes the DMG. Generate a new checksum after stapling, before distribution.
shasum -a 256 "$dmg" > "$dmg.sha256"
shasum -a 256 -c "$dmg.sha256"
