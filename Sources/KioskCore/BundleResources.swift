import Foundation

public struct ResourcePaths: Equatable, Sendable {
    public let resourceRoot: URL
    public let adbPath: String
    public let apkPath: String
    public let isBundledApp: Bool

    public init(resourceRoot: URL, adbPath: String, apkPath: String, isBundledApp: Bool) {
        self.resourceRoot = resourceRoot
        self.adbPath = adbPath
        self.apkPath = apkPath
        self.isBundledApp = isBundledApp
    }
}

public struct BundleCheckSuccess: Equatable, Sendable {
    public let resourceRoot: String
    public let apkSHA256: String
    public let adbVersion: String
    public let platform: String
    public let architecture: String
    public let frozen: Bool
    public let dexComponentsVerified: Bool
    public let dexClassCount: Int

    public init(
        resourceRoot: String,
        apkSHA256: String,
        adbVersion: String,
        platform: String,
        architecture: String,
        frozen: Bool,
        dexComponentsVerified: Bool,
        dexClassCount: Int
    ) {
        self.resourceRoot = resourceRoot
        self.apkSHA256 = apkSHA256
        self.adbVersion = adbVersion
        self.platform = platform
        self.architecture = architecture
        self.frozen = frozen
        self.dexComponentsVerified = dexComponentsVerified
        self.dexClassCount = dexClassCount
    }
}

public enum BundleCheckReport: Codable, Equatable, Sendable {
    case pass(BundleCheckSuccess)
    case fail(String)

    public var status: String {
        switch self {
        case .pass: return "PASS"
        case .fail: return "FAIL"
        }
    }

    public var resourceRoot: String? {
        if case .pass(let success) = self { return success.resourceRoot }
        return nil
    }

    public var apkSHA256: String? {
        if case .pass(let success) = self { return success.apkSHA256 }
        return nil
    }

    public var adbVersion: String? {
        if case .pass(let success) = self { return success.adbVersion }
        return nil
    }

    public var platform: String? {
        if case .pass(let success) = self { return success.platform }
        return nil
    }

    public var architecture: String? {
        if case .pass(let success) = self { return success.architecture }
        return nil
    }

    public var frozen: Bool? {
        if case .pass(let success) = self { return success.frozen }
        return nil
    }

    public var dexComponentsVerified: Bool? {
        if case .pass(let success) = self { return success.dexComponentsVerified }
        return nil
    }

    public var dexClassCount: Int? {
        if case .pass(let success) = self { return success.dexClassCount }
        return nil
    }

    public var error: String? {
        if case .fail(let message) = self { return message }
        return nil
    }

    enum CodingKeys: String, CodingKey {
        case status
        case resourceRoot = "resource_root"
        case apkSHA256 = "apk_sha256"
        case adbVersion = "adb_version"
        case platform
        case architecture
        case frozen
        case dexComponentsVerified = "dex_components_verified"
        case dexClassCount = "dex_class_count"
        case error
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let status = try container.decode(String.self, forKey: .status)
        switch status {
        case "PASS":
            self = .pass(
                BundleCheckSuccess(
                    resourceRoot: try container.decode(String.self, forKey: .resourceRoot),
                    apkSHA256: try container.decode(String.self, forKey: .apkSHA256),
                    adbVersion: try container.decode(String.self, forKey: .adbVersion),
                    platform: try container.decode(String.self, forKey: .platform),
                    architecture: try container.decode(String.self, forKey: .architecture),
                    frozen: try container.decode(Bool.self, forKey: .frozen),
                    dexComponentsVerified: try container.decode(Bool.self, forKey: .dexComponentsVerified),
                    dexClassCount: try container.decode(Int.self, forKey: .dexClassCount)
                )
            )
        case "FAIL":
            self = .fail(try container.decode(String.self, forKey: .error))
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .status,
                in: container,
                debugDescription: "Bundle check status must be PASS or FAIL"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .pass(let success):
            try container.encode("PASS", forKey: .status)
            try container.encode(success.resourceRoot, forKey: .resourceRoot)
            try container.encode(success.apkSHA256, forKey: .apkSHA256)
            try container.encode(success.adbVersion, forKey: .adbVersion)
            try container.encode(success.platform, forKey: .platform)
            try container.encode(success.architecture, forKey: .architecture)
            try container.encode(success.frozen, forKey: .frozen)
            try container.encode(success.dexComponentsVerified, forKey: .dexComponentsVerified)
            try container.encode(success.dexClassCount, forKey: .dexClassCount)
        case .fail(let message):
            try container.encode("FAIL", forKey: .status)
            try container.encode(message, forKey: .error)
        }
    }

    static func currentArchitecture() -> String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }
}

public enum BundleResources {
    #if DEBUG
    public static let defaultAllowDebugOverrides = true
    #else
    public static let defaultAllowDebugOverrides = false
    #endif

