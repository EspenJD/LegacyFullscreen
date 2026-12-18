#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
configuration="${1:-Release}"
case "$configuration" in
    Debug|Release) ;;
    *) echo "Usage: Scripts/build.sh [Debug|Release]" >&2; exit 2 ;;
esac
xcodebuild -quiet -project LegacyFullscreen.xcodeproj -scheme LegacyFullscreen \
    -destination "platform=macOS,arch=$(uname -m)" -configuration "$configuration" \
    -derivedDataPath "$PWD/.build" build
app="$PWD/.build/Build/Products/$configuration/LegacyFullscreen.app"
codesign --verify --strict "$app/Contents/Helpers/FullscreenProbe.app"
codesign --verify --deep --strict "$app"
printf '%s\n' "$app"
