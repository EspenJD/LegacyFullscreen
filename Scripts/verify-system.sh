#!/bin/bash
# Run an unbundled AppKit process. No kit, plug-in, simulated input or display capture.
set -euo pipefail
cd "$(dirname "$0")/.."
if ! pgrep -x LegacyFullscreen >/dev/null; then
    echo "Start LegacyFullscreen and enable Behind camera for all apps first." >&2
    exit 1
fi
if pgrep -x StockWindowCheck >/dev/null; then
    echo "A display check is already running." >&2
    exit 1
fi
mkdir -p .build/Verification
fixture="$PWD/.build/Verification/StockWindowCheck"
xcrun swiftc -swift-version 6 -parse-as-library -O Verification/StockWindow.swift -o "$fixture"
echo "Keep the pointer below the menu bar while the test switches Spaces."
report=$(env -i HOME="$HOME" USER="$USER" LOGNAME="$USER" PATH=/usr/bin:/bin:/usr/sbin:/sbin "$fixture")
printf '%s\n' "$report"
grep -q '^PASS ' <<<"$report"
