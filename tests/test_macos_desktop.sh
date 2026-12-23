#!/usr/bin/env bash
# Host checks for the macOS desktop GUI/ADB wrappers. No tablet is required.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$ROOT"

fail() { echo "FAIL: $*" >&2; exit 1; }

[ "$(uname -s)" = Darwin ] || { echo 'SKIP: macOS desktop wrappers are checked on a Mac.'; exit 0; }

for script in \
    setup-tools-mac.sh \
    launch-kiosk-manager.sh \
    setup-kiosk.sh \
    exit-kiosk.sh \
    verify-kiosk.sh \
    devices-kiosk.sh \
    tools/macos-desktop.sh
do
    bash -n "$script" || fail "syntax error in $script"
done
echo 'PASS: Mac desktop scripts parse'

bash setup-tools-mac.sh --help | grep -q -- '--adb-only' || fail 'setup-tools-mac.sh --help missing --adb-only'
bash launch-kiosk-manager.sh --help | grep -q -- '--check' || fail 'launch-kiosk-manager.sh --help missing --check'
python3 kiosk-manager.py --help | grep -q -- '--check' || fail 'kiosk-manager.py --help missing --check'
echo 'PASS: Mac help text is available without a tablet'

MISSING="$ROOT/tmp/missing-adb-for-mac-desktop"
mkdir -p "$ROOT/tmp"
for wrapper in setup-kiosk.sh exit-kiosk.sh verify-kiosk.sh devices-kiosk.sh; do
    if KIOSK_ADB="$MISSING" bash "$wrapper" --serial TABLET-1 >"$ROOT/tmp/$wrapper.out" 2>"$ROOT/tmp/$wrapper.err"; then
        fail "$wrapper succeeded with a missing ADB path"
    fi
    grep -qi 'completed' "$ROOT/tmp/$wrapper.out" && fail "$wrapper claimed completion with missing ADB"
    grep -Eqi 'ADB|KIOSK_ADB|not found' "$ROOT/tmp/$wrapper.err" || fail "$wrapper did not report missing ADB"
done
echo 'PASS: Mac CLI wrappers fail closed when ADB is missing'

if KIOSK_ADB="$MISSING" bash launch-kiosk-manager.sh --check >"$ROOT/tmp/launch-check.out" 2>"$ROOT/tmp/launch-check.err"; then
    fail 'launch-kiosk-manager.sh --check succeeded with missing ADB'
fi
echo 'PASS: GUI --check fails closed when ADB is missing'

python3 -c 'import bundle_resources, provisioning, package_policy; print(bundle_resources.find_adb())'
echo 'PASS: desktop Python modules import'
