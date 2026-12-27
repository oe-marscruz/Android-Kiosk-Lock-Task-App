import Foundation

public struct CommandResult: Equatable, Sendable {
    public let stdout: String
    public let stderr: String
    public let exitCode: Int32
    public let timedOut: Bool

    public init(stdout: String, stderr: String, exitCode: Int32, timedOut: Bool = false) {
        self.stdout = stdout
        self.stderr = stderr
        self.exitCode = exitCode
        self.timedOut = timedOut
    }
}

public protocol CommandRunning: Sendable {
    func run(executable: String, arguments: [String], timeout: TimeInterval) -> CommandResult
}

private final class DataAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = Data()

    func append(_ data: Data) {
        lock.lock()
        storage.append(data)
        lock.unlock()
    }

    func set(_ data: Data) {
        lock.lock()
        storage = data
        lock.unlock()
    }

    func get() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

/// Runs external executables directly via `Foundation.Process` (never through a shell).
/// Drains stdout and stderr pipes concurrently BEFORE waiting on exit to prevent
/// 64 KB pipe buffer deadlocks on large `dumpsys` outputs.
public struct SystemProcessRunner: CommandRunning {
    public init() {}

    private static let ioQueue = DispatchQueue(
        label: "edu.ucdenver.kiosk.pipe-drain",
        qos: .userInitiated,
        attributes: .concurrent
    )

    public func run(executable: String, arguments: [String], timeout: TimeInterval = 30) -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.standardInput = FileHandle.nullDevice

        let stdoutStore = DataAccumulator()
        let stderrStore = DataAccumulator()
        let drainGroup = DispatchGroup()
        let exitSemaphore = DispatchSemaphore(value: 0)

        process.terminationHandler = { _ in
            exitSemaphore.signal()
        }

        do {
            try process.run()
        } catch {
            return CommandResult(stdout: "", stderr: error.localizedDescription, exitCode: 1, timedOut: false)
        }

        drainGroup.enter()
        Self.ioQueue.async {
            Self.drain(handle: stdoutPipe.fileHandleForReading, into: stdoutStore)
            drainGroup.leave()
        }

        drainGroup.enter()
        Self.ioQueue.async {
            Self.drain(handle: stderrPipe.fileHandleForReading, into: stderrStore)
            drainGroup.leave()
        }

        let waitResult = exitSemaphore.wait(timeout: .now() + timeout)
        if waitResult == .timedOut {
            if process.isRunning {
                process.terminate()
                let pid = process.processIdentifier
                let graceDeadline = Date().addingTimeInterval(1.0)
                while process.isRunning && Date() < graceDeadline {
                    Thread.sleep(forTimeInterval: 0.05)
                }
                if process.isRunning && pid > 0 {
                    kill(pid, SIGKILL)
                }
            }
            Self.closeReadHandles(stdoutPipe: stdoutPipe, stderrPipe: stderrPipe)
            _ = drainGroup.wait(timeout: .now() + 0.5)
            return CommandResult(
                stdout: "",
                stderr: "Command timed out; device state is unconfirmed.",
                exitCode: 1,
                timedOut: true
            )
        }

        // Bound the post-exit drain so a grandchild that inherited pipe FDs
        // (for example `adb fork-server server` on cold startup) cannot stall
        // a completed command until the original timeout.
        if drainGroup.wait(timeout: .now() + 0.25) == .timedOut {
            Self.closeReadHandles(stdoutPipe: stdoutPipe, stderrPipe: stderrPipe)
            _ = drainGroup.wait(timeout: .now() + 0.25)
        }

        let stdoutText = String(decoding: stdoutStore.get(), as: UTF8.self)
        let stderrText = String(decoding: stderrStore.get(), as: UTF8.self)
        return CommandResult(
            stdout: stdoutText,
            stderr: stderrText,
            exitCode: process.terminationStatus,
            timedOut: false
        )
    }

    private static func drain(handle: FileHandle, into store: DataAccumulator) {
        while true {
            let chunk = handle.availableData
            if chunk.isEmpty {
                break
            }
            store.append(chunk)
        }
    }

    private static func closeReadHandles(stdoutPipe: Pipe, stderrPipe: Pipe) {
        try? stdoutPipe.fileHandleForReading.close()
        try? stderrPipe.fileHandleForReading.close()
    }
}
