import XCTest
@testable import KioskCore

final class BundleAndApkTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kiosk-bundle-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func makeValidApkData() -> Data {
        let dex = SyntheticArchiveBuilder.buildMinimalDex(descriptors: [
            "Lcom/example/kiosklauncher/LauncherActivity;",
            "Lcom/example/webkiosk/MainActivity;",
            "Lcom/example/webkiosk/KioskDeviceAdminReceiver;"
        ])
        return SyntheticArchiveBuilder.buildStoredZip(files: [
            ("AndroidManifest.xml", Data("synthetic-manifest".utf8)),
            ("classes.dex", dex)
        ])
    }

    func testInspectValidSyntheticApkPasses() throws {
        let apkURL = tempDir.appendingPathComponent("valid.apk")
        let data = makeValidApkData()
        try data.write(to: apkURL)

        let summary = try DexInspector.inspectApkDex(apkURL: apkURL)
        XCTAssertEqual(summary.sha256, DexInspector.sha256Hex(of: data))
        XCTAssertEqual(summary.dexFiles, ["classes.dex"])
        XCTAssertEqual(summary.classCount, 3)
        XCTAssertTrue(summary.hasLauncherActivity)
        XCTAssertTrue(summary.hasDeviceAdminReceiver)
    }

    func testInspectApkMissingRequiredComponentFails() throws {
        let badDex = SyntheticArchiveBuilder.buildMinimalDex(descriptors: [
            "Lcom/example/webkiosk/MainActivity;"
        ])
        let zip = SyntheticArchiveBuilder.buildStoredZip(files: [
            ("AndroidManifest.xml", Data("synthetic-manifest".utf8)),
            ("classes.dex", badDex)
        ])
        let apkURL = tempDir.appendingPathComponent("missing-components.apk")
        try zip.write(to: apkURL)
        XCTAssertThrowsError(try DexInspector.inspectApkDex(apkURL: apkURL))
    }

    func testInspectApkCorruptCRC32Fails() throws {
        var data = makeValidApkData()
        // Corrupt a byte inside AndroidManifest.xml payload while keeping ZIP headers intact.
        if let range = data.range(of: Data("synthetic-manifest".utf8)) {
            data[range.lowerBound] ^= 0xFF
        }
        let apkURL = tempDir.appendingPathComponent("corrupt.apk")
        try data.write(to: apkURL)
        XCTAssertThrowsError(try DexInspector.inspectApkDex(apkURL: apkURL))
    }

    func testManifestComponentParsingAndResolution() throws {
        let xmlTree = """
          E: manifest (line=2)
            A: package="com.example.webkiosk" (Raw: "com.example.webkiosk")
            E: application (line=10)
              E: activity (line=12)
                A: android:name(0x01010003)="com.example.kiosklauncher.LauncherActivity" (Raw: "com.example.kiosklauncher.LauncherActivity")
                E: intent-filter (line=15)
                  E: category (line=16)
                    A: android:name(0x01010003)="android.intent.category.HOME" (Raw: "android.intent.category.HOME")
              E: receiver (line=20)
                A: android:name(0x01010003)=".KioskDeviceAdminReceiver" (Raw: ".KioskDeviceAdminReceiver")
        """
        let components = try DexInspector.manifestComponents(from: xmlTree)
        XCTAssertEqual(components.count, 2)
        XCTAssertTrue(components[0].isHome)
        XCTAssertEqual(components[0].name, KioskConstants.expectedHomeClass)
        XCTAssertEqual(components[1].name, KioskConstants.expectedAdminClass)
    }

    func testReleaseModeIgnoresEnvironmentOverrides() throws {
        let appURL = tempDir.appendingPathComponent("Test.app", isDirectory: true)
        let resURL = appURL.appendingPathComponent("Contents/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resURL, withIntermediateDirectories: true)
        let bundle = try XCTUnwrap(Bundle(url: appURL))

        let paths = BundleResources.resolveResourcePaths(
            bundle: bundle,
            environment: [
                "KIOSK_RELEASE_APK": "/tmp/evil.apk",
                "KIOSK_TEST_APK_PATH": "/tmp/evil-test.apk",
                "KIOSK_TEST_ADB_PATH": "/tmp/evil-adb"
            ],
            allowDebugOverrides: false
        )
        XCTAssertTrue(paths.isBundledApp)
        XCTAssertTrue(paths.apkPath.hasSuffix("Contents/Resources/\(KioskConstants.bundledApkFilename)"))
        XCTAssertTrue(paths.adbPath.hasSuffix("Contents/Resources/platform-tools/adb"))
    }

    func testCheckBundleEndToEndAndSymlinkContainment() throws {
        let appURL = tempDir.appendingPathComponent("Relocated.app", isDirectory: true)
        let resURL = appURL.appendingPathComponent("Contents/Resources", isDirectory: true)
        let ptURL = resURL.appendingPathComponent("platform-tools", isDirectory: true)
        try FileManager.default.createDirectory(at: ptURL, withIntermediateDirectories: true)

        let apkURL = resURL.appendingPathComponent(KioskConstants.bundledApkFilename)
        let apkData = makeValidApkData()
        try apkData.write(to: apkURL)
        let digest = DexInspector.sha256Hex(of: apkData)

        let adbURL = ptURL.appendingPathComponent("adb")
        try Data("synthetic-adb".utf8).write(to: adbURL)

        let bundle = try XCTUnwrap(Bundle(url: appURL))
        let runner = FakeAdbFixture()
        runner.customHandler = { args, _ in
            if args.last == "version" {
                return CommandResult(stdout: "Android Debug Bridge version 1.0.41\n", stderr: "", exitCode: 0)
            }
            return CommandResult(stdout: "", stderr: "unexpected call", exitCode: 1)
        }

        let report = try BundleResources.checkBundle(expectedSHA256: digest.uppercased(), bundle: bundle, runner: runner)
        XCTAssertEqual(report.status, "PASS")
        XCTAssertEqual(report.apkSHA256, digest)
        XCTAssertEqual(report.dexComponentsVerified, true)

        // Wrong SHA-256 must fail.
        XCTAssertThrowsError(try BundleResources.checkBundle(expectedSHA256: String(repeating: "0", count: 64), bundle: bundle, runner: runner))

        // Symlink escaping Contents/ must fail.
        let outside = tempDir.appendingPathComponent("outside.apk")
        try apkData.write(to: outside)
        try FileManager.default.removeItem(at: apkURL)
        try FileManager.default.createSymbolicLink(at: apkURL, withDestinationURL: outside)
        XCTAssertThrowsError(try BundleResources.checkBundle(expectedSHA256: digest, bundle: bundle, runner: runner))
    }

    func testCheckBundleCLIModeWritesJSONReport() throws {
        let reportURL = tempDir.appendingPathComponent("report.json")
        let code = BundleResources.runCheckBundleCLI(
            arguments: ["--expected-apk-sha256", "abc", "--report", reportURL.path],
            bundle: Bundle.main,
            runner: FakeAdbFixture()
        )
        XCTAssertEqual(code, 1)
        let raw = try Data(contentsOf: reportURL)
        let decoded = try JSONDecoder().decode(BundleCheckReport.self, from: raw)
        XCTAssertEqual(decoded.status, "FAIL")
    }
}
