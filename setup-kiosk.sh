#!/usr/bin/env bash
# macOS: provision a connected Lenovo tablet. Delegates to provisioning.py.
# Supply --serial TABLET and --apk "/path/to/reviewed kiosk.apk" for setup.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd -P)"
# shellcheck source=tools/macos-desktop.sh
source "$ROOT/tools/macos-desktop.sh"
kiosk_mac_cli setup "$@"
