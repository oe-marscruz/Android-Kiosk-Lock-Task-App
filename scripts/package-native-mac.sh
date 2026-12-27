#!/usr/bin/env bash
set +x
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$ROOT"

APP_NAME="CU-Denver-Equity-Kiosk-Manager"
DMG_NAME="CU-Denver-Equity-Kiosk-Manager-Native.dmg"
DEV_APK_MODE=0

while [ "$#" -gt 0 ]; do
    case "$1" in
        --dev-apk) DEV_APK_MODE=1; shift ;;
        *) echo "Usage: $0 [--dev-apk]" >&2; exit 1 ;;
    esac
done

[ "$(uname -s)" = "Darwin" ] || { echo "ERROR: Run macOS packaging on a Mac." >&2; exit 1; }
[ -n "${KIOSK_RELEASE_APK:-}" ] || { echo "ERROR: Set KIOSK_RELEASE_APK to a verified release APK (or development APK with --dev-apk)." >&2; exit 1; }
[ -f "$KIOSK_RELEASE_APK" ] || { echo "ERROR: APK does not exist: $KIOSK_RELEASE_APK" >&2; exit 1; }
[ -x "$ROOT/platform-tools/adb" ] || { echo "ERROR: Missing executable macOS ADB at $ROOT/platform-tools/adb" >&2; exit 1; }

mkdir -p "$ROOT/tmp" "$ROOT/dist/macos-evidence"
WORK="$(mktemp -d "$ROOT/tmp/package-native.XXXXXXXX")"
STAGED_APK="$WORK/CU-Denver-Equity-Kiosk.apk"
cp "$KIOSK_RELEASE_APK" "$STAGED_APK"

# Release packaging must verify the staged APK from this repository root.
# Dev smoke packaging (--dev-apk) skips the production signature gate.
if [ "$DEV_APK_MODE" -eq 0 ]; then
    if [ ! -f "$ROOT/tools/verify-release-apk.sh" ]; then
        echo "ERROR: Missing tools/verify-release-apk.sh" >&2
        exit 1
    fi
    echo "Running release APK verification..."
    (cd "$ROOT" && bash "$ROOT/tools/verify-release-apk.sh" "$STAGED_APK")
fi

APK_SHA256="$(shasum -a 256 "$STAGED_APK" | awk '{print $1}')"

# Stage resources for Xcode build phase.
mkdir -p "$ROOT/StagedResources/platform-tools"
cp -f "$ROOT/platform-tools/adb" "$ROOT/StagedResources/platform-tools/adb"
chmod +x "$ROOT/StagedResources/platform-tools/adb"
cp -f "$STAGED_APK" "$ROOT/StagedResources/CU-Denver-Equity-Kiosk.apk"

echo "Generating Xcode project..."
xcodegen generate

echo "Building Release .app via xcodebuild..."
# Release project settings do not hardcode ad-hoc signing. VM smoke builds may
# override with KIOSK_CODE_SIGN_IDENTITY=- ; production should set a Developer ID.
SIGN_IDENTITY="${KIOSK_CODE_SIGN_IDENTITY:-}"
if [ -z "$SIGN_IDENTITY" ]; then
    if [ "$DEV_APK_MODE" -eq 1 ]; then
        echo "VM smoke packaging: KIOSK_CODE_SIGN_IDENTITY unset; using ad-hoc Release signing."
        SIGN_IDENTITY="-"
    else
        echo "ERROR: Set KIOSK_CODE_SIGN_IDENTITY for Release packaging (use '-' only for VM smoke)." >&2
        exit 1
    fi
fi
SIGN_REQUIRED=YES
if [ "$SIGN_IDENTITY" = "-" ]; then
    SIGN_REQUIRED=NO
fi
xcodebuild build \
    -project "$ROOT/KioskManagerMacOS.xcodeproj" \
    -scheme KioskManager \
    -configuration Release \
    -destination "platform=macOS" \
    -derivedDataPath "$WORK/DerivedData" \
    CODE_SIGN_IDENTITY="$SIGN_IDENTITY" \
    CODE_SIGNING_REQUIRED="$SIGN_REQUIRED"

BUILT_APP="$WORK/DerivedData/Build/Products/Release/$APP_NAME.app"
[ -d "$BUILT_APP" ] || { echo "ERROR: Built .app missing at $BUILT_APP" >&2; exit 1; }

# Relocate .app outside checkout before running headless --check-bundle.
DMG_DIR="$(mktemp -d "${TMPDIR:-/tmp}/kiosk-native-dmg.XXXXXXXX")"
trap 'rm -rf -- "$DMG_DIR"' EXIT
DMG_DIR="$(cd "$DMG_DIR" && pwd -P)"
case "$DMG_DIR/" in "$ROOT/"*) echo "ERROR: Relocation directory must be outside checkout." >&2; exit 1;; esac

ditto "$BUILT_APP" "$DMG_DIR/$APP_NAME.app"
(
    cd "$DMG_DIR"
    unset KIOSK_RELEASE_APK KIOSK_TEST_ADB_PATH KIOSK_TEST_APK_PATH KIOSK_TEST_STATE_PATH
    "$DMG_DIR/$APP_NAME.app/Contents/MacOS/$APP_NAME" --check-bundle \
        --expected-apk-sha256 "$APK_SHA256" \
        --report "$WORK/relocated-resources.json"
)
cat "$WORK/relocated-resources.json"

{
    echo "=== PACKAGING MODE ==="
    if [ "$DEV_APK_MODE" -eq 1 ]; then
        echo "NON_PRODUCTION_DEV_SMOKE_PACKAGING=true"
    else
        echo "NON_PRODUCTION_DEV_SMOKE_PACKAGING=false"
    fi
    echo "=== OS & ARCH ==="
    sw_vers
    uname -m
    echo "=== XCODE & SWIFT ==="
    xcodebuild -version
    swift --version
    echo "=== BINARY ARCH ==="
    lipo -info "$DMG_DIR/$APP_NAME.app/Contents/MacOS/$APP_NAME"
    echo "=== ADB ARCH ==="
    lipo -info "$DMG_DIR/$APP_NAME.app/Contents/Resources/platform-tools/adb"
    echo "=== ENTITLEMENTS ==="
    codesign -d --entitlements :- "$DMG_DIR/$APP_NAME.app" 2>&1 || true
} > "$WORK/toolchain.txt"

cp "$WORK/relocated-resources.json" "$WORK/toolchain.txt" "$ROOT/dist/macos-evidence/"

ln -s /Applications "$DMG_DIR/Applications"
mkdir -p "$DMG_DIR/Kiosk-APK"
cp "$STAGED_APK" "$DMG_DIR/Kiosk-APK/"
cat > "$DMG_DIR/README.txt" << 'EOF'
CU Denver Equity - Kiosk Manager (Native macOS)

Drag CU-Denver-Equity-Kiosk-Manager.app to Applications and launch it there.
The app bundles macOS ADB and the reviewed Android APK to provision Android tablets.
Kiosk-APK contains the same APK for manual inspection/installation.
Connect the designated Android test tablet via USB and accept USB debugging before setup.
EOF

hdiutil create -volname "CU Denver Equity Kiosk Manager" \
    -srcfolder "$DMG_DIR" -ov -format UDZO "$WORK/$DMG_NAME"
cp "$WORK/$DMG_NAME" "$ROOT/dist/$DMG_NAME"
echo "Native macOS DMG ready: $ROOT/dist/$DMG_NAME"
echo "Evidence directory: $ROOT/dist/macos-evidence"
