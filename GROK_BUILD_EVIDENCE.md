# Grok Build Evidence — Native macOS Kiosk Manager

This is a **non-production VM smoke build**. Packaging used `--dev-apk` with a synthetic APK. Physical Lenovo Tab K11 Gen 2 tablets were not available and have not passed acceptance. Do not treat this as production ready.

Post-build review findings F1–F4 remain intact. This pass applied the Thermo-Nuclear code-quality refactor (R1–R8) without changing external behavior.

## 1. Host toolchain

| Item | Value |
| --- | --- |
| macOS | 26.6.2 (Build 25G83) |
| CPU | arm64 |
| Xcode | 27.2 (27B52) |
| Swift | Apple Swift version 6.4.2 (swiftlang-6.4.2.1.9 clang-2100.4.1.1) |
| Target | arm64-apple-macosx26.0 |
| Deployment | macOS 14.0 |

## 2. Pass/fail counts

| Step | Result |
| --- | --- |
| `swift test` | **31 passed, 0 failed** (`BundleAndApkTests` 7, `PackagePolicyTests` 6, `ProcessRunnerTests` 1, `ProvisioningTests` 17) |
| `xcodegen generate` | **PASS** |
| Xcode `KioskCoreTests` | **31 passed, 0 failed** |
| XCUITest (`xcodebuild test -scheme KioskManager`) | **4 passed, 0 failed** |
| Relocated `--check-bundle` | **PASS** — `status: PASS`, `frozen: true`, `dex_components_verified: true` |
| F1 negative test (`package-native-mac.sh` without `--dev-apk`) | **PASS** — invoked `tools/verify-release-apk.sh` and rejected the synthetic APK |

XCUITest cases:

1. `test01_WatchableTwoTabletSetupVerifyExitRestore` — passed
2. `test02_WatchableSigningMismatchAndSafetyGuards` — passed
3. `test03_WatchableViewControlsAndRemoteManagementQR` — passed
4. `test04_WatchableFactoryResetDoubleConfirmation` — passed

## 3. Refactor summary (R1–R8)

- R1: `SystemProcessRunner` waits on process exit, drains pipes on a shared concurrent queue, and bounds post-exit drain so inherited grandchild FDs cannot stall a completed command. New `ProcessRunnerTests` covers `/bin/sh -c "sleep 5 & echo done"`.
- R2: `--check-bundle --report` write failures now exit 1. `BundleCheckReport` is a PASS/FAIL sum type with the same flat JSON wire format. Debug resource overrides are applied once. APK bytes are read and hashed once.
- R3: ContentView uses one `ActiveAlert` state machine. Destructive confirmations pin the tablet serial. APK banner uses typed `ApkBadgeState`. Fullscreen logging inspects `NSWindow.styleMask`.
- R4: Device operations return a synchronous `OperationOutcome`. Status, alert, sheet, logs, and `isBusy = false` apply together on the main actor. Progress logs drain in order before the completion line. `refreshDevices()` and device actions share `runExclusiveOperation`.
- R5: `PackageStateStore.load` uses `JSONDecoder` and still rejects unsupported `package-state.json` versions.
- R6: `inspectApkDex(data:)` and `verifyApkWithAapt2` share CRC-32-checked DEX extraction.
- R7: Pure dumpsys parsing lives in `AndroidDiagnosticsParser`. Indent-block scanning and regex compilation are shared. Error structs share `KioskMessageError`.
- R8: `scripts/fake-adb.py` imports canonical `dex_classes` from `tools/check_apk_components.py`.

Hard invariants preserved: macOS-only targets, `com.apple.security.app-sandbox = false`, `ENABLE_HARDENED_RUNTIME = YES`, F1–F4 packaging/signing/layout fixes, accessibility identifiers, XCUITest alert titles/buttons, and JSON wire formats.

## 4. Review-fix notes

- F1: `scripts/package-native-mac.sh` now runs `$ROOT/tools/verify-release-apk.sh` when `DEV_APK_MODE=0`, and exits 1 if that script is missing.
- F2: `project.yml` enables hardened runtime, limits ad-hoc signing to Debug, copies staged resources in a post-build phase that fails closed for Release, and adds `KioskCore` / `KioskCoreTests` to the Xcode project and scheme.
- F3: macOS GUI sources live in `MacApp/`. `scripts/collect-review-evidence.sh` greps `Sources/ MacApp/`.
- Release VM smoke packaging uses ad-hoc signing only when `KIOSK_CODE_SIGN_IDENTITY` is unset and `--dev-apk` is passed. Production Release packaging requires `KIOSK_CODE_SIGN_IDENTITY`.

Native GUI files were moved from `app/` to `MacApp/` so they no longer share Android's `app/` directory.

## 5. Artifact paths

