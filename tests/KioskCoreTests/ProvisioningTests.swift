import XCTest
@testable import KioskCore

final class ProvisioningTests: XCTestCase {
    private var tempDir: URL!
    private var apkURL: URL!
    private var stateURL: URL!
    private var fake: FakeAdbFixture!
    private var client: AdbClient!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kiosk-prov-tests-\(UUID().uuidString)", isDirectory: true)
        let reviewedDir = tempDir.appendingPathComponent("reviewed builds", isDirectory: true)
        try FileManager.default.createDirectory(at: reviewedDir, withIntermediateDirectories: true)
        apkURL = reviewedDir.appendingPathComponent("kiosk.apk")
        try Data("synthetic host fixture".utf8).write(to: apkURL)
        stateURL = tempDir.appendingPathComponent("state.json")
        fake = FakeAdbFixture(serials: ["TABLET-1"])
        client = AdbClient(executable: "/usr/local/bin/adb", runner: fake)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func setupDevice(serial: String = "TABLET-1", log: (String) -> Void = { _ in }) throws {
        let device = try client.select(serial: serial)
        try ProvisioningEngine.setup(
            device: device,
            apkPath: apkURL.path,
            statePath: stateURL,
            sleep: { _ in },
            log: log
        )
    }

    func testDeviceStatesAndExplicitSelection() throws {
        let invalidOutputs = [
            "List of devices attached\n",
            "List of devices attached\nA unauthorized\nB offline\n",
            "List of devices attached\nA device\nB device\n",
            "List of devices attached\nA recovery\n"
        ]
        for output in invalidOutputs {
            XCTAssertThrowsError(try AdbDeviceParser.selectDevice(AdbDeviceParser.parseDevices(output)))
        }
        let rows = try AdbDeviceParser.parseDevices("List of devices attached\nA unauthorized\nB device product:x\n")
        XCTAssertEqual(try AdbDeviceParser.selectDevice(rows), "B")
        XCTAssertEqual(try AdbDeviceParser.selectDevice(rows, serial: "B"), "B")
        XCTAssertThrowsError(try AdbDeviceParser.selectDevice(rows, serial: "A"))
        XCTAssertThrowsError(try AdbDeviceParser.selectDevice(rows, serial: "C"))
    }

    func testDiscoveryFailureStopsBeforeDeviceCommands() {
        let failingFixture = FakeAdbFixture()
        failingFixture.customHandler = { _, _ in
            CommandResult(stdout: "List of devices attached", stderr: "offline", exitCode: 1)
        }
        let c = AdbClient(executable: "adb", runner: failingFixture)
        XCTAssertThrowsError(try c.select())
        XCTAssertEqual(failingFixture.recordedCalls().count, 1)
    }

    func testMalformedAndDuplicateRowsFail() {
        for bad in ["garbage", "A device\nA device", "-s device"] {
            XCTAssertThrowsError(try AdbDeviceParser.parseDevices(bad))
        }
    }

    func testSuccessSecondPassAndEveryCommandBound() throws {
        try setupDevice()
        let recordedAfterFirst = try Data(contentsOf: stateURL)
        try setupDevice()
        let recordedAfterSecond = try Data(contentsOf: stateURL)
        XCTAssertEqual(recordedAfterFirst, recordedAfterSecond)
        XCTAssertEqual(fake.primary.owner, KioskConstants.adminReceiver)
        XCTAssertEqual(fake.primary.home, KioskConstants.homeActivity)
        XCTAssertEqual(fake.primary.disabled, ["com.google.android.youtube"])
        let ownerCalls = fake.recordedCalls().filter { $0.contains("set-device-owner") }
        XCTAssertEqual(ownerCalls.count, 1)
        for call in fake.recordedCalls() where Array(call.dropFirst()) != ["devices", "-l"] {
            XCTAssertEqual(Array(call.dropFirst().prefix(2)), ["-s", "TABLET-1"])
        }
    }

    func testInstallFailuresNeverUninstallOrEnroll() {
        let results: [CommandResult] = [
            CommandResult(stdout: "", stderr: "Command timed out", exitCode: 1, timedOut: true),
            CommandResult(stdout: "Failure [INSTALL_FAILED_UPDATE_INCOMPATIBLE]", stderr: "", exitCode: 1),
            CommandResult(stdout: "Failure [INSTALL_FAILED_UPDATE_INCOMPATIBLE]", stderr: "", exitCode: 0),
            CommandResult(stdout: "Failure [INSTALL_FAILED_INVALID_APK]", stderr: "", exitCode: 1),
            CommandResult(stdout: "not confirmed", stderr: "", exitCode: 0),
            CommandResult(stdout: "Success", stderr: "adb failure", exitCode: 1)
        ]
        for res in results {
            fake.clearCalls()
            fake.primary.installResult = res
            XCTAssertThrowsError(try setupDevice())
            XCTAssertFalse(fake.recordedCalls().contains { $0.contains("uninstall") || $0.contains("set-device-owner") })
        }
    }

