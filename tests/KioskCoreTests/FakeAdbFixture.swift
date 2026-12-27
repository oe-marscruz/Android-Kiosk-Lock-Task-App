import Foundation
@testable import KioskCore

final class FakeTabletState {
    var owner: String?
    var home: String = "com.vendor.home/.Home"
    var disabled: Set<String> = []
    var locked: Bool = false
    var startLocked: Bool = true
    var policyPackages: Set<String> = KioskConstants.lockPackages
    var features: Int = 0
    var user: String = "0"
    var packageUser: String = "installed=true hidden=false suspended=false enabled=0"
    var installResult: CommandResult = CommandResult(stdout: "Success\n", stderr: "", exitCode: 0)
    var setOwner: Bool = true
    var setHome: Bool = true
    var failContaining: String?
    var useAndroid16Policy: Bool = false
    var omitFeaturesInActivities: Bool = false

    func policyDump() -> String {
        var text = "Current Device Policy Manager state:\n"
        if let owner {
            text += "  Device Owner:\n    admin=ComponentInfo{\(owner)}\n    User ID: 0\n"
        }
        if useAndroid16Policy {
            let pkgs = policyPackages.sorted().joined(separator: ", ")
            text += """
              Local Policies:
                User 0:
                  DefaultPolicyKey lockTask
                    Per-admin Policy:
                      EnforcingAdmin { mPackageName= \(KioskConstants.packageName) }
                        LockTaskPolicy {mPackages= \(pkgs); mFlags= \(features) }
                    Resolved Policy (TopPriority):
                      LockTaskPolicy {mPackages= \(pkgs); mFlags= \(features) }

            """
        }
        return text
    }

    func activitiesDump() -> String {
        let state = locked ? "LOCKED" : "NONE"
        let pkgs = policyPackages.sorted().joined(separator: ", ")
        var text = """
        topResumedActivity=ActivityRecord{fff u0 \(KioskConstants.homeActivity) t1}
          mLockTaskModeState=\(state)
          mLockTaskModeTasks=
            #0 Task{a A=10000:\(KioskConstants.packageName) U=0}
          mLockTaskPackages (userId:packages)=
            u0:[\(pkgs)]

        """
        if !omitFeaturesInActivities {
            text += "  mLockTaskFeatures (userId:flags)=\n    u0:\(features)\n"
        }
        return text
    }

    func restrictionsDump() -> String {
        let list = KioskConstants.requiredRestrictions.sorted().map { "      \($0)\n" }.joined()
        return "Users:\n  UserInfo{0:Owner:c13}\n    Effective restrictions:\n" + list
    }
}

final class FakeAdbFixture: CommandRunning, @unchecked Sendable {
    private let lock = NSLock()
    var rowsOutput: String
    var tablets: [String: FakeTabletState]
    var calls: [[String]] = []
    var customHandler: (([String], TimeInterval) -> CommandResult?)?

    init(serials: [String] = ["TABLET-1"]) {
        var map: [String: FakeTabletState] = [:]
        var lines = ["List of devices attached"]
        for serial in serials {
            map[serial] = FakeTabletState()
            lines.append("\(serial) device model:Synthetic")
        }
        self.tablets = map
        self.rowsOutput = lines.joined(separator: "\n") + "\n"
    }

    var primary: FakeTabletState {
        get {
            lock.lock()
            defer { lock.unlock() }
            return tablets["TABLET-1"]!
        }
    }

    func recordedCalls() -> [[String]] {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }

    func clearCalls() {
        lock.lock()
        calls.removeAll()
        lock.unlock()
    }