- DMG: `dist/CU-Denver-Equity-Kiosk-Manager-Native.dmg`
- Review bundle: `dist/macos-evidence/REVIEW_BUNDLE.md` (committed copy: `docs/macos-vm-evidence/REVIEW_BUNDLE.md`)
- Relocated check: `dist/macos-evidence/relocated-resources.json` (committed copy: `docs/macos-vm-evidence/relocated-resources.json`)
- Toolchain/entitlements: `dist/macos-evidence/toolchain.txt` (committed copy: `docs/macos-vm-evidence/toolchain.txt`)
- F1 negative test: `docs/macos-vm-evidence/f1-negative-test.txt`

## 6. Packaging mode

Packaging used `bash scripts/package-native-mac.sh --dev-apk` with a synthetic APK from `scripts/make-synthetic-apk.py`. This is **non-production smoke packaging**.

Release entitlements on the relocated app include `com.apple.security.app-sandbox` = `false`. Ad-hoc VM signing also recorded `com.apple.security.get-task-allow` = `true`. Hardened runtime remains enabled in `project.yml`.

The permanently compromised legacy signing certificate was not used.

## 7. F1 negative test — unverified synthetic APK rejected

The F1 negative test omitted `--dev-apk`. `package-native-mac.sh` invoked `tools/verify-release-apk.sh` and failed closed on the synthetic APK. Packaging did not continue.

```text
Negative test: package-native-mac.sh without --dev-apk must invoke
tools/verify-release-apk.sh and fail closed on a synthetic APK.

Host: macOS 26.6.2 arm64
Command:
  python3 scripts/make-synthetic-apk.py --out "$KIOSK_RELEASE_APK"
  bash scripts/package-native-mac.sh

Observed:
Running release APK verification...
ERROR: Version code must be an integer from 1 to 2100000000.
exit status: 1

The packager invoked $ROOT/tools/verify-release-apk.sh from the repository root.
The unverified synthetic APK was rejected. Packaging did not continue to xcodebuild.

Missing-verifier fail-closed check (script copied into a tree without tools/verify-release-apk.sh):
ERROR: Missing tools/verify-release-apk.sh
exit status: 1
```

## 8. Raw `docs/macos-vm-evidence/relocated-resources.json`

```json
{
  "adb_version" : "Android Debug Bridge version 1.0.41\nVersion 37.0.3-16887417\nInstalled as \/var\/folders\/bk\/tfnwp0_s16x7q640h3lzyb940000gn\/T\/kiosk-native-dmg.GYbq1AN1\/CU-Denver-Equity-Kiosk-Manager.app\/Contents\/Resources\/platform-tools\/adb\nRunning on Darwin 25.6.0 (arm64)",
  "apk_sha256" : "553fb9ee3b3ead0eb2452c88df0a818ad00fd513c89ba4ad9bdc70eac6153865",
  "architecture" : "arm64",
  "dex_class_count" : 3,
  "dex_components_verified" : true,
  "frozen" : true,
  "platform" : "Version 26.6.2 (Build 25G83)",
  "resource_root" : "\/private\/var\/folders\/bk\/tfnwp0_s16x7q640h3lzyb940000gn\/T\/kiosk-native-dmg.GYbq1AN1\/CU-Denver-Equity-Kiosk-Manager.app\/Contents\/Resources",
  "status" : "PASS"
}
```

## 9. Raw `docs/macos-vm-evidence/toolchain.txt`

```text
=== PACKAGING MODE ===
NON_PRODUCTION_DEV_SMOKE_PACKAGING=true
=== OS & ARCH ===
ProductName:		macOS
ProductVersion:		26.6.2
BuildVersion:		25G83
arm64
=== XCODE & SWIFT ===
Xcode 27.2
Build version 27B52
Apple Swift version 6.4.2 (swiftlang-6.4.2.1.9 clang-2100.4.1.1)
Target: arm64-apple-macosx26.0
=== BINARY ARCH ===
Non-fat file: /private/var/folders/bk/tfnwp0_s16x7q640h3lzyb940000gn/T/kiosk-native-dmg.GYbq1AN1/CU-Denver-Equity-Kiosk-Manager.app/Contents/MacOS/CU-Denver-Equity-Kiosk-Manager is architecture: arm64
=== ADB ARCH ===
Architectures in the fat file: /private/var/folders/bk/tfnwp0_s16x7q640h3lzyb940000gn/T/kiosk-native-dmg.GYbq1AN1/CU-Denver-Equity-Kiosk-Manager.app/Contents/Resources/platform-tools/adb are: x86_64 arm64 
=== ENTITLEMENTS ===
Executable=/private/var/folders/bk/tfnwp0_s16x7q640h3lzyb940000gn/T/kiosk-native-dmg.GYbq1AN1/CU-Denver-Equity-Kiosk-Manager.app/Contents/MacOS/CU-Denver-Equity-Kiosk-Manager
warning: Specifying ':' in the path is deprecated and will not work in a future release
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>com.apple.security.app-sandbox</key><false/><key>com.apple.security.files.user-selected.read-only</key><true/><key>com.apple.security.get-task-allow</key><true/><key>com.apple.security.network.client</key><true/></dict></plist>
```

