import AppKit
import Foundation
import KioskCore
import SwiftUI

enum StatusKind: Equatable, Sendable {
    case neutral
    case connected
    case selectNeeded
    case verified
    case error
}

enum ApkBadgeState: Equatable {
    case checking
    case missing
    case verified(shortHash: String)
    case failed(String)

    var displayText: String {
        switch self {
        case .checking:
            return ""
        case .missing:
            return "APK missing"
        case .verified(let shortHash):
            return "DEX verified • \(shortHash)…"
        case .failed(let message):
            return "APK check failed: \(message)"
        }
    }

    var isError: Bool {
        switch self {
        case .missing, .failed:
            return true
        case .checking, .verified:
            return false
        }
    }
}

enum ActiveAlert: Identifiable, Equatable, Sendable {
    case result(title: String, message: String)
    case confirmRestore(serial: String)
    case confirmRemoteReset(serial: String, token: String)
    case confirmFactoryResetStep1(serial: String)
    case confirmFactoryResetStep2(serial: String)

    var id: String {
        switch self {
        case .result(let title, let message):
            return "result:\(title):\(message)"
        case .confirmRestore(let serial):
            return "confirmRestore:\(serial)"
        case .confirmRemoteReset(let serial, let token):
            return "confirmRemoteReset:\(serial):\(token)"
        case .confirmFactoryResetStep1(let serial):
            return "confirmFactoryResetStep1:\(serial)"
        case .confirmFactoryResetStep2(let serial):
            return "confirmFactoryResetStep2:\(serial)"
        }
    }
}

enum ActiveSheet: Identifiable, Sendable {
    case remoteIntro
    case remoteToken
    case remoteQRCode(token: String)

    var id: String {
        switch self {
        case .remoteIntro: return "remoteIntro"
        case .remoteToken: return "remoteToken"
        case .remoteQRCode(let token): return "remoteQRCode:\(token)"
        }
    }
}

struct OperationOutcome: Sendable {
    var status: (title: String, detail: String, kind: StatusKind)?
    var alert: ActiveAlert?
    var sheet: ActiveSheet?
    var logMessage: String?

    init(
        status: (title: String, detail: String, kind: StatusKind)? = nil,
        alert: ActiveAlert? = nil,
        sheet: ActiveSheet? = nil,
        logMessage: String? = nil
    ) {
        self.status = status
        self.alert = alert
        self.sheet = sheet
        self.logMessage = logMessage
    }
}

private enum ExclusiveWorkResult: Sendable {
    case refresh([DeviceRow])
    case operation(OperationOutcome)
}

private final class OrderedLogSink: @unchecked Sendable {
    let stream: AsyncStream<String>
    private let continuation: AsyncStream<String>.Continuation

    init() {
        var captured: AsyncStream<String>.Continuation!
        self.stream = AsyncStream { continuation in
            captured = continuation
        }
        self.continuation = captured
    }

    func append(_ line: String) {
        continuation.yield(line)
    }

    func finish() {
        continuation.finish()
    }
}

@MainActor
final class KioskViewModel: ObservableObject {
    @Published var devices: [DeviceRow] = []
    @Published var selectedSerial: String = ""
    @Published var statusTitle: String = "Checking..."
    @Published var statusDetail: String = ""
    @Published var statusKind: StatusKind = .neutral
    @Published var isBusy: Bool = false
    @Published var logLines: [String] = []
    @Published var isDarkMode: Bool = false
    @Published var isAccessibilityMode: Bool = false
    @Published var apkDisplayName: String = "Not configured"
    @Published var apkBadgeState: ApkBadgeState = .checking

    @Published var activeAlert: ActiveAlert?
    @Published var activeSheet: ActiveSheet?

    let resourcePaths: ResourcePaths
    let statePath: URL
    private let client: AdbClient

    init() {
        let env = ProcessInfo.processInfo.environment
        let resolved = BundleResources.resolveResourcePaths(environment: env)
        self.resourcePaths = resolved
        self.client = AdbClient(executable: resolved.adbPath)

        var stateURL = PackagePolicy.defaultStatePath()
        #if DEBUG
        if let testState = env["KIOSK_TEST_STATE_PATH"], !testState.isEmpty {
            stateURL = URL(fileURLWithPath: testState)
        }
        #endif
        self.statePath = stateURL

        if !resolved.apkPath.isEmpty {
            self.apkDisplayName = URL(fileURLWithPath: resolved.apkPath).lastPathComponent
        }

        inspectApkBanner()
        refreshDevices()
    }

    var readyDevices: [DeviceRow] {
        devices.filter { $0.state == "device" }
    }

    var logText: String {
        logLines.joined(separator: "\n")
    }

    func appendLog(_ message: String) {
        logLines.append(message)
    }

    func clearLog() {
        logLines.removeAll()
    }

