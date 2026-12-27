import Foundation

public struct PolicyResult: Equatable, Sendable {
    public let changed: [String]
    public let failures: [String]

    public init(changed: [String] = [], failures: [String] = []) {
        self.changed = changed
        self.failures = failures
    }
}

public enum PackagePolicy {
    public static let stateVersion = KioskConstants.stateVersion
    public static let requiredPackages = KioskConstants.requiredPackages
    public static let reviewedOptionalPackages = KioskConstants.reviewedOptionalPackages

    private static let packagePattern = #"^[A-Za-z0-9_]+(?:\.[A-Za-z0-9_]+)+$"#
    private static let componentPattern = #"([A-Za-z0-9_]+(?:\.[A-Za-z0-9_]+)+)/[A-Za-z0-9_.$]+"#

    public static func defaultStatePath(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        return homeDirectory
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent(KioskConstants.stateDirectoryName, isDirectory: true)
            .appendingPathComponent(KioskConstants.stateFilename, isDirectory: false)
    }

    public static func launcherPackages(from output: String) -> Set<String> {
        var packages = Set<String>()
        for line in output.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let lastToken = trimmed.split(whereSeparator: \.isWhitespace).last else {
                continue
            }
            let package = String(lastToken.split(separator: "/", maxSplits: 1)[0])
            if RegexHelper.fullMatch(packagePattern, in: package) != nil {
                packages.insert(package)
            }
        }
        return packages
    }

    public static func componentPackages(from output: String) -> Set<String> {
        var packages = Set<String>()
        for match in RegexHelper.allMatches(componentPattern, in: output) where match.count > 1 {
            packages.insert(match[1])
        }
        return packages
    }

    private static func readDisabledPackages(
        adbRunner: ([String]) -> CommandResult
    ) throws -> Set<String> {
        let result = adbRunner(["shell", "pm", "list", "packages", "-d", "--user", "0"])
        if result.exitCode != 0 {
            let detail = (result.stderr.isEmpty ? result.stdout : result.stderr)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw PackagePolicyError(
                "Could not read disabled package state: \(detail.isEmpty ? "unknown ADB error" : detail)"
            )
        }
        var disabled = Set<String>()
        for rawLine in result.stdout.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            guard line.hasPrefix("package:") else { continue }
            let name = String(line.dropFirst("package:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if RegexHelper.fullMatch(packagePattern, in: name) != nil {
                disabled.insert(name)
            }
        }
        return disabled
    }

    public static func applyPackagePolicy(
        adbRunner: ([String]) -> CommandResult,
        statePath: URL,
        deviceID: String,
        discoveredLauncherPackages: Set<String>,
        protectedPackages: Set<String> = [],
        reviewedOptionalPackages: Set<String> = PackagePolicy.reviewedOptionalPackages
    ) throws -> PolicyResult {
        var state = try PackageStateStore.load(from: statePath)
        var recorded = try PackageStateStore.devicePackages(in: &state, deviceID: deviceID, create: true)
        var disabled = try readDisabledPackages(adbRunner: adbRunner)

        let protected = protectedPackages.union(requiredPackages)
        let candidates = discoveredLauncherPackages
            .intersection(reviewedOptionalPackages)
            .subtracting(protected)
            .sorted()

        var changed: [String] = []
        var failures: [String] = []

        for package in candidates {
            if disabled.contains(package) {
                continue
            }

            if recorded[package] == nil {
                recorded[package] = "enabled"
                PackageStateStore.setDevicePackages(&state, deviceID: deviceID, packages: recorded)
                try PackageStateStore.save(state, to: statePath)
            }

            _ = adbRunner(["shell", "pm", "disable-user", "--user", "0", package])
            do {
                disabled = try readDisabledPackages(adbRunner: adbRunner)
            } catch {
                failures.append(package)
                continue
            }

            if disabled.contains(package) {
                changed.append(package)
            } else {
                failures.append(package)
                recorded.removeValue(forKey: package)
                PackageStateStore.setDevicePackages(&state, deviceID: deviceID, packages: recorded)
                PackageStateStore.removeEmptyDevice(&state, deviceID: deviceID)
                try PackageStateStore.save(state, to: statePath)
            }
        }

        return PolicyResult(changed: changed, failures: failures)
    }

    public static func restorePackagePolicy(
        adbRunner: ([String]) -> CommandResult,
        statePath: URL,
        deviceID: String
    ) throws -> PolicyResult {
        var state = try PackageStateStore.load(from: statePath)
        var recorded = try PackageStateStore.devicePackages(in: &state, deviceID: deviceID, create: false)
        if recorded.isEmpty {
            return PolicyResult()
        }

        var disabled = try readDisabledPackages(adbRunner: adbRunner)
        var changed: [String] = []
        var failures: [String] = []
        var stateChanged = false

        for (package, originalState) in recorded.sorted(by: { $0.key < $1.key }) {
            if originalState != "enabled" {
                throw PackagePolicyError("Unsupported original state for \(package): \(originalState)")
            }
            if !disabled.contains(package) {
                recorded.removeValue(forKey: package)
                stateChanged = true
                continue
            }

            _ = adbRunner(["shell", "pm", "enable", "--user", "0", package])
            do {
                disabled = try readDisabledPackages(adbRunner: adbRunner)
            } catch {
                failures.append(package)
                continue
            }

            if !disabled.contains(package) {
                changed.append(package)
                recorded.removeValue(forKey: package)
                stateChanged = true
            } else {
                failures.append(package)
            }
        }

        if stateChanged {
            PackageStateStore.setDevicePackages(&state, deviceID: deviceID, packages: recorded)
            PackageStateStore.removeEmptyDevice(&state, deviceID: deviceID)
            try PackageStateStore.save(state, to: statePath)
        }

        return PolicyResult(changed: changed, failures: failures)
    }
}

