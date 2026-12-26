#!/bin/bash
# This test uses the real display and switches Spaces. It never posts input events.
set -euo pipefail
cd "$(dirname "$0")/.."
app="${1:-$PWD/.build/Build/Products/Release/LegacyFullscreen.app}"
probe="$app/Contents/Helpers/FullscreenProbe.app/Contents/MacOS/FullscreenProbe"
if [[ ! -x "$probe" ]]; then
    echo "Build LegacyFullscreen with Scripts/build.sh first." >&2
    exit 1
fi
if pgrep -x FullscreenProbe >/dev/null; then
    echo "Close LegacyFullscreen Preview before the display test." >&2
    exit 1
fi

check() {
    if ! grep -Eq "$1" <<<"$report"; then
        printf 'Missing result for %s\n' "$1" >&2
        exit 1
    fi
}

cycle() {
    printf '\nTesting %s\n' "$*"
    report=$(env -i HOME="$HOME" USER="$USER" LOGNAME="$USER" PATH=/usr/bin:/bin:/usr/sbin:/sbin \
        "$probe" --cycle --brief "$@")
    printf '%s\n' "$report"
    if grep -q '^NO_NOTCHED_DISPLAY' <<<"$report"; then
        echo "The hardware test requires a built-in, unmirrored notched display." >&2
        exit 2
    fi
    check '^READY .*fs=false '
    check '^SETTLED .*fs=true '
    check '^EXIT .*fs=false .*inset=0\.0 .*restored=true$'
}

cycle --plain
check '^SETTLED .*mode=plain edge=false .*stock=true '
baseline=$(sed -n 's/^SETTLED .*\(frame=.* content=.*\) mode=.*/\1/p' <<<"$report")
[[ -n "$baseline" ]] || { echo 'Missing stock geometry.' >&2; exit 1; }
cycle --standalone
check '^SETTLED .*mode=extended edge=true '
cycle --standalone --protect
check '^SETTLED .*mode=protected edge=true .*protected=true '
cycle --standalone --no-animation
check '^DIRECT_ENTER '
check '^DIRECT_EXIT '
check '^SETTLED .*mode=extended edge=true '
cycle --standalone --exclude --policy-cycle
check '^ENTER .*fs=true .*mode=system edge=false .*stock=true '
check '^POLICY_PROTECT .*mode=protected edge=true .*protected=true '
check '^REPLACED_CONTENT .*mode=protected edge=true .*protected=true '
check '^POLICY_EXCLUDE .*fs=true .*mode=system edge=false .*stock=true '
for stage in ENTER POLICY_EXCLUDE; do
    if ! grep "^$stage " <<<"$report" | grep -Fq "$baseline mode=system "; then
        echo "$stage did not match the stock window and content bounds." >&2
        exit 1
    fi
done
check '^SETTLED .*mode=extended edge=true .*protected=false '
echo 'Native display checks passed.'
