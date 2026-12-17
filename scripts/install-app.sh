#!/bin/bash
# Replaces /Applications/LightWrite.app with the build (the old copy goes to the Trash). Does not open it.
set -euo pipefail
src="${BUILD_DIR:-$HOME/dev/scratch/lightwrite-build}/LightWrite.app"
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
pkill -x LightWrite || true
if [ -d /Applications/LightWrite.app ]; then
    "$lsregister" -u /Applications/LightWrite.app 2>/dev/null || true
    trash /Applications/LightWrite.app
fi
ditto "$src" /Applications/LightWrite.app
# Only /Applications may stay registered: a stale copy elsewhere can make System Settings file a grant under it.
"$lsregister" -u "$src" 2>/dev/null || true
"$lsregister" -f /Applications/LightWrite.app 2>/dev/null || true
codesign --verify --deep --strict /Applications/LightWrite.app
echo "installed /Applications/LightWrite.app"
