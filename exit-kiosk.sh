#!/usr/bin/env bash
# macOS: exit kiosk mode on a connected Lenovo tablet. Device-owner policy remains.
# Supply --serial TABLET to target a specific device.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd -P)"
# shellcheck source=tools/macos-desktop.sh
source "$ROOT/tools/macos-desktop.sh"
kiosk_mac_cli exit "$@"
