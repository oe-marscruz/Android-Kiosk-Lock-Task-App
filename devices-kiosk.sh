#!/usr/bin/env bash
# macOS: list ADB devices and connection states. Read-only; makes no tablet changes.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd -P)"
# shellcheck source=tools/macos-desktop.sh
source "$ROOT/tools/macos-desktop.sh"
kiosk_mac_cli devices "$@"
