import XCTest

/// Watchable macOS UI tests driving the real SwiftUI `CU-Denver-Equity-Kiosk-Manager.app`
/// against `scripts/fake-adb.py` and a real spec-valid synthetic APK.
final class KioskManagerUITests: XCTestCase {
    private var repoRoot: URL!
    private var tempDir: URL!
    private var fakeAdbURL: URL!
    private var syntheticApkURL: URL!
    private var syntheticApkSHA256: String!
    private var statePathURL: URL!
    private var fakeStateURL: URL!
    private var ledgerURL: URL!

    override func setUpWithError() throws {
        continueAfterFailure = false
        repoRoot = try findRepoRoot(from: #filePath)
        fakeAdbURL = repoRoot.appendingPathComponent("scripts/fake-adb.py")
        XCTAssertTrue(FileManager.default.fileExists(atPath: fakeAdbURL.path), "Missing scripts/fake-adb.py")

        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kiosk-ui-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        syntheticApkURL = tempDir.appendingPathComponent("synthetic-kiosk.apk")
        syntheticApkSHA256 = try generateSyntheticApk(at: syntheticApkURL)

        statePathURL = tempDir.appendingPathComponent("package-state.json")
        fakeStateURL = tempDir.appendingPathComponent("fake-adb-state.json")
        ledgerURL = tempDir.appendingPathComponent("fake-adb-ledger.jsonl")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func findRepoRoot(from filePath: String) throws -> URL {
        var dir = URL(fileURLWithPath: filePath).deletingLastPathComponent()
        for _ in 0..<8 {
            let pkg = dir.appendingPathComponent("Package.swift")
            if FileManager.default.fileExists(atPath: pkg.path) {
                return dir
            }
            dir = dir.deletingLastPathComponent()
        }
        throw NSError(domain: "KioskManagerUITests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not locate Package.swift"])
    }

    private func generateSyntheticApk(at outputURL: URL) throws -> String {
        let script = repoRoot.appendingPathComponent("scripts/make-synthetic-apk.py")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        proc.arguments = ["python3", script.path, "--out", outputURL.path]
        let pipe = Pipe()
        proc.standardOutput = pipe
        try proc.run()
        let outData = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0, "make-synthetic-apk.py failed")
        return String(decoding: outData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func launchApp(scenario: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["KIOSK_TEST_ADB_PATH"] = fakeAdbURL.path
        app.launchEnvironment["KIOSK_TEST_APK_PATH"] = syntheticApkURL.path
        app.launchEnvironment["KIOSK_TEST_STATE_PATH"] = statePathURL.path
        app.launchEnvironment["FAKE_ADB_STATE_FILE"] = fakeStateURL.path
        app.launchEnvironment["FAKE_ADB_LEDGER_FILE"] = ledgerURL.path
        app.launchEnvironment["FAKE_ADB_SCENARIO"] = scenario
        app.launchEnvironment["FAKE_ADB_EXPECTED_APK_SHA256"] = syntheticApkSHA256
        app.launch()
        return app
    }

    private func readLedger() throws -> [[String: Any]] {
        guard FileManager.default.fileExists(atPath: ledgerURL.path) else { return [] }
        let text = try String(contentsOf: ledgerURL, encoding: .utf8)
        return try text.split(whereSeparator: \.isNewline).compactMap { line in
            guard let data = line.data(using: .utf8) else { return nil }
            return try JSONSerialization.jsonObject(with: data) as? [String: Any]
        }
    }

    private func selectTablet(_ serial: String, in app: XCUIApplication) {
        let picker = app.popUpButtons["devicePicker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 8))
        picker.click()
        let menuItem = app.menuItems.matching(NSPredicate(format: "title CONTAINS %@", serial)).firstMatch
        XCTAssertTrue(menuItem.waitForExistence(timeout: 5), "Menu item for \(serial) not found")
        menuItem.click()
    }

    private func dismissAlert(titled expectedTitle: String, button: String = "OK", in app: XCUIApplication, timeout: TimeInterval = 10) {
        // Result alerts appear after async ADB work, so wait for a sheet before falling back to a dialog.
        let sheet = app.sheets.firstMatch
        let dialog = app.dialogs.firstMatch
        let alert: XCUIElement
        if sheet.waitForExistence(timeout: timeout) {
            alert = sheet
        } else {
            XCTAssertTrue(dialog.waitForExistence(timeout: 1), "Expected alert '\(expectedTitle)'")
            alert = dialog
        }
        XCTAssertTrue(alert.staticTexts[expectedTitle].exists || alert.descendants(matching: .staticText).matching(NSPredicate(format: "value CONTAINS %@ OR title CONTAINS %@", expectedTitle, expectedTitle)).firstMatch.exists,
                      "Alert title did not contain '\(expectedTitle)'")
        alert.buttons[button].click()
    }

    func test01_WatchableTwoTabletSetupVerifyExitRestore() throws {
        let app = launchApp(scenario: "happy-2-tablets")

        XCTAssertTrue(app.staticTexts["headerTitle"].waitForExistence(timeout: 8))
        let status = app.staticTexts["statusLabel"]
        XCTAssertTrue(status.waitForExistence(timeout: 8))
        XCTAssertEqual(status.value as? String ?? status.label, "Select a tablet")

        // Tablet 1 full lifecycle
        selectTablet("LENOVO-TAB-01", in: app)
        app.buttons["setupKioskButton"].click()
        dismissAlert(titled: "Setup Complete", in: app)

        app.buttons["verifyKioskButton"].click()
        dismissAlert(titled: "Verification Passed", in: app)

        app.buttons["exitKioskButton"].click()
        dismissAlert(titled: "Kiosk Exited", in: app)

        app.buttons["restoreChangesButton"].click()
        dismissAlert(titled: "Restore Setup Changes", button: "Restore", in: app)
        dismissAlert(titled: "Setup Changes Restored", in: app)

        // Tablet 2 setup proves independent multi-tablet operation
        selectTablet("LENOVO-TAB-02", in: app)
        app.buttons["setupKioskButton"].click()
        dismissAlert(titled: "Setup Complete", in: app)

        let ledger = try readLedger()
        let installCalls = ledger.filter { entry in
            let args = entry["args"] as? [String] ?? []
            return args.contains("install") && args.contains("-r")
        }
        XCTAssertEqual(installCalls.count, 2, "Expected install -r on both simulated tablets")
        for call in installCalls {
            XCTAssertEqual(call["apk_sha256_verified"] as? Bool, true)
            XCTAssertEqual(call["apk_dex_verified"] as? Bool, true)
        }
    }

    func test02_WatchableSigningMismatchAndSafetyGuards() throws {
        let app = launchApp(scenario: "signing-mismatch")
        selectTablet("LENOVO-TAB-01", in: app)
        app.buttons["setupKioskButton"].click()
        dismissAlert(titled: "Setup Failed", in: app)

        let ledger = try readLedger()
        XCTAssertFalse(ledger.contains { ($0["args"] as? [String] ?? []).contains("uninstall") })
        XCTAssertFalse(ledger.contains { ($0["args"] as? [String] ?? []).contains("set-device-owner") })
    }

    func test03_WatchableViewControlsAndRemoteManagementQR() throws {
        let app = launchApp(scenario: "happy-2-tablets")
        selectTablet("LENOVO-TAB-01", in: app)

        app.buttons["darkModeButton"].click()
        app.buttons["accessibilityButton"].click()
        app.buttons["accessibilityButton"].click()
        app.buttons["darkModeButton"].click()

        app.buttons["remoteMgmtButton"].click()
        XCTAssertTrue(app.buttons["remoteIntroContinueButton"].waitForExistence(timeout: 5))
        app.buttons["remoteIntroContinueButton"].click()

        let tokenField = app.textFields["enrollmentTokenField"]
        XCTAssertTrue(tokenField.waitForExistence(timeout: 5))
        tokenField.click()
        tokenField.typeText("afw#setup-vm-test-token-98765")
        app.buttons["enrollmentTokenSubmitButton"].click()

        dismissAlert(titled: "Factory Reset Required", button: "Factory Reset & Show QR", in: app)
        XCTAssertTrue(app.images["enrollmentQRCodeImage"].waitForExistence(timeout: 8))
        app.buttons["enrollmentQRCloseButton"].click()

        let ledger = try readLedger()
        let wipes = ledger.filter { ($0["args"] as? [String] ?? []).contains("recovery") }
        XCTAssertEqual(wipes.count, 1)
        XCTAssertEqual(wipes.first?["serial"] as? String, "LENOVO-TAB-01")
    }

    func test04_WatchableFactoryResetDoubleConfirmation() throws {
        let app = launchApp(scenario: "happy-2-tablets")
        selectTablet("LENOVO-TAB-01", in: app)

        // Cancel at step 1
        app.buttons["factoryResetButton"].click()
        dismissAlert(titled: "Factory Reset", button: "Cancel", in: app)
        XCTAssertEqual(try readLedger().filter { ($0["args"] as? [String] ?? []).contains("recovery") }.count, 0)

        // Confirm step 1, cancel step 2
        app.buttons["factoryResetButton"].click()
        dismissAlert(titled: "Factory Reset", button: "Continue", in: app)
        dismissAlert(titled: "Final Warning", button: "Cancel", in: app)
        XCTAssertEqual(try readLedger().filter { ($0["args"] as? [String] ?? []).contains("recovery") }.count, 0)

        // Confirm both steps
        app.buttons["factoryResetButton"].click()
        dismissAlert(titled: "Factory Reset", button: "Continue", in: app)
        dismissAlert(titled: "Final Warning", button: "Erase Tablet", in: app)
        dismissAlert(titled: "Reset Requested", in: app)

        let wipes = try readLedger().filter { ($0["args"] as? [String] ?? []).contains("recovery") }
        XCTAssertEqual(wipes.count, 1)
        XCTAssertEqual(wipes.first?["serial"] as? String, "LENOVO-TAB-01")
    }
}