public enum PackageStateStore {
    public struct DeviceRecord: Codable, Equatable, Sendable {
        public var packages: [String: String]

        public init(packages: [String: String] = [:]) {
            self.packages = packages
        }
    }

    public struct StateFile: Codable, Equatable, Sendable {
        public var version: Int
        public var devices: [String: DeviceRecord]

        public init(version: Int = PackagePolicy.stateVersion, devices: [String: DeviceRecord] = [:]) {
            self.version = version
            self.devices = devices
        }
    }

    public static func load(from path: URL) throws -> StateFile {
        guard FileManager.default.fileExists(atPath: path.path) else {
            return StateFile()
        }
        let data: Data
        do {
            data = try Data(contentsOf: path)
        } catch {
            throw PackagePolicyError("Could not read package state: \(error.localizedDescription)")
        }

        let state: StateFile
        do {
            state = try JSONDecoder().decode(StateFile.self, from: data)
        } catch {
            throw PackagePolicyError("Could not read package state: \(error.localizedDescription)")
        }
        guard state.version == PackagePolicy.stateVersion else {
            throw PackagePolicyError("Package state has an unsupported format")
        }
        return state
    }

    public static func save(_ state: StateFile, to path: URL) throws {
        let dir = path.deletingLastPathComponent()
        let tempURL = dir.appendingPathComponent(".tmp-\(UUID().uuidString).json")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            var data = try encoder.encode(state)
            data.append(0x0A) // trailing newline matching Python json.dump + "\n"
            try data.write(to: tempURL, options: [.atomic])
            if FileManager.default.fileExists(atPath: path.path) {
                _ = try FileManager.default.replaceItemAt(path, withItemAt: tempURL)
            } else {
                try FileManager.default.moveItem(at: tempURL, to: path)
            }
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw PackagePolicyError("Could not save package state: \(error.localizedDescription)")
        }
    }

    static func devicePackages(
        in state: inout StateFile,
        deviceID: String,
        create: Bool
    ) throws -> [String: String] {
        if deviceID.isEmpty || deviceID == "unknown" || deviceID == "null" {
            throw PackagePolicyError("A stable device serial is required for package changes")
        }
        if let existing = state.devices[deviceID] {
            return existing.packages
        }
        if create {
            state.devices[deviceID] = DeviceRecord(packages: [:])
        }
        return [:]
    }

    static func setDevicePackages(
        _ state: inout StateFile,
        deviceID: String,
        packages: [String: String]
    ) {
        state.devices[deviceID] = DeviceRecord(packages: packages)
    }

    static func removeEmptyDevice(_ state: inout StateFile, deviceID: String) {
        if let record = state.devices[deviceID], record.packages.isEmpty {
            state.devices.removeValue(forKey: deviceID)
        }
    }
}
