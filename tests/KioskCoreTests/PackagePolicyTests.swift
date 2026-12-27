import XCTest
@testable import KioskCore

final class PackagePolicyTests: XCTestCase {
    private var tempDir: URL!
    private var stateURL: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kiosk-policy-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        stateURL = tempDir.appendingPathComponent("package-state.json")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func makeRunner(
        disabled: Set<String> = [],
        failDisable: Set<String> = [],
        failEnable: Set<String> = []
    ) -> (([String]) -> CommandResult, () -> Set<String>, () -> [[String]]) {
        var current = disabled
        var commands: [[String]] = []
        let runner: ([String]) -> CommandResult = { args in
            commands.append(args)
            if args == ["shell", "pm", "list", "packages", "-d", "--user", "0"] {
                return CommandResult(stdout: current.sorted().map { "package:\($0)\n" }.joined(), stderr: "", exitCode: 0)
            }
            if args.prefix(4) == ["shell", "pm", "disable-user", "--user"], let pkg = args.last {
                if failDisable.contains(pkg) {
                    return CommandResult(stdout: "", stderr: "disable rejected", exitCode: 1)
                }
                current.insert(pkg)
                return CommandResult(stdout: "Package \(pkg) new state: disabled-user\n", stderr: "", exitCode: 0)
            }
            if args.prefix(4) == ["shell", "pm", "enable", "--user"], let pkg = args.last {
                if failEnable.contains(pkg) {
                    return CommandResult(stdout: "", stderr: "enable rejected", exitCode: 1)
                }
                current.remove(pkg)
                return CommandResult(stdout: "Package \(pkg) new state: enabled\n", stderr: "", exitCode: 0)
            }
            return CommandResult(stdout: "", stderr: "unexpected \(args)", exitCode: 1)
        }
        return (runner, { current }, { commands })
    }

    func testOnlyReviewedOptionalPackagesAreDisabled() throws {
        let launcherOutput = [
            "com.example.webkiosk/.MainActivity",
            "com.android.chrome/com.google.android.apps.chrome.Main",
            "com.android.settings/.Settings",
            "com.google.android.deskclock/.DeskClock",
            "com.google.android.inputmethod.latin/.setup.SetupActivity",
            "com.example.accessibility/.SettingsActivity",
            "com.vendor.unknown/.MainActivity",
            "com.google.android.youtube/.HomeActivity"
        ].joined(separator: "\n")

        let (runner, getDisabled, _) = makeRunner()
        let result = try PackagePolicy.applyPackagePolicy(
            adbRunner: runner,
            statePath: stateURL,
            deviceID: "TABLET-1",
            discoveredLauncherPackages: PackagePolicy.launcherPackages(from: launcherOutput),
            protectedPackages: ["com.google.android.inputmethod.latin", "com.example.accessibility"]
        )
        XCTAssertEqual(result.changed, ["com.google.android.youtube"])
        XCTAssertEqual(result.failures, [])
        XCTAssertEqual(getDisabled(), ["com.google.android.youtube"])
    }

    func testSetupTwiceThenRestoreOnlyUndoesSetupChanges() throws {
        let unrelated = "com.vendor.previously.disabled"
        let discovered: Set<String> = [
            "com.google.android.youtube",
            "com.google.android.apps.youtube.music",
            unrelated
        ]
        let (runner, getDisabled, _) = makeRunner(disabled: [unrelated])

        let first = try PackagePolicy.applyPackagePolicy(
            adbRunner: runner, statePath: stateURL, deviceID: "TABLET-1", discoveredLauncherPackages: discovered
        )
        let saved1 = try Data(contentsOf: stateURL)
        let second = try PackagePolicy.applyPackagePolicy(
            adbRunner: runner, statePath: stateURL, deviceID: "TABLET-1", discoveredLauncherPackages: discovered
        )
        let saved2 = try Data(contentsOf: stateURL)

        XCTAssertEqual(Set(first.changed), ["com.google.android.youtube", "com.google.android.apps.youtube.music"])
        XCTAssertEqual(second.changed, [])
        XCTAssertEqual(saved1, saved2)

        let restored = try PackagePolicy.restorePackagePolicy(adbRunner: runner, statePath: stateURL, deviceID: "TABLET-1")
        XCTAssertEqual(Set(restored.changed), ["com.google.android.youtube", "com.google.android.apps.youtube.music"])
        XCTAssertEqual(getDisabled(), [unrelated])
    }

    func testFailedDisableIsNotRecorded() throws {
        let pkg = "com.google.android.youtube"
        let (runner, _, _) = makeRunner(failDisable: [pkg])
        let result = try PackagePolicy.applyPackagePolicy(
            adbRunner: runner, statePath: stateURL, deviceID: "TABLET-1", discoveredLauncherPackages: [pkg]
        )
        XCTAssertEqual(result.changed, [])
        XCTAssertEqual(result.failures, [pkg])
        let loaded = try PackageStateStore.load(from: stateURL)
        XCTAssertTrue(loaded.devices.isEmpty)
    }

    func testFailedRestoreRemainsRecordedForRetry() throws {
        let pkg = "com.google.android.youtube"
        let (runner1, getDisabled, _) = makeRunner()
        _ = try PackagePolicy.applyPackagePolicy(
            adbRunner: runner1, statePath: stateURL, deviceID: "TABLET-1", discoveredLauncherPackages: [pkg]
        )
        let (runner2, _, _) = makeRunner(disabled: getDisabled(), failEnable: [pkg])
        let result = try PackagePolicy.restorePackagePolicy(adbRunner: runner2, statePath: stateURL, deviceID: "TABLET-1")
        XCTAssertEqual(result.failures, [pkg])
        let loaded = try PackageStateStore.load(from: stateURL)
        XCTAssertEqual(loaded.devices["TABLET-1"]?.packages, [pkg: "enabled"])
    }

    func testCorruptedStateAndInvalidSerialRejected() throws {
        try Data("not-json".utf8).write(to: stateURL)
        XCTAssertThrowsError(try PackageStateStore.load(from: stateURL))
        try? FileManager.default.removeItem(at: stateURL)
        let (runner, _, _) = makeRunner()
        for badSerial in ["", "unknown", "null"] {
            XCTAssertThrowsError(try PackagePolicy.applyPackagePolicy(
                adbRunner: runner, statePath: stateURL, deviceID: badSerial, discoveredLauncherPackages: []
            ))
        }
    }

    func testComponentPackageParsingIgnoresInvalidValues() {
        let output = """
        com.google.android.inputmethod.latin/.LatinIME
        com.example.reader/.AccessibilityService:com.example.other/.Service
        null
        """
        XCTAssertEqual(
            PackagePolicy.componentPackages(from: output),
            ["com.google.android.inputmethod.latin", "com.example.reader", "com.example.other"]
        )
    }
}
