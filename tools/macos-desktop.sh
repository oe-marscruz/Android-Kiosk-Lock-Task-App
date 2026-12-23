#!/usr/bin/env bash
# Shared helpers for the macOS desktop GUI and ADB command-line wrappers.
# Source this file; do not execute it.

kiosk_mac_root() {
    cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P
}

kiosk_mac_require_darwin() {
    if [ "$(uname -s)" != Darwin ]; then
        echo 'ERROR: This script is the macOS desktop entry point. On Windows use the matching .bat file.' >&2
        return 1
    fi
}

kiosk_mac_python() {
    local root="$1"
    if [ -n "${KIOSK_PYTHON:-}" ]; then
        printf '%s\n' "$KIOSK_PYTHON"
        return 0
    fi
    if [ -x "$root/.venv/bin/python" ]; then
        printf '%s\n' "$root/.venv/bin/python"
        return 0
    fi
    if command -v python3 >/dev/null 2>&1; then
        command -v python3
        return 0
    fi
    echo 'ERROR: Python 3 not found. Set KIOSK_PYTHON to a Python 3 interpreter.' >&2
    return 1
}

kiosk_mac_python_has_tk() {
    "$1" -c 'import tkinter' >/dev/null 2>&1
}

kiosk_mac_python_gui() {
    local root="$1"
    local candidate
    local tried=()
    if [ -n "${KIOSK_PYTHON:-}" ]; then
        tried+=("$KIOSK_PYTHON")
    fi
    if [ -x "$root/.venv/bin/python" ]; then
        tried+=("$root/.venv/bin/python")
    fi
    for candidate in python3 python3.12 python3.13 /usr/bin/python3; do
        if command -v "$candidate" >/dev/null 2>&1; then
            tried+=("$(command -v "$candidate")")
        elif [ -x "$candidate" ]; then
            tried+=("$candidate")
        fi
    done
    for candidate in "${tried[@]}"; do
        if [ -x "$candidate" ] || command -v "$candidate" >/dev/null 2>&1; then
            if kiosk_mac_python_has_tk "$candidate"; then
                printf '%s\n' "$candidate"
                return 0
            fi
        fi
    done
    echo 'ERROR: No Python 3 interpreter with Tkinter was found. Install python.org or Homebrew Python with Tk, or set KIOSK_PYTHON.' >&2
    return 1
}

kiosk_mac_adb() {
    local root="$1"
    local candidate
    if [ -n "${KIOSK_ADB:-}" ]; then
        if [ -x "$KIOSK_ADB" ] || [ -f "$KIOSK_ADB" ]; then
            printf '%s\n' "$KIOSK_ADB"
            return 0
        fi
        echo "ERROR: KIOSK_ADB is set but not found: $KIOSK_ADB" >&2
        return 1
    fi
    for candidate in \
        "$root/platform-tools/adb" \
        "$(command -v adb 2>/dev/null || true)" \
        "${KIOSK_ANDROID_SDK:-}/platform-tools/adb" \
        "${ANDROID_HOME:-}/platform-tools/adb" \
        "${ANDROID_SDK_ROOT:-}/platform-tools/adb" \
        "$HOME/Library/Android/sdk/platform-tools/adb"
    do
        if [ -n "$candidate" ] && [ -f "$candidate" ]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    echo 'ERROR: ADB not found. Run bash setup-tools-mac.sh --adb-only, or set KIOSK_ADB.' >&2
    return 1
}

kiosk_mac_cli() {
    local action="$1"
    shift
    local root python adb
    kiosk_mac_require_darwin || return 1
    root="$(kiosk_mac_root)"
    cd "$root"
    python="$(kiosk_mac_python "$root")" || return 1
    adb="$(kiosk_mac_adb "$root")" || return 1
    exec "$python" "$root/provisioning.py" "$action" --adb "$adb" "$@"
}