    func copyLog() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(logText, forType: .string)
        appendLog("Log copied to clipboard.")
    }

    private func inspectApkBanner() {
        let path = resourcePaths.apkPath
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else {
            apkBadgeState = .missing
            return
        }
        Task.detached(priority: .utility) {
            do {
                let summary = try DexInspector.inspectApkDex(apkURL: URL(fileURLWithPath: path))
                let shortHash = String(summary.sha256.prefix(12))
                await MainActor.run {
                    self.apkBadgeState = .verified(shortHash: shortHash)
                }
            } catch {
                await MainActor.run {
                    self.apkBadgeState = .failed(error.localizedDescription)
                }
            }
        }
    }

    private func beginOperation() -> Bool {
        if isBusy {
            appendLog("An operation is already running. Wait for its result.")
            return false
        }
        isBusy = true
        return true
    }

    func refreshDevices() {
        let client = self.client
        runExclusiveOperation(
            work: { _ in
                let rows = try client.devices()
                return .refresh(rows)
            },
            onError: { error in
                self.devices = []
                self.selectedSerial = ""
                self.statusTitle = "ADB discovery failed"
                self.statusDetail = error.localizedDescription
                self.statusKind = .error
                self.appendLog("Refresh failed: \(error.localizedDescription)")
                self.activeAlert = .result(title: "Operation Failed", message: error.localizedDescription)
            }
        )
    }

    private func applyDeviceList(_ rows: [DeviceRow]) {
        devices = rows
        let ready = rows.filter { $0.state == "device" }.map(\.serial)
        if !ready.contains(selectedSerial) {
            selectedSerial = ready.count == 1 ? ready[0] : ""
        }
        let detail = rows.map { "\($0.serial): \($0.state)" }.joined(separator: "; ")
        if ready.count > 1 {
            statusTitle = "Select a tablet"
            statusKind = .selectNeeded
        } else if ready.count == 1 {
            statusTitle = "Tablet connected"
            statusKind = .connected
        } else {
            statusTitle = "No authorized tablet"
            statusKind = .neutral
        }
        statusDetail = detail.isEmpty ? "Connect USB and accept the debugging prompt." : detail
    }

    private func applyOutcome(_ outcome: OperationOutcome) {
        if let status = outcome.status {
            statusTitle = status.title
            statusDetail = status.detail
            statusKind = status.kind
        }
        if let alert = outcome.alert {
            activeAlert = alert
        }
        if let sheet = outcome.sheet {
            activeSheet = sheet
        }
        if let logMessage = outcome.logMessage, !logMessage.isEmpty {
            appendLog(logMessage)
        }
    }

    private func runExclusiveOperation(
        work: @escaping @Sendable (@escaping @Sendable (String) -> Void) throws -> ExclusiveWorkResult,
        onError: @escaping @MainActor (Error) -> Void
    ) {
        guard beginOperation() else { return }
        Task.detached(priority: .userInitiated) {
            let sink = OrderedLogSink()
            let consumer = Task { @MainActor in
                for await line in sink.stream {
                    self.appendLog(line)
                }
            }
            do {
                let result = try work { line in
                    sink.append(line)
                }
                sink.finish()
                await consumer.value
                await MainActor.run {
                    switch result {
                    case .refresh(let rows):
                        self.applyDeviceList(rows)
                    case .operation(let outcome):
                        self.applyOutcome(outcome)
                    }
                    self.isBusy = false
                }
            } catch {
                sink.finish()
                await consumer.value
                await MainActor.run {
                    onError(error)
                    self.isBusy = false
                }
            }
        }
    }

    private func runWithSelectedDevice(
        action: String,
        explicitSerial: String? = nil,
        operation: @escaping @Sendable (AdbDevice, @escaping @Sendable (String) -> Void) throws -> OperationOutcome
    ) {
        let serialArg: String?
        if let explicitSerial, !explicitSerial.isEmpty {
            serialArg = explicitSerial
        } else {
            serialArg = selectedSerial.isEmpty ? nil : selectedSerial
        }
        let client = self.client
        runExclusiveOperation(
            work: { log in
                let device = try client.select(serial: serialArg)
                log("\(action): selected tablet \(device.serial)")
                return .operation(try operation(device, log))
            },
            onError: { error in
                self.appendLog("\(action) failed: \(error.localizedDescription)")
                self.statusTitle = "\(action) failed"
                self.statusDetail = error.localizedDescription
                self.statusKind = .error
                self.activeAlert = .result(
                    title: "\(action) Failed",
                    message: "\(error.localizedDescription)\n\nDevice changes may be partial. Inspect before retrying."
                )
            }
        )
    }

    func setupKiosk() {
        let apkPath = resourcePaths.apkPath
        let statePath = self.statePath
        runWithSelectedDevice(action: "Setup") { device, log in
            try ProvisioningEngine.setup(device: device, apkPath: apkPath, statePath: statePath, log: log)
            return OperationOutcome(
                status: (title: "Setup verified", detail: device.serial, kind: .verified),
                alert: .result(
                    title: "Setup Complete",
                    message: "Owner, Home, required apps and active managed lock task verified on \(device.serial)."
                )
            )
        }
    }

    func verifyKiosk() {
        runWithSelectedDevice(action: "Verification") { device, _ in
            try ProvisioningEngine.verifySetup(on: device)
            return OperationOutcome(
                status: (title: "Setup verified", detail: device.serial, kind: .verified),
                alert: .result(
                    title: "Verification Passed",
                    message: "All kiosk invariants verified on \(device.serial)."
                ),
                logMessage: "Verification passed on \(device.serial)."
            )
        }
    }

    func exitKiosk() {
        runWithSelectedDevice(action: "Exit") { device, _ in
            try ProvisioningEngine.exitKiosk(on: device)
            return OperationOutcome(
                status: (title: "Kiosk exited", detail: device.serial, kind: .connected),
                alert: .result(
                    title: "Kiosk Exited",
                    message: "Lock task is inactive on \(device.serial). Device-owner policy remains installed."
                ),
                logMessage: "Lock task exit verified on \(device.serial). Device-owner policy remains installed."
            )
        }
    }

    func requestRestoreChanges() {
        guard !isBusy else { return }
        activeAlert = .confirmRestore(serial: selectedSerial)
    }

    func confirmRestoreChanges(serial: String) {
        let statePath = self.statePath
        runWithSelectedDevice(action: "Restore", explicitSerial: serial) { device, _ in
            let result = try ProvisioningEngine.restore(device: device, statePath: statePath)
            let count = result.changed.count
            return OperationOutcome(
                alert: .result(
                    title: "Setup Changes Restored",
                    message: "Restored \(count) setup change(s) on \(device.serial)."
                ),
                logMessage: "Restored \(count) setup change(s) on \(device.serial)."
            )
        }
    }

    func beginRemoteManagement() {
        guard !isBusy else { return }
        guard !selectedSerial.isEmpty else {
            activeAlert = .result(
                title: "Select Tablet",
                message: "Select the target serial before enrollment."
            )
            return
        }
        activeSheet = .remoteIntro
    }

    func openEnterpriseConsole() {
        appendLog("=== REMOTE MANAGEMENT SETUP ===")
        appendLog("Opening Google Android Enterprise console...")
        if let url = URL(string: KioskConstants.remoteConsoleURL) {
            NSWorkspace.shared.open(url)
        }
    }

    func advanceToTokenEntry() {
        activeSheet = .remoteToken
    }

    func submitRemoteToken(_ rawToken: String) {
        let trimmed = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            activeAlert = .result(
                title: "Token Required",
                message: "Paste a valid enrollment token before continuing."
            )
            return
        }
        appendLog("Enrollment token received.")
        activeSheet = nil
        activeAlert = .confirmRemoteReset(serial: selectedSerial, token: trimmed)
    }

    func confirmRemoteResetAndShowQR(serial: String, token: String) {
        runWithSelectedDevice(action: "Enrollment reset", explicitSerial: serial) { device, _ in
            try ProvisioningEngine.factoryReset(on: device)
            return OperationOutcome(
                sheet: .remoteQRCode(token: token),
                logMessage: "Reset request accepted on \(device.serial); completion is unconfirmed."
            )
        }
    }

    func requestFactoryReset() {
        guard !isBusy else { return }
        guard !selectedSerial.isEmpty else {
            activeAlert = .result(
                title: "Select Tablet",
                message: "Select and verify the target serial before requesting a reset."
            )
            return
        }
        activeAlert = .confirmFactoryResetStep1(serial: selectedSerial)
    }

    func confirmFactoryResetStep1(serial: String) {
        // Present the second confirmation after the first alert finishes dismissing.
        // A single `.alert(item:)` cannot swap cases in the same turn as dismissal.
        DispatchQueue.main.async {
            self.activeAlert = .confirmFactoryResetStep2(serial: serial)
        }
    }

    func confirmFactoryResetFinal(serial: String) {
        runWithSelectedDevice(action: "Reset", explicitSerial: serial) { device, _ in
            try ProvisioningEngine.factoryReset(on: device)
            return OperationOutcome(
                alert: .result(
                    title: "Reset Requested",
                    message: "Request accepted on \(device.serial). Verify completion on the tablet."
                ),
                logMessage: "Reset request accepted on \(device.serial); completion is unconfirmed."
            )
        }
    }

    func toggleDarkMode() {
        isDarkMode.toggle()
        appendLog("Dark mode \(isDarkMode ? "on" : "off")")
    }

    func toggleAccessibilityMode() {
        isAccessibilityMode.toggle()
        appendLog("Accessibility mode \(isAccessibilityMode ? "on" : "off") — larger text + high contrast")
    }

    func toggleFullscreen() {
        if let window = NSApp.keyWindow ?? NSApp.windows.first {
            let wasFullscreen = window.styleMask.contains(.fullScreen)
            window.toggleFullScreen(nil)
            appendLog(wasFullscreen ? "Fullscreen exited" : "Fullscreen toggled")
        }
    }
}