    public static func resolveResourcePaths(
        bundle: Bundle = .main,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        allowDebugOverrides: Bool = defaultAllowDebugOverrides
    ) -> ResourcePaths {
        let isBundledApp = bundle.bundleURL.pathExtension == "app"
        let resourceRoot: URL
        var adbPath: String
        var apkPath: String

        if isBundledApp {
            resourceRoot = bundle.resourceURL ?? bundle.bundleURL
                .appendingPathComponent("Contents", isDirectory: true)
                .appendingPathComponent("Resources", isDirectory: true)
            adbPath = resourceRoot
                .appendingPathComponent("platform-tools", isDirectory: true)
                .appendingPathComponent("adb", isDirectory: false)
                .path
            apkPath = resourceRoot
                .appendingPathComponent(KioskConstants.bundledApkFilename, isDirectory: false)
                .path
        } else {
            resourceRoot = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            adbPath = resourceRoot
                .appendingPathComponent("platform-tools", isDirectory: true)
                .appendingPathComponent("adb", isDirectory: false)
                .path
            apkPath = environment["KIOSK_RELEASE_APK"] ?? ""
        }

        #if DEBUG
        if allowDebugOverrides {
            if let testAdb = environment["KIOSK_TEST_ADB_PATH"], !testAdb.isEmpty {
                adbPath = testAdb
            }
            if let testApk = environment["KIOSK_TEST_APK_PATH"], !testApk.isEmpty {
                apkPath = testApk
            } else if isBundledApp, let releaseApk = environment["KIOSK_RELEASE_APK"], !releaseApk.isEmpty {
                apkPath = releaseApk
            }
        }
        #endif

        return ResourcePaths(resourceRoot: resourceRoot, adbPath: adbPath, apkPath: apkPath, isBundledApp: isBundledApp)
    }

    public static func isPathContained(filePath: String, within containerURL: URL) -> Bool {
        let resolvedFile = URL(fileURLWithPath: filePath).standardizedFileURL.resolvingSymlinksInPath().path
        let resolvedContainer = containerURL.standardizedFileURL.resolvingSymlinksInPath().path
        let prefix = resolvedContainer.hasSuffix("/") ? resolvedContainer : resolvedContainer + "/"
        return resolvedFile.hasPrefix(prefix)
    }

    public static func checkBundle(
        expectedSHA256: String,
        bundle: Bundle = .main,
        runner: CommandRunning = SystemProcessRunner()
    ) throws -> BundleCheckReport {
        guard bundle.bundleURL.pathExtension == "app" else {
            throw BundleResourceError("Bundle verification requires the packaged .app application")
        }

        // Strict containment: NEVER honor environment overrides during bundle acceptance check.
        let paths = resolveResourcePaths(bundle: bundle, environment: [:], allowDebugOverrides: false)
        let contentsContainer = bundle.bundleURL
            .appendingPathComponent("Contents", isDirectory: true)

        for candidate in [paths.adbPath, paths.apkPath] {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: candidate, isDirectory: &isDir), !isDir.boolValue else {
                throw BundleResourceError("Missing or empty bundled resource: \(candidate)")
            }
            let attrs = try FileManager.default.attributesOfItem(atPath: candidate)
            let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
            guard size > 0 else {
                throw BundleResourceError("Missing or empty bundled resource: \(candidate)")
            }
            guard isPathContained(filePath: candidate, within: contentsContainer) else {
                throw BundleResourceError("Resource resolves outside the frozen bundle: \(candidate)")
            }
        }

        let apkURL = URL(fileURLWithPath: paths.apkPath)
        let apkData = try Data(contentsOf: apkURL)
        let dexSummary = try DexInspector.inspectApkDex(data: apkData)
        guard dexSummary.sha256.caseInsensitiveCompare(expectedSHA256) == .orderedSame else {
            throw BundleResourceError("Bundled APK SHA-256 differs from the verified packaging input")
        }

        // Execute ONLY `adb version` — never start the server or contact a tablet.
        let result = runner.run(executable: paths.adbPath, arguments: ["version"], timeout: 15)
        guard result.exitCode == 0 else {
            throw BundleResourceError("Bundled ADB failed to execute: \(result.stderr.isEmpty ? result.stdout : result.stderr)")
        }
        guard result.stdout.contains("Android Debug Bridge version ") else {
            throw BundleResourceError("Bundled ADB did not report its version")
        }

        return .pass(
            BundleCheckSuccess(
                resourceRoot: paths.resourceRoot.path,
                apkSHA256: dexSummary.sha256,
                adbVersion: result.stdout.trimmingCharacters(in: .whitespacesAndNewlines),
                platform: ProcessInfo.processInfo.operatingSystemVersionString,
                architecture: BundleCheckReport.currentArchitecture(),
                frozen: true,
                dexComponentsVerified: true,
                dexClassCount: dexSummary.classCount
            )
        )
    }

    public static func runCheckBundleCLI(
        arguments: [String],
        bundle: Bundle = .main,
        runner: CommandRunning = SystemProcessRunner()
    ) -> Int32 {
        var expectedSHA = ""
        var reportPath = ""

        var idx = 0
        while idx < arguments.count {
            let arg = arguments[idx]
            if arg == "--expected-apk-sha256", idx + 1 < arguments.count {
                expectedSHA = arguments[idx + 1]
                idx += 2
            } else if arg == "--report", idx + 1 < arguments.count {
                reportPath = arguments[idx + 1]
                idx += 2
            } else {
                idx += 1
            }
        }

        let report: BundleCheckReport
        if expectedSHA.isEmpty || reportPath.isEmpty {
            report = .fail("Usage: --check-bundle --expected-apk-sha256 <HEX> --report <PATH>")
        } else {
            do {
                report = try checkBundle(expectedSHA256: expectedSHA, bundle: bundle, runner: runner)
            } catch {
                report = .fail(error.localizedDescription)
            }
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            var out = try encoder.encode(report)
            out.append(0x0A)
            if !reportPath.isEmpty {
                let reportURL = URL(fileURLWithPath: reportPath)
                try FileManager.default.createDirectory(
                    at: reportURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try out.write(to: reportURL, options: [.atomic])
            }
            FileHandle.standardOutput.write(out)
        } catch {
            let message = "Failed to write check-bundle report: \(error.localizedDescription)\n"
            if let data = message.data(using: .utf8) {
                FileHandle.standardError.write(data)
            }
            return 1
        }
        return report.status == "PASS" ? 0 : 1
    }
}