    func run(executable: String, arguments: [String], timeout: TimeInterval = 30) -> CommandResult {
        lock.lock()
        defer { lock.unlock() }
        let fullCall = [executable] + arguments
        calls.append(fullCall)

        if let customHandler, let custom = customHandler(fullCall, timeout) {
            return custom
        }

        if arguments == ["devices", "-l"] {
            return CommandResult(stdout: rowsOutput, stderr: "", exitCode: 0)
        }
        guard arguments.count >= 3, arguments[0] == "-s", let tablet = tablets[arguments[1]] else {
            return CommandResult(stdout: "", stderr: "Unbound/wrong device command: \(fullCall)", exitCode: 1)
        }
        let command = Array(arguments.dropFirst(2))
        let joined = command.joined(separator: " ")

        if let fail = tablet.failContaining, joined.contains(fail) {
            return CommandResult(stdout: "", stderr: "synthetic failure", exitCode: 1)
        }
        if command == ["shell", "am", "get-current-user"] {
            return CommandResult(stdout: tablet.user, stderr: "", exitCode: 0)
        }
        if command == ["shell", "dumpsys", "device_policy"] {
            return CommandResult(stdout: tablet.policyDump(), stderr: "", exitCode: 0)
        }
        if command == ["shell", "dumpsys", "user"] {
            return CommandResult(stdout: tablet.restrictionsDump(), stderr: "", exitCode: 0)
        }
        if command.count >= 2 && command[0] == "install" && command[1] == "-r" {
            return tablet.installResult
        }
        if command.prefix(3) == ["shell", "dpm", "set-device-owner"] {
            if tablet.setOwner {
                tablet.owner = KioskConstants.adminReceiver
            }
            return CommandResult(stdout: "Success", stderr: "", exitCode: 0)
        }
        if command.prefix(3) == ["shell", "dumpsys", "package"] {
            let pkg = command.last ?? ""
            return CommandResult(stdout: "Package [\(pkg)]\n User 0: \(tablet.packageUser)\n", stderr: "", exitCode: 0)
        }
        if command.contains("query-activities") {
            return CommandResult(stdout: "com.google.android.youtube/.HomeActivity\ncom.vendor.unknown/.Home\n", stderr: "", exitCode: 0)
        }
        if command.prefix(3) == ["shell", "settings", "get"] {
            return CommandResult(stdout: "null", stderr: "", exitCode: 0)
        }
        if command == ["shell", "pm", "list", "packages", "-d", "--user", "0"] {
            let body = tablet.disabled.sorted().map { "package:\($0)\n" }.joined()
            return CommandResult(stdout: body, stderr: "", exitCode: 0)
        }
        if command.prefix(3) == ["shell", "pm", "disable-user"] {
            if let pkg = command.last { tablet.disabled.insert(pkg) }
            return CommandResult(stdout: "", stderr: "", exitCode: 0)
        }
        if command.prefix(3) == ["shell", "pm", "enable"] {
            if let pkg = command.last { tablet.disabled.remove(pkg) }
            return CommandResult(stdout: "", stderr: "", exitCode: 0)
        }
        if command.prefix(4) == ["shell", "cmd", "package", "set-home-activity"] {
            if tablet.setHome, let home = command.last { tablet.home = home }
            return CommandResult(stdout: "Success", stderr: "", exitCode: 0)
        }
        if command.contains("resolve-activity") {
            return CommandResult(stdout: tablet.home, stderr: "", exitCode: 0)
        }
        if command.prefix(3) == ["shell", "am", "start"] {
            tablet.locked = tablet.startLocked
            return CommandResult(stdout: "Status: ok\n", stderr: "", exitCode: 0)
        }
        if command == ["shell", "dumpsys", "activity", "activities"] {
            return CommandResult(stdout: tablet.activitiesDump(), stderr: "", exitCode: 0)
        }
        if command.prefix(3) == ["shell", "am", "force-stop"] {
            tablet.locked = false
            return CommandResult(stdout: "", stderr: "", exitCode: 0)
        }
        if command == ["shell", "recovery", "--wipe_data"] {
            return CommandResult(stdout: "", stderr: "", exitCode: 0)
        }
        return CommandResult(stdout: "", stderr: "Unexpected command: \(fullCall)", exitCode: 1)
    }
}

