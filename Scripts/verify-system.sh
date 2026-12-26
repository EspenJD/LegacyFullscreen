#!/bin/bash
# Run an independent AppKit process. No kit, plug-in, simulated input or display capture.
set -euo pipefail
cd "$(dirname "$0")/.."
if (( $# > 1 )) || [[ $# == 1 && "$1" != --controls ]]; then
    echo "Usage: Scripts/verify-system.sh [--controls]" >&2
    exit 2
fi
if ! pgrep -x LegacyFullscreen >/dev/null; then
    echo "Start LegacyFullscreen and enable Behind camera for all apps first." >&2
    exit 1
fi
if pgrep -x StockWindowCheck >/dev/null || pgrep -x FullscreenProbe >/dev/null; then
    echo "Close the test window before running another display check." >&2
    exit 1
fi
output="$PWD/.build/Verification"
fixture="$output/StockWindowCheck.app"
mkdir -p "$fixture/Contents/MacOS"
# Keep the independent fixture out of Preview's app-specific layout preferences.
cat > "$fixture/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.EspenJD.LegacyFullscreen.StockWindowCheck</string>
    <key>CFBundleExecutable</key><string>StockWindowCheck</string>
    <key>CFBundleName</key><string>Stock Window Check</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
xcrun swiftc -swift-version 6 -parse-as-library -O Verification/StockWindow.swift \
    -o "$fixture/Contents/MacOS/StockWindowCheck"
codesign --force --timestamp=none --sign - "$fixture"
codesign --verify --strict "$fixture"
echo "Keep the pointer below the menu bar while the test switches Spaces."
if [[ "${1:-}" == --controls ]]; then
    echo "When the window asks, press the menu shortcut once. Leave the pointer still."
fi
report="$output/stock-window.log"
: > "$report"
env -i HOME="$HOME" USER="$USER" LOGNAME="$USER" SHELL=/bin/zsh PATH=/usr/bin:/bin:/usr/sbin:/sbin \
    /bin/zsh -lc 'exec /usr/bin/open -n -W --stdout "$1" --stderr "$1" "$2" --args "${@:3}"' check "$report" "$fixture" "$@"
cat "$report"
if [[ "${1:-}" == --controls ]]; then
    grep -q '^CONTROLS shown=true hidden=true frameStable=true pointerStable=true$' "$report"
fi
grep -q '^PASS ' "$report"
