import Foundation

public struct DeviceRow: Equatable, Hashable, Sendable, Identifiable {
    public var id: String { serial }
    public let serial: String
    public let state: String
    public let detail: String

    public init(serial: String, state: String, detail: String = "") {
        self.serial = serial
        self.state = state
        self.detail = detail
    }

    public var modelSummary: String {
        if let match = RegexHelper.firstMatch(#"\bmodel:([^\s]+)"#, in: detail), match.count > 1 {
            return match[1].replacingOccurrences(of: "_", with: " ")
        }
        return ""
    }

    public var displayLabel: String {
        let model = modelSummary
        if model.isEmpty {
            return serial
        }
        return "\(serial) (\(model))"
    }
}

public enum AdbDeviceParser {
    public static func parseDevices(_ output: String) throws -> [DeviceRow] {
        var rows: [DeviceRow] = []
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty
                || line.hasPrefix("List of devices attached")
                || line.hasPrefix("* daemon")
                || line.hasPrefix("adb server") {
                continue
            }
            let parts = line.split(maxSplits: 2, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
            guard parts.count >= 2, !parts[0].hasPrefix("-") else {
                throw ProvisioningError("Unrecognized ADB device list; refresh the connection.")
            }
            let serial = String(parts[0])
            let state = String(parts[1])
            let detail = parts.count > 2 ? String(parts[2]) : ""
            rows.append(DeviceRow(serial: serial, state: state, detail: detail))
        }
        let uniqueSerials = Set(rows.map(\.serial))
        if uniqueSerials.count != rows.count {
            throw ProvisioningError("Duplicate ADB serials; cannot safely select a tablet.")
        }
        return rows
    }

    public static func selectDevice(_ rows: [DeviceRow], serial: String? = nil) throws -> String {
        if let serial, !serial.isEmpty {
            let matches = rows.filter { $0.serial == serial }
            guard matches.count == 1, matches[0].state == "device" else {
                throw ProvisioningError("Selected tablet \(serial) is missing, offline or unauthorized.")
            }
            return serial
        }
        let ready = rows.filter { $0.state == "device" }
        guard !ready.isEmpty else {
            throw ProvisioningError("No authorized tablet. Connect USB and accept its debugging prompt.")
        }
        guard ready.count == 1 else {
            throw ProvisioningError("Multiple authorized tablets. Select an explicit serial first.")
        }
        return ready[0].serial
    }
}

public struct AdbClient: Sendable {
    public let executable: String
    public let runner: CommandRunning

    public init(executable: String, runner: CommandRunning = SystemProcessRunner()) {
        self.executable = executable
        self.runner = runner
    }

    public func devices() throws -> [DeviceRow] {
        let result = runner.run(executable: executable, arguments: ["devices", "-l"], timeout: 30)
        if result.exitCode != 0 {
            let detail = (result.stderr.isEmpty ? result.stdout : result.stderr)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw ProvisioningError("ADB device discovery failed: \(detail)")
        }
        return try AdbDeviceParser.parseDevices(result.stdout)
    }

    public func select(serial: String? = nil) throws -> AdbDevice {
        let selected = try AdbDeviceParser.selectDevice(devices(), serial: serial)
        return AdbDevice(client: self, serial: selected)
    }
}

public struct AdbDevice: Sendable {
    public let client: AdbClient
    public let serial: String

    private static let errorLinePattern = #"^\s*(?:error:|failure\b|exception\b|java\.[\w.]*Exception)"#

    public init(client: AdbClient, serial: String) {
        self.client = client
        self.serial = serial
    }

    public func runRaw(_ arguments: [String], timeout: TimeInterval = 30) -> CommandResult {
        client.runner.run(
            executable: client.executable,
            arguments: ["-s", serial] + arguments,
            timeout: timeout
        )
    }

    @discardableResult
    public func run(_ arguments: [String], timeout: TimeInterval = 30) throws -> CommandResult {
        let result = runRaw(arguments, timeout: timeout)
        let combined = result.stdout + "\n" + result.stderr
        let hasErrorText = RegexHelper.contains(
            Self.errorLinePattern,
            in: combined,
            options: [.caseInsensitive, .anchorsMatchLines]
        )
        if result.exitCode != 0 || hasErrorText {
            var detail = (result.stderr.isEmpty ? result.stdout : result.stderr)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if detail.isEmpty {
                detail = "exit code \(result.exitCode)"
            }
            if combined.contains("INSTALL_FAILED_UPDATE_INCOMPATIBLE") {
                detail = "Signing mismatch. Follow SIGNING.md migration; no uninstall was attempted."
            }
            let summary = arguments.prefix(4).joined(separator: " ")
            throw ProvisioningError("\(serial): \(summary): \(detail)")
        }
        return result
    }

    public func output(_ arguments: [String], timeout: TimeInterval = 30) throws -> String {
        return try run(arguments, timeout: timeout).stdout
    }

    public func requirePrimaryUser() throws {
        let user = try output(["shell", "am", "get-current-user"]).trimmingCharacters(in: .whitespacesAndNewlines)
        if user != "0" {
            throw ProvisioningError("Setup supports only foreground Android user 0.")
        }
    }
}