enum SyntheticArchiveBuilder {
    private static func appendU16LE(_ data: inout Data, _ value: UInt16) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
    }

    private static func appendU32LE(_ data: inout Data, _ value: UInt32) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }

    private static func encodeULEB128(_ value: Int) -> Data {
        var v = value
        var out = Data()
        repeat {
            var byte = UInt8(v & 0x7F)
            v >>= 7
            if v != 0 { byte |= 0x80 }
            out.append(byte)
        } while v != 0
        return out
    }

    static func buildMinimalDex(descriptors: [String]) -> Data {
        let sorted = descriptors.sorted()
        let count = sorted.count
        let headerSize = 112
        let stringIDsOff = headerSize
        let typeIDsOff = stringIDsOff + count * 4
        let classDefsOff = typeIDsOff + count * 4
        let dataOff = classDefsOff + count * 32

        var stringOffsets: [Int] = []
        var stringPool = Data()
        for desc in sorted {
            stringOffsets.append(dataOff + stringPool.count)
            stringPool.append(encodeULEB128(desc.utf8.count))
            stringPool.append(Data(desc.utf8))
            stringPool.append(0)
        }

        let totalSize = dataOff + stringPool.count
        var dex = Data()
        dex.reserveCapacity(totalSize)
        dex.append(Data("dex\n035\0".utf8)) // 0..8
        appendU32LE(&dex, 0) // checksum placeholder 8..12
        dex.append(Data(repeating: 0, count: 20)) // signature placeholder 12..32
        appendU32LE(&dex, UInt32(totalSize)) // file_size 32..36
        appendU32LE(&dex, UInt32(headerSize)) // header_size 36..40
        appendU32LE(&dex, 0x1234_5678) // endian_tag 40..44
        appendU32LE(&dex, 0) // link_size 44..48
        appendU32LE(&dex, 0) // link_off 48..52
        appendU32LE(&dex, 0) // map_off 52..56
        appendU32LE(&dex, UInt32(count)) // string_ids_size 56..60
        appendU32LE(&dex, UInt32(stringIDsOff)) // string_ids_off 60..64
        appendU32LE(&dex, UInt32(count)) // type_ids_size 64..68
        appendU32LE(&dex, UInt32(typeIDsOff)) // type_ids_off 68..72
        appendU32LE(&dex, 0) // proto_ids_size 72..76
        appendU32LE(&dex, 0) // proto_ids_off 76..80
        appendU32LE(&dex, 0) // field_ids_size 80..84
        appendU32LE(&dex, 0) // field_ids_off 84..88
        appendU32LE(&dex, 0) // method_ids_size 88..92
        appendU32LE(&dex, 0) // method_ids_off 92..96
        appendU32LE(&dex, UInt32(count)) // class_defs_size 96..100
        appendU32LE(&dex, UInt32(classDefsOff)) // class_defs_off 100..104
        appendU32LE(&dex, UInt32(stringPool.count)) // data_size 104..108
        appendU32LE(&dex, UInt32(dataOff)) // data_off 108..112

        for off in stringOffsets {
            appendU32LE(&dex, UInt32(off))
        }
        for i in 0..<count {
            appendU32LE(&dex, UInt32(i))
        }
        for i in 0..<count {
            appendU32LE(&dex, UInt32(i)) // class_idx
            appendU32LE(&dex, 1) // access_flags
            appendU32LE(&dex, 0xFFFF_FFFF) // superclass_idx
            appendU32LE(&dex, 0) // interfaces_off
            appendU32LE(&dex, 0xFFFF_FFFF) // source_file_idx
            appendU32LE(&dex, 0) // annotations_off
            appendU32LE(&dex, 0) // class_data_off
            appendU32LE(&dex, 0) // static_values_off
        }
        dex.append(stringPool)
        return dex
    }

    static func buildStoredZip(files: [(name: String, data: Data)]) -> Data {
        var output = Data()
        var centralDir = Data()

        for file in files {
            let nameData = Data(file.name.utf8)
            let crc = ZipArchiveReader.crc32(file.data)
            let localOffset = UInt32(output.count)

            appendU32LE(&output, 0x0403_4b50)
            appendU16LE(&output, 20)
            appendU16LE(&output, 0)
            appendU16LE(&output, 0) // stored
            appendU16LE(&output, 0)
            appendU16LE(&output, 0)
            appendU32LE(&output, crc)
            appendU32LE(&output, UInt32(file.data.count))
            appendU32LE(&output, UInt32(file.data.count))
            appendU16LE(&output, UInt16(nameData.count))
            appendU16LE(&output, 0)
            output.append(nameData)
            output.append(file.data)

            appendU32LE(&centralDir, 0x0201_4b50)
            appendU16LE(&centralDir, 20)
            appendU16LE(&centralDir, 20)
            appendU16LE(&centralDir, 0)
            appendU16LE(&centralDir, 0) // stored
            appendU16LE(&centralDir, 0)
            appendU16LE(&centralDir, 0)
            appendU32LE(&centralDir, crc)
            appendU32LE(&centralDir, UInt32(file.data.count))
            appendU32LE(&centralDir, UInt32(file.data.count))
            appendU16LE(&centralDir, UInt16(nameData.count))
            appendU16LE(&centralDir, 0)
            appendU16LE(&centralDir, 0)
            appendU16LE(&centralDir, 0)
            appendU16LE(&centralDir, 0)
            appendU32LE(&centralDir, 0)
            appendU32LE(&centralDir, localOffset)
            centralDir.append(nameData)
        }

        let cdOffset = UInt32(output.count)
        output.append(centralDir)
        appendU32LE(&output, 0x0605_4b50)
        appendU16LE(&output, 0)
        appendU16LE(&output, 0)
        appendU16LE(&output, UInt16(files.count))
        appendU16LE(&output, UInt16(files.count))
        appendU32LE(&output, UInt32(centralDir.count))
        appendU32LE(&output, cdOffset)
        appendU16LE(&output, 0)
        return output
    }
}
