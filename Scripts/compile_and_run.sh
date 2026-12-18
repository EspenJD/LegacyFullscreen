#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
./Scripts/build.sh Debug
app="$PWD/.build/Build/Products/Debug/LegacyFullscreen.app"
if pgrep -x LegacyFullscreen >/dev/null; then
    echo "Quit the running LegacyFullscreen controller before opening this build." >&2
    exit 1
fi
env -i HOME="$HOME" USER="$USER" LOGNAME="$USER" SHELL=/bin/zsh PATH=/usr/bin:/bin:/usr/sbin:/sbin \
    /bin/zsh -lc 'open "$1" --args --settings' LegacyFullscreen "$app"