    func testOtherOwnerStopsBeforeInstall() {
        for owner in ["com.afwsamples.testdpc/.DeviceAdminReceiver", "\(KioskConstants.packageName)/.WrongReceiver"] {
            fake.clearCalls()
            fake.primary.owner = owner
            XCTAssertThrowsError(try setupDevice())
            XCTAssertFalse(fake.recordedCalls().contains { $0.contains("install") })
        }
    }

    func testGenericSuccessDoesNotProveOwnerOrHome() {
        fake.primary.setOwner = false
        XCTAssertThrowsError(try setupDevice())
        XCTAssertFalse(fake.recordedCalls().contains { $0.contains("set-home-activity") })

        fake.clearCalls()
        fake.primary.setOwner = true
        fake.primary.setHome = false
        XCTAssertThrowsError(try setupDevice())
        XCTAssertFalse(fake.recordedCalls().contains { $0.contains("start") })
    }

    func testFailedStepsStopDependentCommands() {
        let pairs: [(String, String)] = [
            ("set-device-owner", "query-activities"),
            ("set-home-activity", "start"),
            ("disable-user", "set-home-activity"),
            ("get-current-user", "install"),
            ("settings get", "disable-user"),
            ("am start", "activities")
        ]
        for (failed, forbidden) in pairs {
            fake = FakeAdbFixture(serials: ["TABLET-1"])
            fake.primary.failContaining = failed
            client = AdbClient(executable: "/usr/local/bin/adb", runner: fake)
            XCTAssertThrowsError(try setupDevice())
            XCTAssertFalse(fake.recordedCalls().contains { $0.contains(forbidden) },
                           "Expected \(forbidden) not to run after \(failed) failed")
        }
    }

    func testNoHomeChangeWhenRequiredAppUnavailable() {
        let badStates = [
            "installed=false hidden=false suspended=false enabled=0",
            "installed=true hidden=true suspended=false enabled=0",
            "installed=true hidden=false suspended=true enabled=0",
            "installed=true hidden=false suspended=false enabled=3",
            "unrecognized"
        ]
        for state in badStates {
            fake.clearCalls()
            fake.primary.packageUser = state
            XCTAssertThrowsError(try setupDevice())
            XCTAssertFalse(fake.recordedCalls().contains { $0.contains("set-home-activity") })
        }
    }

    func testNonPrimaryUserRejected() {
        fake.primary.user = "10"
        XCTAssertThrowsError(try setupDevice())
        XCTAssertFalse(fake.recordedCalls().contains { $0.contains("install") })
    }

    func testPolicyAndActualLockTaskRequiredIncludingAndroid16Fallback() throws {
        fake.primary.locked = true
        let valid = fake.primary.activitiesDump()
        XCTAssertNoThrow(try ProvisioningEngine.verifyLockTask(activityOutput: valid))

        let invalid = [
            valid.replacingOccurrences(of: "LOCKED", with: "PINNED"),
            valid.replacingOccurrences(of: "LOCKED", with: "NONE"),
            valid.replacingOccurrences(of: "u0:0", with: "u0:16"),
            valid.replacingOccurrences(of: "u0:[", with: "u10:["),
            valid.replacingOccurrences(of: "com.android.chrome, ", with: ""),
            valid.replacingOccurrences(of: "com.android.chrome, ", with: "com.android.chrome.evil, "),
            valid.replacingOccurrences(of: "u0:[", with: "u0:[com.vendor.unexpected, "),
            valid.replacingOccurrences(of: "10000:\(KioskConstants.packageName)", with: "10000:com.vendor.other"),
            valid.replacingOccurrences(of: "topResumedActivity=", with: "unrecognized=")
        ]
        for dump in invalid {
            XCTAssertThrowsError(try ProvisioningEngine.verifyLockTask(activityOutput: dump))
        }

        // Android 16 fallback format
        fake.primary.omitFeaturesInActivities = true
        fake.primary.useAndroid16Policy = true
        let a16Activities = fake.primary.activitiesDump()
        let a16Policy = fake.primary.policyDump()
        XCTAssertNoThrow(try ProvisioningEngine.verifyLockTask(activityOutput: a16Activities, policyOutput: a16Policy))

        for badPolicy in [
            "",
            a16Policy.replacingOccurrences(of: "mFlags= 0", with: "mFlags= 16"),
            a16Policy.replacingOccurrences(of: "User 0:", with: "User 10:"),
            a16Policy.replacingOccurrences(of: "com.android.chrome, ", with: "")
        ] {
            XCTAssertThrowsError(try ProvisioningEngine.verifyLockTask(activityOutput: a16Activities, policyOutput: badPolicy))
        }
    }

