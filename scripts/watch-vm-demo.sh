#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$ROOT"

MODE="uitest"
SCENARIO="happy-2-tablets"

while [ "$#" -gt 0 ]; do
    case "$1" in
        --mode) MODE="${2:-uitest}"; shift 2 ;;
        --scenario) SCENARIO="${2:-happy-2-tablets}"; shift 2 ;;
        *) echo "Usage: $0 [--mode uitest|interactive] [--scenario happy-2-tablets|signing-mismatch|foreign-owner|android16-policy]" >&2; exit 1 ;;
    esac
done

chmod +x "$ROOT/scripts/fake-adb.py" "$ROOT/scripts/make-synthetic-apk.py"

if [ ! -d "$ROOT/KioskManagerMacOS.xcodeproj" ]; then
    echo "Generating Xcode project with XcodeGen..."
    xcodegen generate
fi

if [ "$MODE" = "uitest" ]; then
    echo "=== Running watchable macOS XCUITest suite on screen ==="
    xcodebuild test \
        -project "$ROOT/KioskManagerMacOS.xcodeproj" \
        -scheme KioskManager \
        -destination "platform=macOS" \
        -only-testing:KioskManagerUITests
    echo "=== Watchable XCUITest suite PASSED ==="
    exit 0
fi

if [ "$MODE" = "interactive" ]; then
    WORK="$(mktemp -d "${TMPDIR:-/tmp}/kiosk-vm-demo.XXXXXXXX")"
    APK="$WORK/synthetic-kiosk.apk"
    APK_SHA="$(python3 "$ROOT/scripts/make-synthetic-apk.py" --out "$APK")"
    STATE_FILE="$WORK/package-state.json"
    FAKE_STATE="$WORK/fake-adb-state.json"
    LEDGER="$WORK/fake-adb-ledger.jsonl"
    DERIVED="$WORK/DerivedData"

    echo "=== Building Debug macOS app ==="
    xcodebuild build \
        -project "$ROOT/KioskManagerMacOS.xcodeproj" \
        -scheme KioskManager \
        -configuration Debug \
        -destination "platform=macOS" \
        -derivedDataPath "$DERIVED"

    APP_BIN="$DERIVED/Build/Products/Debug/CU-Denver-Equity-Kiosk-Manager.app/Contents/MacOS/CU-Denver-Equity-Kiosk-Manager"
    echo "=== Interactive Demo Ready ==="
    echo "Scenario:         $SCENARIO"
    echo "Synthetic APK:    $APK"
    echo "APK SHA-256:      $APK_SHA"
    echo "Simulated Tablets: LENOVO-TAB-01, LENOVO-TAB-02"
    echo "Live ADB Ledger:  $LEDGER"
    echo ""
    echo "Launching CU-Denver-Equity-Kiosk-Manager.app..."
    touch "$LEDGER"

    KIOSK_TEST_ADB_PATH="$ROOT/scripts/fake-adb.py" \
    KIOSK_TEST_APK_PATH="$APK" \
    KIOSK_TEST_STATE_PATH="$STATE_FILE" \
    FAKE_ADB_STATE_FILE="$FAKE_STATE" \
    FAKE_ADB_LEDGER_FILE="$LEDGER" \
    FAKE_ADB_SCENARIO="$SCENARIO" \
    FAKE_ADB_EXPECTED_APK_SHA256="$APK_SHA" \
    "$APP_BIN" &
    APP_PID=$!

    trap 'kill "$APP_PID" 2>/dev/null || true' EXIT
    echo "Tailing live Fake-ADB ledger (Ctrl+C to stop)..."
    tail -f "$LEDGER" &
    TAIL_PID=$!
    wait "$APP_PID" || true
    kill "$TAIL_PID" 2>/dev/null || true
    echo "Demo ended. Artifacts preserved at: $WORK"
    exit 0
fi

echo "Unknown mode: $MODE" >&2
exit 1
