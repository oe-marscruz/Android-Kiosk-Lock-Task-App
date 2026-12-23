#!/bin/bash
# macOS: Download ADB, and optionally JDK plus Android SDK for APK builds.
# Use --adb-only when the Mac only needs USB debugging and the desktop GUI.
set -e
cd "$(dirname "$0")"

ADB_ONLY=0
for arg in "$@"; do
    case "$arg" in
        --adb-only) ADB_ONLY=1 ;;
        --help|-h)
            cat <<'EOF'
Usage: bash setup-tools-mac.sh [--adb-only]

  --adb-only   Install Android platform-tools (ADB) only. Enough to launch the
               desktop GUI and run setup/exit/verify against a Lenovo tablet.
  (default)    Also install JDK 17 and Android SDK packages for APK builds.
EOF
            exit 0
            ;;
        *)
            echo "ERROR: Unknown argument: $arg" >&2
            exit 1
            ;;
    esac
done

if [ "$(uname -s)" != Darwin ]; then
    echo 'ERROR: Run setup-tools-mac.sh on a Mac. On Windows use setup-tools.bat.' >&2
    exit 1
fi

echo "============================================"
echo " Kiosk Toolchain Setup — macOS"
echo "============================================"

PLATFORM_TOOLS_URL="https://dl.google.com/android/repository/platform-tools-latest-darwin.zip"
CMDLINE_TOOLS_URL="https://dl.google.com/android/repository/commandlinetools-mac-13114758_latest.zip"
ARCH="$(uname -m)"
case "$ARCH" in
    arm64) JDK_ARCH=aarch64 ;;
    x86_64) JDK_ARCH=x64 ;;
    *)
        echo "ERROR: Unsupported Mac architecture: $ARCH" >&2
        exit 1
        ;;
esac
JDK_URL="https://api.adoptium.net/v3/binary/latest/17/ga/mac/${JDK_ARCH}/jdk/hotspot/normal/eclipse"

# --- ADB Platform Tools ---
if [ ! -f "platform-tools/adb" ]; then
    echo "[1/4] Downloading Android Platform Tools for macOS..."
    curl --fail --location -o /tmp/platform-tools.zip "$PLATFORM_TOOLS_URL"
    unzip -o /tmp/platform-tools.zip -d .
    rm /tmp/platform-tools.zip
    echo "    Platform Tools installed."
else
    echo "[1/4] Platform Tools already installed."
fi
chmod +x platform-tools/adb 2>/dev/null || true
if [ ! -x "platform-tools/adb" ]; then
    echo 'ERROR: platform-tools/adb is missing or not executable.' >&2
    exit 1
fi
platform-tools/adb version

if [ "$ADB_ONLY" -eq 1 ]; then
    echo ""
    echo "============================================"
    echo " ADB SETUP COMPLETE"
    echo "============================================"
    echo ""
    echo "Enable USB debugging on the Lenovo Tab K11 Gen 2, then:"
    echo "  bash launch-kiosk-manager.sh"
    echo "  bash devices-kiosk.sh"
    echo "  bash setup-kiosk.sh --serial TABLET_SERIAL --apk \"/path/to/reviewed kiosk.apk\""
    echo "  bash verify-kiosk.sh --serial TABLET_SERIAL"
    echo "  bash exit-kiosk.sh --serial TABLET_SERIAL"
    echo ""
    exit 0
fi

# --- JDK 17 ---
if [ ! -d "jdk" ] || [ -z "$(ls -A jdk 2>/dev/null)" ]; then
    echo "[2/4] Downloading JDK 17 for macOS ($JDK_ARCH)..."
    mkdir -p jdk
    curl --fail --location -o /tmp/jdk.tar.gz "$JDK_URL"
    tar -xzf /tmp/jdk.tar.gz -C jdk --strip-components=1
    rm /tmp/jdk.tar.gz
    echo "    JDK 17 installed."
else
    echo "[2/4] JDK 17 already installed."
fi

# --- Android SDK Command-Line Tools ---
if [ ! -f "android-sdk/cmdline-tools/latest/bin/sdkmanager" ]; then
    echo "[3/4] Downloading Android SDK Command-Line Tools..."
    curl --fail --location -o /tmp/cmdline-tools.zip "$CMDLINE_TOOLS_URL"
    mkdir -p android-sdk/cmdline-tools
    unzip -o /tmp/cmdline-tools.zip -d android-sdk/cmdline-tools
    mv android-sdk/cmdline-tools/cmdline-tools android-sdk/cmdline-tools/latest 2>/dev/null || true
    rm /tmp/cmdline-tools.zip
    echo "    SDK Command-Line Tools installed."
else
    echo "[3/4] SDK Command-Line Tools already installed."
fi

# --- Install SDK packages ---
echo "[4/4] Installing Android SDK packages (platform + build-tools)..."
export ANDROID_SDK_ROOT="$(pwd)/android-sdk"
JDK_HOME=$(ls -d jdk/*/Contents/Home 2>/dev/null || ls -d jdk/Contents/Home 2>/dev/null || echo "jdk")
export JAVA_HOME="$(pwd)/$JDK_HOME"

echo y | "$ANDROID_SDK_ROOT/cmdline-tools/latest/bin/sdkmanager" --sdk_root="$ANDROID_SDK_ROOT" --licenses 2>/dev/null || true
"$ANDROID_SDK_ROOT/cmdline-tools/latest/bin/sdkmanager" --sdk_root="$ANDROID_SDK_ROOT" "platforms;android-35" "build-tools;35.0.0"

if [ -f "$ANDROID_SDK_ROOT/platforms/android-35/android.jar" ]; then
    echo "    SDK packages installed successfully."
else
    echo "    WARNING: SDK package install may have failed."
fi

echo ""
echo "============================================"
echo " SETUP COMPLETE"
echo "============================================"
echo ""
echo "Desktop GUI: bash launch-kiosk-manager.sh"
echo "APK build:   bash build-apk-mac.sh development"
echo ""
