#!/bin/bash
# Builds LightWrite.app with swiftc only (no Xcode project) into ~/dev/scratch, never into iCloud or the repo.
# Install: scripts/install-app.sh.
#
#   SIGN_IDENTITY  codesign identity. If unset: the first line of ~/.config/lightwrite/sign-identity, else
#                  ad hoc ("-") with a warning.
#                  A stable identity is what keeps the Input Monitoring, Automation and Camera grants across
#                  rebuilds; an ad-hoc build loses them every time.
#   BUILD_DIR      output folder (default ~/dev/scratch/lightwrite-build).
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
out="${BUILD_DIR:-$HOME/dev/scratch/lightwrite-build}"
app="$out/LightWrite.app"
identity="${SIGN_IDENTITY:-}"
local_identity="$HOME/.config/lightwrite/sign-identity"
if [ -z "$identity" ] && [ -f "$local_identity" ]; then
    identity="$(head -n 1 "$local_identity")"
fi
if [ -z "$identity" ]; then
    identity="-"
    echo "warning: no signing identity set, signing ad hoc: permission grants will not survive rebuilds" >&2
fi

[ -e "$app" ] && trash "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"

swiftc -O -target arm64-apple-macos14.0 -parse-as-library -o "$app/Contents/MacOS/LightWrite" \
    "$root"/App/*.swift "$root"/Sources/LightWriteCore/*.swift
cp "$root/App/Info.plist" "$app/Contents/Info.plist"
cp "$root/App/AppIcon.icns" "$app/Contents/Resources/AppIcon.icns"

# Files copied from iCloud carry extended attributes that codesign refuses. Nothing may write into the bundle
# after signing: that breaks the seal, and with it the permission grants.
xattr -cr "$app"
codesign --force --timestamp=none --sign "$identity" "$app"
codesign --verify --deep --strict "$app"
echo "built $app (signed: $identity)"