    func testLockTaskMissingNeverReportsCompletion() {
        fake.primary.startLocked = false
        var logs: [String] = []
        XCTAssertThrowsError(try setupDevice { logs.append($0) })
        XCTAssertFalse(logs.contains { $0.hasPrefix("Setup verified") })
    }

    func testRequiredRestrictionsEffectiveForUserZeroOnly() throws {
        let valid = fake.primary.restrictionsDump()
        XCTAssertNoThrow(try ProvisioningEngine.verifyRestrictions(userOutput: valid))
        let invalid = [
            "",
            valid.replacingOccurrences(of: "{0:", with: "{10:"),
            valid.replacingOccurrences(of: "no_safe_boot", with: "no_safe_boot=false"),
            valid.replacingOccurrences(of: "Effective restrictions:", with: "Base restrictions:"),
            valid.replacingOccurrences(of: "      no_safe_boot\n", with: "") + "  UserInfo{10:Other:0}\n    Effective restrictions:\n      no_safe_boot\n"
        ]
        for output in invalid {
            XCTAssertThrowsError(try ProvisioningEngine.verifyRestrictions(userOutput: output))
        }
    }

    func testDisconnectDuringFinalReadStopsImmediately() {
        fake.primary.failContaining = "dumpsys activity activities"
        XCTAssertThrowsError(try setupDevice())
        let reads = fake.recordedCalls().filter { $0.suffix(3) == ["dumpsys", "activity", "activities"] }
        XCTAssertEqual(reads.count, 1)
    }

    func testMissingApkNeverMutatesDevice() {
        let missing = tempDir.appendingPathComponent("missing.apk")
        XCTAssertThrowsError(try ProvisioningEngine.setup(
            device: client.select(serial: "TABLET-1"),
            apkPath: missing.path,
            statePath: stateURL
        ))
        XCTAssertEqual(fake.recordedCalls().count, 1)
    }

    func testTwoTabletIsolation() throws {
        let twoTab = FakeAdbFixture(serials: ["LENOVO-TAB-01", "LENOVO-TAB-02"])
        let twoClient = AdbClient(executable: "adb", runner: twoTab)
        let d1 = try twoClient.select(serial: "LENOVO-TAB-01")
        let d2 = try twoClient.select(serial: "LENOVO-TAB-02")

        XCTAssertThrowsError(try twoClient.select()) // must reject ambiguous selection

        try ProvisioningEngine.setup(device: d1, apkPath: apkURL.path, statePath: stateURL, sleep: { _ in })
        XCTAssertTrue(twoTab.tablets["LENOVO-TAB-01"]!.locked)
        XCTAssertFalse(twoTab.tablets["LENOVO-TAB-02"]!.locked)

        try ProvisioningEngine.setup(device: d2, apkPath: apkURL.path, statePath: stateURL, sleep: { _ in })
        try ProvisioningEngine.exitKiosk(on: d1)
        XCTAssertFalse(twoTab.tablets["LENOVO-TAB-01"]!.locked)
        XCTAssertTrue(twoTab.tablets["LENOVO-TAB-02"]!.locked)
    }

    func testOwnerParsingExactAndUserScoped() throws {
        XCTAssertNil(try ProvisioningEngine.ownerComponent(from: fake.primary.policyDump()))
        fake.primary.owner = KioskConstants.adminReceiver
        XCTAssertEqual(
            try ProvisioningEngine.ownerComponent(from: fake.primary.policyDump()),
            try ProvisioningEngine.componentName(KioskConstants.adminReceiver)
        )
        for bad in ["", "already owned", fake.primary.policyDump().replacingOccurrences(of: "User ID: 0", with: "User ID: 10")] {
            XCTAssertThrowsError(try ProvisioningEngine.ownerComponent(from: bad))
        }
    }
}
