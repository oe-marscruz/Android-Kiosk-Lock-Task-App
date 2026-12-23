#!/usr/bin/env bash
# macOS: launch the desktop Kiosk Manager GUI from source.
# Use --check to verify Python, Tkinter and ADB without opening the GUI or contacting a tablet.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd -P)"
# shellcheck source=tools/macos-desktop.sh
source "$ROOT/tools/macos-desktop.sh"

usage() {
    cat <<'EOF'
Usage: bash launch-kiosk-manager.sh [--check] [--help]

Launch the CU Denver Equity Kiosk Manager on macOS.

  --check   Verify Python, Tkinter, ADB and GUI imports. Does not open the GUI
            or change a tablet. Runs adb version only.
  --help    Show this help.

Set KIOSK_PYTHON to choose the interpreter and KIOSK_ADB to choose adb.
Set KIOSK_RELEASE_APK to a reviewed APK before Setup Kiosk from source.
EOF
}

kiosk_mac_require_darwin
cd "$ROOT"

MODE=launch
case "${1:-}" in
    --help|-h)
        usage
        exit 0
        ;;
    --check)
        MODE=check
        shift
        ;;
    "")
        ;;
    *)
        echo "ERROR: Unknown argument: $1" >&2
        usage >&2
        exit 1
        ;;
esac

PYTHON="$(kiosk_mac_python_gui "$ROOT")"
ADB="$(kiosk_mac_adb "$ROOT")"
export KIOSK_ADB="$ADB"

if [ "$MODE" = check ]; then
    "$PYTHON" "$ROOT/kiosk-manager.py" --check
    echo "GUI check passed with $PYTHON and $ADB"
    exit 0
fi

if [ -z "${KIOSK_RELEASE_APK:-}" ]; then
    echo 'WARNING: KIOSK_RELEASE_APK is not set. The GUI can open, but Setup Kiosk needs a reviewed APK.' >&2
fi

exec "$PYTHON" "$ROOT/kiosk-manager.py" "$@"
