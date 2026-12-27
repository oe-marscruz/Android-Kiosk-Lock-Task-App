import CryptoKit
import Foundation

public struct ManifestComponent: Equatable, Sendable {
    public let tag: String
    public let name: String
    public let isHome: Bool

    public init(tag: String, name: String, isHome: Bool) {
        self.tag = tag
        self.name = name
        self.isHome = isHome
    }
}

public struct ApkInspectionSummary: Equatable, Sendable {
    public let sha256: String
    public let dexFiles: [String]
    public let classCount: Int
    public let hasLauncherActivity: Bool
    public let hasDeviceAdminReceiver: Bool

    public init(
        sha256: String,
        dexFiles: [String],
        classCount: Int,
        hasLauncherActivity: Bool,
        hasDeviceAdminReceiver: Bool
    ) {
        self.sha256 = sha256
        self.dexFiles = dexFiles
        self.classCount = classCount
        self.hasLauncherActivity = hasLauncherActivity
        self.hasDeviceAdminReceiver = hasDeviceAdminReceiver
    }
}

/// Swift port of `tools/check_apk_components.py`.
/// Uses safe byte-shift little-endian reads exclusively (no unaligned pointer loads).
public enum DexInspector {
    public static func sha256Hex(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func resolveName(package: String, name: String) -> String {
        if name.hasPrefix(".") {
            return package + name
        }
        if !name.contains(".") {
            return package + "." + name
        }
        return name
    }

    public static func dexClasses(from data: Data) throws -> Set<String> {
        let bytes = [UInt8](data)
        let magic: [UInt8] = [0x64, 0x65, 0x78, 0x0A] // "dex\n"
        guard bytes.count >= 112, Array(bytes[0..<4]) == magic else {
            throw ApkInspectionError("Invalid DEX header")
        }

        func u32(_ offset: Int) throws -> Int {
            guard offset >= 0, offset + 4 <= bytes.count else {
                throw ApkInspectionError("DEX offset outside file")
            }
            return Int(ZipArchiveReader.readUInt32LE(bytes, at: offset))
        }

        let stringsCount = try u32(56)
        let stringsOff = try u32(60)
        let typesCount = try u32(64)
        let typesOff = try u32(68)
        let classesCount = try u32(96)
        let classesOff = try u32(100)

        var result = Set<String>()
        for i in 0..<classesCount {
            let typeIdx = try u32(classesOff + i * 32)
            guard typeIdx < typesCount else {
                throw ApkInspectionError("Invalid class type index")
            }
            let stringIdx = try u32(typesOff + typeIdx * 4)
            guard stringIdx < stringsCount else {
                throw ApkInspectionError("Invalid descriptor index")
            }
            var offset = try u32(stringsOff + stringIdx * 4)

            // Skip ULEB128 UTF-16 length prefix (max 5 bytes).
            var finishedLength = false
            for _ in 0..<5 {
                guard offset < bytes.count else {
                    throw ApkInspectionError("Truncated descriptor")
                }
                let byte = bytes[offset]
                offset += 1
                if (byte & 0x80) == 0 {
                    finishedLength = true
                    break
                }
            }
            guard finishedLength else {
                throw ApkInspectionError("Invalid string length")
            }

            var end = offset
            while end < bytes.count && bytes[end] != 0 {
                end += 1
            }
            guard end < bytes.count else {
                throw ApkInspectionError("Unterminated descriptor")
            }
            guard let descriptor = String(bytes: bytes[offset..<end], encoding: .ascii),
                  descriptor.hasPrefix("L"),
                  descriptor.hasSuffix(";") else {
                throw ApkInspectionError("Invalid class descriptor")
            }
            let trimmed = String(descriptor.dropFirst().dropLast())
            result.insert(trimmed.replacingOccurrences(of: "/", with: "."))
        }
        return result
    }

    public static func inspectApkDex(apkURL: URL) throws -> ApkInspectionSummary {
        try inspectApkDex(data: try Data(contentsOf: apkURL))
    }

    public static func inspectApkDex(data: Data) throws -> ApkInspectionSummary {
        let digest = sha256Hex(of: data)
        let archive = try ZipArchiveReader(data: data)
        try archive.testArchive()

        let names = Set(archive.entryNames)
        guard names.contains("AndroidManifest.xml") else {
            throw ApkInspectionError("Bundled APK is incomplete or corrupt: missing AndroidManifest.xml")
        }
        let loaded = try loadDexClasses(from: archive)

        let hasHome = loaded.classes.contains(KioskConstants.expectedHomeClass)
        let hasAdmin = loaded.classes.contains(KioskConstants.expectedAdminClass)
        var missing: [String] = []
        if !hasHome { missing.append(KioskConstants.expectedHomeClass) }
        if !hasAdmin { missing.append(KioskConstants.expectedAdminClass) }
        if !missing.isEmpty {
            throw ApkInspectionError("APK missing required DEX component classes: \(missing.joined(separator: ", "))")
        }

        return ApkInspectionSummary(
            sha256: digest,
            dexFiles: loaded.files,
            classCount: loaded.classes.count,
            hasLauncherActivity: hasHome,
            hasDeviceAdminReceiver: hasAdmin
        )
    }

    /// Canonical DEX extraction: CRC-32 via `testArchive()`, then every `classes*.dex`.
    private static func loadDexClasses(from archive: ZipArchiveReader) throws -> (files: [String], classes: Set<String>) {
        try archive.testArchive()
        let dexFiles = archive.entryNames.filter {
            RegexHelper.fullMatch(#"classes(?:[2-9]|[1-9][0-9]+)?\.dex"#, in: $0) != nil
        }
        guard !dexFiles.isEmpty else {
            throw ApkInspectionError("No DEX files in APK")
        }
        var classes = Set<String>()
        for name in dexFiles {
            classes.formUnion(try dexClasses(from: try archive.readEntry(named: name)))
        }
        return (dexFiles, classes)
    }

    public static func manifestComponents(from xmlTree: String) throws -> [ManifestComponent] {
        guard let packageMatch = RegexHelper.firstMatch(
            #"^\s*A: package="([^"]+)""#,
            in: xmlTree,
            options: [.anchorsMatchLines]
        ) else {
            throw ApkInspectionError("Manifest package not found")
        }
        let package = packageMatch[1]

        struct WorkingComponent {
            let indent: Int
            let tag: String
            var name: String?
            var home: Bool
        }

        var components: [ManifestComponent] = []
        var current: WorkingComponent?

        func flushCurrent() throws {
            guard let item = current else { return }
            guard let name = item.name else {
                throw ApkInspectionError("Component has no readable name")
            }
            components.append(ManifestComponent(tag: item.tag, name: name, isHome: item.home))
            current = nil
        }

        for rawLine in xmlTree.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" }) {
            let line = String(rawLine)
            if let elementMatch = RegexHelper.firstMatch(#"^(\s*)E: (\S+)"#, in: line) {
                let indent = elementMatch[1].count
                let tag = elementMatch[2]
                if let active = current, indent <= active.indent {
                    try flushCurrent()
                }
                if tag == "activity" || tag == "receiver" {
                    current = WorkingComponent(indent: indent, tag: tag, name: nil, home: false)
                }
                continue
            }
            if current != nil,
               let attrMatch = RegexHelper.firstMatch(#"^\s*A: .*:name\([^)]*\)="([^"]+)""#, in: line) {
                let value = attrMatch[1]
                if current?.name == nil {
                    current?.name = resolveName(package: package, name: value)
                }
                if value == "android.intent.category.HOME" {
                    current?.home = true
                }
            }
        }
        try flushCurrent()
        return components
    }

    public static func verifyApkWithAapt2(
        apkURL: URL,
        aapt2Path: String,
        runner: CommandRunning = SystemProcessRunner()
    ) throws -> [ManifestComponent] {
        let result = runner.run(
            executable: aapt2Path,
            arguments: ["dump", "xmltree", "--file", "AndroidManifest.xml", apkURL.path],
            timeout: 30
        )
        guard result.exitCode == 0 else {
            throw ApkInspectionError("aapt2 failed: \(result.stderr.isEmpty ? result.stdout : result.stderr)")
        }
        let components = try manifestComponents(from: result.stdout)
        let rawData = try Data(contentsOf: apkURL)
        let archive = try ZipArchiveReader(data: rawData)
        let classes = try loadDexClasses(from: archive).classes
        var missing = components.filter { !classes.contains($0.name) }.map(\.name)
        let homes = components.filter { $0.tag == "activity" && $0.isHome }.map(\.name)
        let receivers = components.filter { $0.tag == "receiver" }.map(\.name)
        if !homes.contains(KioskConstants.expectedHomeClass) {
            missing.append("expected HOME declaration: \(KioskConstants.expectedHomeClass)")
        }
        if !receivers.contains(KioskConstants.expectedAdminClass) {
            missing.append("expected receiver declaration: \(KioskConstants.expectedAdminClass)")
        }
        if !missing.isEmpty {
            throw ApkInspectionError("Component check failed: \(missing.joined(separator: ", "))")
        }
        return components
    }
}
