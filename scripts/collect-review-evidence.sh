#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$ROOT"

EVIDENCE_DIR="$ROOT/dist/macos-evidence"
mkdir -p "$EVIDENCE_DIR"
OUT="$EVIDENCE_DIR/REVIEW_BUNDLE.md"

{
    echo "# Native macOS Kiosk Manager — Forensic Review Bundle"
    echo ""
    echo "Generated: $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    echo "Host: $(sw_vers -productName 2>/dev/null || uname -s) $(sw_vers -productVersion 2>/dev/null || uname -r) ($(uname -m))"
    echo "Xcode: $(xcodebuild -version 2>/dev/null | tr '\n' ' ' || echo 'N/A')"
    echo "Swift: $(swift --version 2>/dev/null | head -n 1 || echo 'N/A')"
    echo ""

    echo "## 1. Static Security & Anti-Tampering Scans"
    echo '```text'
    echo "--- Check /bin/sh or shell invocation in Swift ---"
    grep -rn "/bin/sh\|/bin/bash\|/usr/bin/env" Sources/ MacApp/ || echo "CLEAN: none found"
    echo "--- Check waitUntilExit ordering in ProcessRunner.swift ---"
    grep -n "waitUntilExit\|readDataToEndOfFile" Sources/KioskCore/ProcessRunner.swift || true
    echo "--- Check KIOSK_TEST_ references ---"
    grep -rn "KIOSK_TEST_" Sources/ MacApp/ || echo "CLEAN: none found"
    echo "--- Check compromised legacy cert SHA-256 references ---"
    grep -rn "ccfbb9fe8d73e37df1361975c65dfa84ab1eb7be48fc31c931b6390c83b6d102" Sources/ MacApp/ || echo "CLEAN: none found"
    echo "--- Check App Sandbox entitlement ---"
    grep -n -A 1 "app-sandbox" MacApp/KioskManager.entitlements || echo "MISSING"
    echo "--- Check @main is absent from KioskManagerApp.swift ---"
    grep -n "@main" MacApp/KioskManagerApp.swift || echo "CLEAN: no @main on KioskManagerApp"
    echo "--- Check unaligned load/unsafeBitCast in ZIP/DEX parsers ---"
    grep -rn "unsafeBitCast\|\.load(as:" Sources/KioskCore/ZipArchiveReader.swift Sources/KioskCore/DexInspector.swift || echo "CLEAN: none found"
    echo "--- Check for any iOS target references ---"
    grep -rn "iOS\|UIKit\|ios" Package.swift project.yml Sources/ MacApp/ || echo "CLEAN: macOS only"
    echo '```'
    echo ""

    echo "## 2. SwiftPM Unit Tests (\`swift test\`)"
    echo '```text'
    swift test 2>&1 || echo "SWIFT_TEST_FAILED=true"
    echo '```'
    echo ""

    echo "## 3. Relocated Bundle Check Report"
    echo '```json'
    if [ -f "$EVIDENCE_DIR/relocated-resources.json" ]; then
        cat "$EVIDENCE_DIR/relocated-resources.json"
    else
        echo '{"status":"MISSING","note":"Run scripts/package-native-mac.sh first"}'
    fi
    echo '```'
    echo ""

    echo "## 4. Toolchain & Entitlements Report"
    echo '```text'
    if [ -f "$EVIDENCE_DIR/toolchain.txt" ]; then
        cat "$EVIDENCE_DIR/toolchain.txt"
    else
        echo "MISSING: Run scripts/package-native-mac.sh first"
    fi
    echo '```'
    echo ""

    echo "## 5. Git Status & Diff (if git repo)"
    echo '```text'
    if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        git status --short
        echo "--- git diff --stat ---"
        git diff --stat
    else
        echo "Not a git repository"
    fi
    echo '```'
} > "$OUT"

echo "Forensic review bundle written to: $OUT"
