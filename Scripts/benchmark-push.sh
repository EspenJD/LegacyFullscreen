#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/Verification
xcrun swiftc -swift-version 6 -O -whole-module-optimization -parse-as-library \
    Verification/PushBenchmark.swift Sources/LegacyFullscreenKit/{DockPush,PushRecognizer}.swift \
    -o .build/Verification/PushBenchmark
.build/Verification/PushBenchmark
