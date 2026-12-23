#!/usr/bin/env bash
# macOS: read-only verification of owner, Home, packages and lock task.
# Supply --serial TABLET when more than one device is connected.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd -P)"
# shellcheck source=tools/macos-desktop.sh
source "$ROOT/tools/macos-desktop.sh"
kiosk_mac_cli verify "$@"