## 10. Raw `docs/macos-vm-evidence/REVIEW_BUNDLE.md`

```markdown
# Native macOS Kiosk Manager — Forensic Review Bundle

Generated: 2026-12-27T22:04:45Z
Host: macOS 26.6.2 (arm64)
Xcode: Xcode 27.2 Build version 27B52 
Swift: Apple Swift version 6.4.2 (swiftlang-6.4.2.1.9 clang-2100.4.1.1)

## 1. Static Security & Anti-Tampering Scans
```text
--- Check /bin/sh or shell invocation in Swift ---
CLEAN: none found
--- Check waitUntilExit ordering in ProcessRunner.swift ---
--- Check KIOSK_TEST_ references ---
Sources/KioskCore/BundleResources.swift:214:            if let testAdb = environment["KIOSK_TEST_ADB_PATH"], !testAdb.isEmpty {
Sources/KioskCore/BundleResources.swift:217:            if let testApk = environment["KIOSK_TEST_APK_PATH"], !testApk.isEmpty {
MacApp/KioskViewModel.swift:154:        if let testState = env["KIOSK_TEST_STATE_PATH"], !testState.isEmpty {
--- Check compromised legacy cert SHA-256 references ---
Sources/KioskCore/KioskConstants.swift:36:    public static let compromisedLegacyCertSHA256 = "ccfbb9fe8d73e37df1361975c65dfa84ab1eb7be48fc31c931b6390c83b6d102"
--- Check App Sandbox entitlement ---
5:	<key>com.apple.security.app-sandbox</key>
6-	<false/>
--- Check @main is absent from KioskManagerApp.swift ---
3:// Intentionally NO @main attribute — MacApp/main.swift is the entry point so
--- Check unaligned load/unsafeBitCast in ZIP/DEX parsers ---
CLEAN: none found
--- Check for any iOS target references ---
Package.swift:5:    name: "KioskManagerMacOS",
Package.swift:10:        .library(name: "KioskCore", targets: ["KioskCore"]),
Package.swift:11:        .executable(name: "kiosk-cli", targets: ["kiosk-cli"])
Package.swift:15:            name: "KioskCore",
Package.swift:16:            path: "Sources/KioskCore"
Package.swift:19:            name: "kiosk-cli",
Package.swift:20:            dependencies: ["KioskCore"],
Package.swift:21:            path: "Sources/kiosk-cli"
Package.swift:24:            name: "KioskCoreTests",
Package.swift:25:            dependencies: ["KioskCore"],
Package.swift:26:            path: "tests/KioskCoreTests"
project.yml:1:name: KioskManagerMacOS
project.yml:26:  KioskCore:
project.yml:30:      - path: Sources/KioskCore
project.yml:33:        PRODUCT_BUNDLE_IDENTIFIER: edu.ucdenver.kiosk-core
project.yml:34:        PRODUCT_NAME: KioskCore
project.yml:35:        PRODUCT_MODULE_NAME: KioskCore
project.yml:40:  KioskManager:
project.yml:47:          - KioskManager.entitlements
project.yml:49:      - target: KioskCore
project.yml:52:        PRODUCT_BUNDLE_IDENTIFIER: edu.ucdenver.equity-kiosk-manager
project.yml:53:        PRODUCT_NAME: CU-Denver-Equity-Kiosk-Manager
project.yml:54:        PRODUCT_MODULE_NAME: KioskManager
project.yml:56:        CODE_SIGN_ENTITLEMENTS: MacApp/KioskManager.entitlements
project.yml:70:          APK_SRC="${SRCROOT}/StagedResources/CU-Denver-Equity-Kiosk.apk"
project.yml:73:              echo "ERROR: Release build requires ${SRCROOT}/StagedResources/platform-tools/adb and ${SRCROOT}/StagedResources/CU-Denver-Equity-Kiosk.apk" >&2
project.yml:82:            cp -f "$APK_SRC" "${RES}/CU-Denver-Equity-Kiosk.apk"
project.yml:86:        - KioskCoreTests
project.yml:87:        - KioskManagerUITests
project.yml:89:  KioskCoreTests:
project.yml:93:      - path: tests/KioskCoreTests
project.yml:95:      - target: KioskCore
project.yml:98:        PRODUCT_BUNDLE_IDENTIFIER: edu.ucdenver.equity-kiosk-manager.coretests
project.yml:100:  KioskManagerUITests:
project.yml:104:      - path: tests/KioskManagerUITests
project.yml:106:      - target: KioskManager
project.yml:109:        PRODUCT_BUNDLE_IDENTIFIER: edu.ucdenver.equity-kiosk-manager.uitests
project.yml:111:        TEST_TARGET_NAME: KioskManager
Sources/kiosk-cli/main.swift:2:import KioskCore
Sources/kiosk-cli/main.swift:20:              kiosk-cli devices [--adb PATH]
Sources/kiosk-cli/main.swift:21:              kiosk-cli setup [--adb PATH] [--serial SERIAL] [--apk PATH] [--state PATH]
Sources/kiosk-cli/main.swift:22:              kiosk-cli verify [--adb PATH] [--serial SERIAL]
Sources/kiosk-cli/main.swift:23:              kiosk-cli exit [--adb PATH] [--serial SERIAL]
Sources/kiosk-cli/main.swift:24:              kiosk-cli restore [--adb PATH] [--serial SERIAL] [--state PATH]
Sources/kiosk-cli/main.swift:25:              kiosk-cli inspect-apk <APK_PATH> [--aapt2 PATH]
Sources/kiosk-cli/main.swift:26:              kiosk-cli --check-bundle --expected-apk-sha256 <HEX> --report <PATH>
Sources/kiosk-cli/main.swift:72:                printStderr("Usage: kiosk-cli inspect-apk <APK_PATH> [--aapt2 PATH]")
Sources/kiosk-cli/main.swift:81:            print("KioskDeviceAdminReceiver present: \(summary.hasDeviceAdminReceiver)")
Sources/kiosk-cli/main.swift:110:            try ProvisioningEngine.exitKiosk(on: device)
Sources/KioskCore/ProcessRunner.swift:51:        label: "edu.ucdenver.kiosk.pipe-drain",
Sources/KioskCore/KioskConstants.swift:3:public enum KioskConstants {
Sources/KioskCore/KioskConstants.swift:4:    public static let packageName = "com.example.webkiosk"
Sources/KioskCore/KioskConstants.swift:5:    public static let adminReceiver = "com.example.webkiosk/.KioskDeviceAdminReceiver"
Sources/KioskCore/KioskConstants.swift:6:    public static let homeActivity = "com.example.webkiosk/com.example.kiosklauncher.LauncherActivity"
Sources/KioskCore/KioskConstants.swift:7:    public static let expectedHomeClass = "com.example.kiosklauncher.LauncherActivity"
Sources/KioskCore/KioskConstants.swift:8:    public static let expectedAdminClass = "com.example.webkiosk.KioskDeviceAdminReceiver"
Sources/KioskCore/KioskConstants.swift:11:        "com.example.webkiosk",
Sources/KioskCore/KioskConstants.swift:17:        "com.example.webkiosk",
Sources/KioskCore/KioskConstants.swift:38:    public static let bundleIdentifier = "edu.ucdenver.equity-kiosk-manager"
Sources/KioskCore/KioskConstants.swift:39:    public static let appProductName = "CU-Denver-Equity-Kiosk-Manager"
Sources/KioskCore/KioskConstants.swift:40:    public static let bundledApkFilename = "CU-Denver-Equity-Kiosk.apk"
Sources/KioskCore/KioskConstants.swift:41:    public static let stateDirectoryName = "CU-Denver-Equity-Kiosk"
Sources/KioskCore/KioskConstants.swift:47:public protocol KioskMessageError: LocalizedError, Equatable, Sendable {
Sources/KioskCore/KioskConstants.swift:51:extension KioskMessageError {
Sources/KioskCore/KioskConstants.swift:55:public struct ProvisioningError: KioskMessageError {
Sources/KioskCore/KioskConstants.swift:63:public struct PackagePolicyError: KioskMessageError {
Sources/KioskCore/KioskConstants.swift:71:public struct BundleResourceError: KioskMessageError {
Sources/KioskCore/KioskConstants.swift:79:public struct ApkInspectionError: KioskMessageError {
Sources/KioskCore/BundleResources.swift:201:                .appendingPathComponent(KioskConstants.bundledApkFilename, isDirectory: false)
Sources/KioskCore/PackagePolicy.swift:14:    public static let stateVersion = KioskConstants.stateVersion
Sources/KioskCore/PackagePolicy.swift:15:    public static let requiredPackages = KioskConstants.requiredPackages
Sources/KioskCore/PackagePolicy.swift:16:    public static let reviewedOptionalPackages = KioskConstants.reviewedOptionalPackages
Sources/KioskCore/PackagePolicy.swift:27:            .appendingPathComponent(KioskConstants.stateDirectoryName, isDirectory: true)
Sources/KioskCore/PackagePolicy.swift:28:            .appendingPathComponent(KioskConstants.stateFilename, isDirectory: false)
Sources/KioskCore/ProvisioningEngine.swift:51:        let expected = try componentName(KioskConstants.adminReceiver)
Sources/KioskCore/ProvisioningEngine.swift:53:            throw ProvisioningError("The exact kiosk receiver is not device owner for user 0.")
Sources/KioskCore/ProvisioningEngine.swift:68:              try componentName(matches[0][1]) == KioskConstants.homeActivity else {
Sources/KioskCore/ProvisioningEngine.swift:69:            throw ProvisioningError("The kiosk launcher is not the resolved Home activity for user 0.")
Sources/KioskCore/ProvisioningEngine.swift:125:        let expectedAdmin = try componentName(KioskConstants.adminReceiver)
Sources/KioskCore/ProvisioningEngine.swift:138:            try device.run(["shell", "dpm", "set-device-owner", "--user", "0", KioskConstants.adminReceiver])
Sources/KioskCore/ProvisioningEngine.swift:162:        try device.run(["shell", "cmd", "package", "set-home-activity", "--user", "0", KioskConstants.homeActivity])
Sources/KioskCore/ProvisioningEngine.swift:164:        try device.run(["shell", "am", "start", "-W", "--user", "0", "-n", KioskConstants.homeActivity])
Sources/KioskCore/ProvisioningEngine.swift:187:    public static func exitKiosk(on device: AdbDevice) throws {
Sources/KioskCore/ProvisioningEngine.swift:188:        try device.run(["shell", "am", "force-stop", "--user", "0", KioskConstants.packageName])
Sources/KioskCore/DexInspector.swift:139:        let hasHome = loaded.classes.contains(KioskConstants.expectedHomeClass)
Sources/KioskCore/DexInspector.swift:140:        let hasAdmin = loaded.classes.contains(KioskConstants.expectedAdminClass)
Sources/KioskCore/DexInspector.swift:142:        if !hasHome { missing.append(KioskConstants.expectedHomeClass) }
Sources/KioskCore/DexInspector.swift:143:        if !hasAdmin { missing.append(KioskConstants.expectedAdminClass) }
Sources/KioskCore/DexInspector.swift:250:        if !homes.contains(KioskConstants.expectedHomeClass) {
Sources/KioskCore/DexInspector.swift:251:            missing.append("expected HOME declaration: \(KioskConstants.expectedHomeClass)")
Sources/KioskCore/DexInspector.swift:253:        if !receivers.contains(KioskConstants.expectedAdminClass) {
Sources/KioskCore/DexInspector.swift:254:            missing.append("expected receiver declaration: \(KioskConstants.expectedAdminClass)")
Sources/KioskCore/AndroidDiagnosticsParser.swift:92:                if packages == KioskConstants.lockPackages {
Sources/KioskCore/AndroidDiagnosticsParser.swift:119:        if allowed != KioskConstants.lockPackages {
Sources/KioskCore/AndroidDiagnosticsParser.swift:144:                #"\b"# + NSRegularExpression.escapedPattern(for: KioskConstants.packageName) + #"(?:/|\s|\})"#,
Sources/KioskCore/AndroidDiagnosticsParser.swift:147:            throw ProvisioningError("The kiosk package was not found in active locked tasks.")
Sources/KioskCore/AndroidDiagnosticsParser.swift:150:        let escapedHome = NSRegularExpression.escapedPattern(for: KioskConstants.homeActivity)
Sources/KioskCore/AndroidDiagnosticsParser.swift:152:            throw ProvisioningError("The kiosk Home activity is not resumed; unlock the test tablet and retry.")
Sources/KioskCore/AndroidDiagnosticsParser.swift:200:        let missing = KioskConstants.requiredRestrictions.subtracting(enabled).sorted()
MacApp/RemoteManagementSheets.swift:7:    @ObservedObject var viewModel: KioskViewModel
MacApp/RemoteManagementSheets.swift:51:    @ObservedObject var viewModel: KioskViewModel
MacApp/KioskViewModel.swift:3:import KioskCore
MacApp/KioskViewModel.swift:126:final class KioskViewModel: ObservableObject {
MacApp/KioskViewModel.swift:346:    func setupKiosk() {
MacApp/KioskViewModel.swift:361:    func verifyKiosk() {
MacApp/KioskViewModel.swift:368:                    message: "All kiosk invariants verified on \(device.serial)."
MacApp/KioskViewModel.swift:375:    func exitKiosk() {
MacApp/KioskViewModel.swift:377:            try ProvisioningEngine.exitKiosk(on: device)
MacApp/KioskViewModel.swift:379:                status: (title: "Kiosk exited", detail: device.serial, kind: .connected),
MacApp/KioskViewModel.swift:381:                    title: "Kiosk Exited",
MacApp/KioskViewModel.swift:424:        if let url = URL(string: KioskConstants.remoteConsoleURL) {
MacApp/KioskManagerApp.swift:5:struct KioskManagerApp: App {
MacApp/KioskManagerApp.swift:6:    @StateObject private var viewModel = KioskViewModel()
MacApp/KioskManagerApp.swift:9:        WindowGroup("CU Denver Equity — Kiosk Manager") {
MacApp/KioskManagerApp.swift:18:            CommandMenu("Kiosk") {
MacApp/main.swift:2:import KioskCore
MacApp/main.swift:11:KioskManagerApp.main()
MacApp/ContentView.swift:4:    @ObservedObject var viewModel: KioskViewModel
MacApp/ContentView.swift:107:            Text("CU Denver Equity — Kiosk Manager")
MacApp/ContentView.swift:188:                viewModel.setupKiosk()
MacApp/ContentView.swift:190:                Label("Setup Kiosk", systemImage: "lock.fill")
MacApp/ContentView.swift:196:            .accessibilityIdentifier("setupKioskButton")
MacApp/ContentView.swift:199:                viewModel.verifyKiosk()
MacApp/ContentView.swift:205:            .accessibilityIdentifier("verifyKioskButton")
MacApp/ContentView.swift:208:                viewModel.exitKiosk()
MacApp/ContentView.swift:210:                Label("Exit Kiosk", systemImage: "lock.open")
MacApp/ContentView.swift:214:            .accessibilityIdentifier("exitKioskButton")
MacApp/ContentView.swift:332:        Text("1. Connect Android tablet via USB  2. Select serial & click 'Setup Kiosk'  3. Require 'Setup Complete'")
MacApp/Info.plist:8:	<string>CU Denver Equity Kiosk Manager</string>
MacApp/Info.plist:16:	<string>CU-Denver-Equity-Kiosk-Manager</string>
MacApp/Info.plist:30:	<string>CU Denver Office of Equity — Android Kiosk Lock Task Manager</string>
```

## 2. SwiftPM Unit Tests (`swift test`)
```text
Building for debugging...
[1 / 5]
Build complete! (0.28 secs)
Test Suite 'All tests' started at 2026-12-27 14:04:47.566.
Test Suite 'KioskCoreTests.xctest' started at 2026-12-27 14:04:47.567.
Test Suite 'BundleAndApkTests' started at 2026-12-27 14:04:47.567.
Test Case '-[KioskCoreTests.BundleAndApkTests testCheckBundleCLIModeWritesJSONReport]' started.
{
  "error" : "Bundle verification requires the packaged .app application",
  "status" : "FAIL"
}
Test Case '-[KioskCoreTests.BundleAndApkTests testCheckBundleCLIModeWritesJSONReport]' passed (0.003 seconds).
Test Case '-[KioskCoreTests.BundleAndApkTests testCheckBundleEndToEndAndSymlinkContainment]' started.
Test Case '-[KioskCoreTests.BundleAndApkTests testCheckBundleEndToEndAndSymlinkContainment]' passed (0.004 seconds).
Test Case '-[KioskCoreTests.BundleAndApkTests testInspectApkCorruptCRC32Fails]' started.
Test Case '-[KioskCoreTests.BundleAndApkTests testInspectApkCorruptCRC32Fails]' passed (0.001 seconds).
Test Case '-[KioskCoreTests.BundleAndApkTests testInspectApkMissingRequiredComponentFails]' started.
Test Case '-[KioskCoreTests.BundleAndApkTests testInspectApkMissingRequiredComponentFails]' passed (0.001 seconds).
Test Case '-[KioskCoreTests.BundleAndApkTests testInspectValidSyntheticApkPasses]' started.
Test Case '-[KioskCoreTests.BundleAndApkTests testInspectValidSyntheticApkPasses]' passed (0.001 seconds).
Test Case '-[KioskCoreTests.BundleAndApkTests testManifestComponentParsingAndResolution]' started.
Test Case '-[KioskCoreTests.BundleAndApkTests testManifestComponentParsingAndResolution]' passed (0.000 seconds).
Test Case '-[KioskCoreTests.BundleAndApkTests testReleaseModeIgnoresEnvironmentOverrides]' started.
Test Case '-[KioskCoreTests.BundleAndApkTests testReleaseModeIgnoresEnvironmentOverrides]' passed (0.001 seconds).
Test Suite 'BundleAndApkTests' passed at 2026-12-27 14:04:47.576.
	 Executed 7 tests, with 0 failures (0 unexpected) in 0.009 (0.009) seconds
Test Suite 'PackagePolicyTests' started at 2026-12-27 14:04:47.576.
Test Case '-[KioskCoreTests.PackagePolicyTests testComponentPackageParsingIgnoresInvalidValues]' started.
Test Case '-[KioskCoreTests.PackagePolicyTests testComponentPackageParsingIgnoresInvalidValues]' passed (0.000 seconds).
Test Case '-[KioskCoreTests.PackagePolicyTests testCorruptedStateAndInvalidSerialRejected]' started.
Test Case '-[KioskCoreTests.PackagePolicyTests testCorruptedStateAndInvalidSerialRejected]' passed (0.001 seconds).
Test Case '-[KioskCoreTests.PackagePolicyTests testFailedDisableIsNotRecorded]' started.
Test Case '-[KioskCoreTests.PackagePolicyTests testFailedDisableIsNotRecorded]' passed (0.002 seconds).
Test Case '-[KioskCoreTests.PackagePolicyTests testFailedRestoreRemainsRecordedForRetry]' started.
Test Case '-[KioskCoreTests.PackagePolicyTests testFailedRestoreRemainsRecordedForRetry]' passed (0.001 seconds).
Test Case '-[KioskCoreTests.PackagePolicyTests testOnlyReviewedOptionalPackagesAreDisabled]' started.
Test Case '-[KioskCoreTests.PackagePolicyTests testOnlyReviewedOptionalPackagesAreDisabled]' passed (0.001 seconds).
Test Case '-[KioskCoreTests.PackagePolicyTests testSetupTwiceThenRestoreOnlyUndoesSetupChanges]' started.
Test Case '-[KioskCoreTests.PackagePolicyTests testSetupTwiceThenRestoreOnlyUndoesSetupChanges]' passed (0.002 seconds).
Test Suite 'PackagePolicyTests' passed at 2026-12-27 14:04:47.584.
	 Executed 6 tests, with 0 failures (0 unexpected) in 0.007 (0.008) seconds
Test Suite 'ProcessRunnerTests' started at 2026-12-27 14:04:47.584.
Test Case '-[KioskCoreTests.ProcessRunnerTests testGrandchildInheritedFileDescriptorsDoNotStallCompletedCommand]' started.
Test Case '-[KioskCoreTests.ProcessRunnerTests testGrandchildInheritedFileDescriptorsDoNotStallCompletedCommand]' passed (0.255 seconds).
Test Suite 'ProcessRunnerTests' passed at 2026-12-27 14:04:47.838.
	 Executed 1 test, with 0 failures (0 unexpected) in 0.255 (0.255) seconds
Test Suite 'ProvisioningTests' started at 2026-12-27 14:04:47.838.
Test Case '-[KioskCoreTests.ProvisioningTests testDeviceStatesAndExplicitSelection]' started.
Test Case '-[KioskCoreTests.ProvisioningTests testDeviceStatesAndExplicitSelection]' passed (0.002 seconds).
Test Case '-[KioskCoreTests.ProvisioningTests testDisconnectDuringFinalReadStopsImmediately]' started.
Test Case '-[KioskCoreTests.ProvisioningTests testDisconnectDuringFinalReadStopsImmediately]' passed (0.002 seconds).
Test Case '-[KioskCoreTests.ProvisioningTests testDiscoveryFailureStopsBeforeDeviceCommands]' started.
Test Case '-[KioskCoreTests.ProvisioningTests testDiscoveryFailureStopsBeforeDeviceCommands]' passed (0.001 seconds).
Test Case '-[KioskCoreTests.ProvisioningTests testFailedStepsStopDependentCommands]' started.
Test Case '-[KioskCoreTests.ProvisioningTests testFailedStepsStopDependentCommands]' passed (0.005 seconds).
Test Case '-[KioskCoreTests.ProvisioningTests testGenericSuccessDoesNotProveOwnerOrHome]' started.
Test Case '-[KioskCoreTests.ProvisioningTests testGenericSuccessDoesNotProveOwnerOrHome]' passed (0.002 seconds).
Test Case '-[KioskCoreTests.ProvisioningTests testInstallFailuresNeverUninstallOrEnroll]' started.
Test Case '-[KioskCoreTests.ProvisioningTests testInstallFailuresNeverUninstallOrEnroll]' passed (0.001 seconds).
Test Case '-[KioskCoreTests.ProvisioningTests testLockTaskMissingNeverReportsCompletion]' started.
Test Case '-[KioskCoreTests.ProvisioningTests testLockTaskMissingNeverReportsCompletion]' passed (0.002 seconds).
Test Case '-[KioskCoreTests.ProvisioningTests testMalformedAndDuplicateRowsFail]' started.
Test Case '-[KioskCoreTests.ProvisioningTests testMalformedAndDuplicateRowsFail]' passed (0.001 seconds).
Test Case '-[KioskCoreTests.ProvisioningTests testMissingApkNeverMutatesDevice]' started.
Test Case '-[KioskCoreTests.ProvisioningTests testMissingApkNeverMutatesDevice]' passed (0.001 seconds).
Test Case '-[KioskCoreTests.ProvisioningTests testNoHomeChangeWhenRequiredAppUnavailable]' started.
Test Case '-[KioskCoreTests.ProvisioningTests testNoHomeChangeWhenRequiredAppUnavailable]' passed (0.001 seconds).
Test Case '-[KioskCoreTests.ProvisioningTests testNonPrimaryUserRejected]' started.
Test Case '-[KioskCoreTests.ProvisioningTests testNonPrimaryUserRejected]' passed (0.000 seconds).
Test Case '-[KioskCoreTests.ProvisioningTests testOtherOwnerStopsBeforeInstall]' started.
Test Case '-[KioskCoreTests.ProvisioningTests testOtherOwnerStopsBeforeInstall]' passed (0.001 seconds).
Test Case '-[KioskCoreTests.ProvisioningTests testOwnerParsingExactAndUserScoped]' started.
Test Case '-[KioskCoreTests.ProvisioningTests testOwnerParsingExactAndUserScoped]' passed (0.000 seconds).
Test Case '-[KioskCoreTests.ProvisioningTests testPolicyAndActualLockTaskRequiredIncludingAndroid16Fallback]' started.
Test Case '-[KioskCoreTests.ProvisioningTests testPolicyAndActualLockTaskRequiredIncludingAndroid16Fallback]' passed (0.001 seconds).
Test Case '-[KioskCoreTests.ProvisioningTests testRequiredRestrictionsEffectiveForUserZeroOnly]' started.
Test Case '-[KioskCoreTests.ProvisioningTests testRequiredRestrictionsEffectiveForUserZeroOnly]' passed (0.001 seconds).
Test Case '-[KioskCoreTests.ProvisioningTests testSuccessSecondPassAndEveryCommandBound]' started.
Test Case '-[KioskCoreTests.ProvisioningTests testSuccessSecondPassAndEveryCommandBound]' passed (0.002 seconds).
Test Case '-[KioskCoreTests.ProvisioningTests testTwoTabletIsolation]' started.
Test Case '-[KioskCoreTests.ProvisioningTests testTwoTabletIsolation]' passed (0.003 seconds).
Test Suite 'ProvisioningTests' passed at 2026-12-27 14:04:47.864.
	 Executed 17 tests, with 0 failures (0 unexpected) in 0.024 (0.025) seconds
Test Suite 'KioskCoreTests.xctest' passed at 2026-12-27 14:04:47.864.
	 Executed 31 tests, with 0 failures (0 unexpected) in 0.295 (0.297) seconds
Test Suite 'All tests' passed at 2026-12-27 14:04:47.864.
	 Executed 31 tests, with 0 failures (0 unexpected) in 0.295 (0.298) seconds
◇ Test run started.
↳ Testing Library Version: 2403
↳ Target Platform: arm64e-apple-macos14.0
✔ Test run with 0 tests in 0 suites passed after 0.001 seconds.
```

## 3. Relocated Bundle Check Report
```json
{
  "adb_version" : "Android Debug Bridge version 1.0.41\nVersion 37.0.3-16887417\nInstalled as \/var\/folders\/bk\/tfnwp0_s16x7q640h3lzyb940000gn\/T\/kiosk-native-dmg.GYbq1AN1\/CU-Denver-Equity-Kiosk-Manager.app\/Contents\/Resources\/platform-tools\/adb\nRunning on Darwin 25.6.0 (arm64)",
  "apk_sha256" : "553fb9ee3b3ead0eb2452c88df0a818ad00fd513c89ba4ad9bdc70eac6153865",
  "architecture" : "arm64",
  "dex_class_count" : 3,
  "dex_components_verified" : true,
  "frozen" : true,
  "platform" : "Version 26.6.2 (Build 25G83)",
  "resource_root" : "\/private\/var\/folders\/bk\/tfnwp0_s16x7q640h3lzyb940000gn\/T\/kiosk-native-dmg.GYbq1AN1\/CU-Denver-Equity-Kiosk-Manager.app\/Contents\/Resources",
  "status" : "PASS"
}
```

## 4. Toolchain & Entitlements Report
```text
=== PACKAGING MODE ===
NON_PRODUCTION_DEV_SMOKE_PACKAGING=true
=== OS & ARCH ===
ProductName:		macOS
ProductVersion:		26.6.2
BuildVersion:		25G83
arm64
=== XCODE & SWIFT ===
Xcode 27.2
Build version 27B52
Apple Swift version 6.4.2 (swiftlang-6.4.2.1.9 clang-2100.4.1.1)
Target: arm64-apple-macosx26.0
=== BINARY ARCH ===
Non-fat file: /private/var/folders/bk/tfnwp0_s16x7q640h3lzyb940000gn/T/kiosk-native-dmg.GYbq1AN1/CU-Denver-Equity-Kiosk-Manager.app/Contents/MacOS/CU-Denver-Equity-Kiosk-Manager is architecture: arm64
=== ADB ARCH ===
Architectures in the fat file: /private/var/folders/bk/tfnwp0_s16x7q640h3lzyb940000gn/T/kiosk-native-dmg.GYbq1AN1/CU-Denver-Equity-Kiosk-Manager.app/Contents/Resources/platform-tools/adb are: x86_64 arm64 
=== ENTITLEMENTS ===
Executable=/private/var/folders/bk/tfnwp0_s16x7q640h3lzyb940000gn/T/kiosk-native-dmg.GYbq1AN1/CU-Denver-Equity-Kiosk-Manager.app/Contents/MacOS/CU-Denver-Equity-Kiosk-Manager
warning: Specifying ':' in the path is deprecated and will not work in a future release
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>com.apple.security.app-sandbox</key><false/><key>com.apple.security.files.user-selected.read-only</key><true/><key>com.apple.security.get-task-allow</key><true/><key>com.apple.security.network.client</key><true/></dict></plist>
```

## 5. Git Status & Diff (if git repo)
```text
--- git diff --stat ---
```
```
