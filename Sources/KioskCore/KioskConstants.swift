import Foundation

public enum KioskConstants {
    public static let packageName = "com.example.webkiosk"
    public static let adminReceiver = "com.example.webkiosk/.KioskDeviceAdminReceiver"
    public static let homeActivity = "com.example.webkiosk/com.example.kiosklauncher.LauncherActivity"
    public static let expectedHomeClass = "com.example.kiosklauncher.LauncherActivity"
    public static let expectedAdminClass = "com.example.webkiosk.KioskDeviceAdminReceiver"

    public static let lockPackages: Set<String> = [
        "com.example.webkiosk",
        "com.android.chrome",
        "com.android.settings"
    ]

    public static let requiredPackages: Set<String> = [
        "com.example.webkiosk",
        "com.android.chrome",
        "com.android.settings",
        "com.google.android.deskclock"
    ]

    public static let reviewedOptionalPackages: Set<String> = [
        "com.google.android.youtube",
        "com.google.android.apps.youtube.music"
    ]

    public static let requiredRestrictions: Set<String> = [
        "no_safe_boot",
        "no_factory_reset",
        "no_usb_file_transfer"
    ]

    /// Permanently compromised legacy signing certificate SHA-256 (see SIGNING.md).
    /// Retained solely so verification gates can explicitly reject it.
    public static let compromisedLegacyCertSHA256 = "ccfbb9fe8d73e37df1361975c65dfa84ab1eb7be48fc31c931b6390c83b6d102"

    public static let bundleIdentifier = "edu.ucdenver.equity-kiosk-manager"
    public static let appProductName = "CU-Denver-Equity-Kiosk-Manager"
    public static let bundledApkFilename = "CU-Denver-Equity-Kiosk.apk"
    public static let stateDirectoryName = "CU-Denver-Equity-Kiosk"
    public static let stateFilename = "package-state.json"
    public static let stateVersion = 1
    public static let remoteConsoleURL = "https://business.android.com/enterprise"
}

public protocol KioskMessageError: LocalizedError, Equatable, Sendable {
    var message: String { get }
}

extension KioskMessageError {
    public var errorDescription: String? { message }
}

public struct ProvisioningError: KioskMessageError {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }
}

public struct PackagePolicyError: KioskMessageError {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }
}

public struct BundleResourceError: KioskMessageError {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }
}

public struct ApkInspectionError: KioskMessageError {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }
}

public enum RegexHelper {
    private struct CacheKey: Hashable {
        let pattern: String
        let options: UInt
    }

    private static let cacheLock = NSLock()
    private static var compiledCache: [CacheKey: NSRegularExpression] = [:]

    public struct Match: Equatable, Sendable {
        public let groups: [String]
        public let range: Range<String.Index>
        public let groupRanges: [Range<String.Index>?]
    }

    public static func compile(
        _ pattern: String,
        options: NSRegularExpression.Options = []
    ) -> NSRegularExpression {
        let key = CacheKey(pattern: pattern, options: options.rawValue)
        cacheLock.lock()
        if let cached = compiledCache[key] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let compiled: NSRegularExpression
        do {
            compiled = try NSRegularExpression(pattern: pattern, options: options)
        } catch {
            preconditionFailure("Invalid regex pattern '\(pattern)': \(error)")
        }

        cacheLock.lock()
        compiledCache[key] = compiled
        cacheLock.unlock()
        return compiled
    }

    public static func contains(
        _ pattern: String,
        in text: String,
        options: NSRegularExpression.Options = []
    ) -> Bool {
        firstMatchWithRange(pattern, in: text, options: options) != nil
    }

    public static func firstMatch(
        _ pattern: String,
        in text: String,
        options: NSRegularExpression.Options = []
    ) -> [String]? {
        firstMatchWithRange(pattern, in: text, options: options)?.groups
    }

    public static func firstMatchRange(
        _ pattern: String,
        in text: String,
        options: NSRegularExpression.Options = []
    ) -> Range<String.Index>? {
        firstMatchWithRange(pattern, in: text, options: options)?.range
    }

    public static func firstMatchWithRange(
        _ pattern: String,
        in text: String,
        options: NSRegularExpression.Options = []
    ) -> Match? {
        allMatchesWithRanges(pattern, in: text, options: options).first
    }

    public static func allMatches(
        _ pattern: String,
        in text: String,
        options: NSRegularExpression.Options = []
    ) -> [[String]] {
        allMatchesWithRanges(pattern, in: text, options: options).map(\.groups)
    }

    public static func allMatchesWithRanges(
        _ pattern: String,
        in text: String,
        options: NSRegularExpression.Options = []
    ) -> [Match] {
        let regex = compile(pattern, options: options)
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, options: [], range: nsRange).compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            var groups: [String] = []
            var groupRanges: [Range<String.Index>?] = []
            for idx in 0..<match.numberOfRanges {
                let captured = match.range(at: idx)
                if let swiftRange = Range(captured, in: text) {
                    groups.append(String(text[swiftRange]))
                    groupRanges.append(swiftRange)
                } else {
                    groups.append("")
                    groupRanges.append(nil)
                }
            }
            return Match(groups: groups, range: range, groupRanges: groupRanges)
        }
    }

    public static func fullMatch(
        _ pattern: String,
        in text: String,
        options: NSRegularExpression.Options = []
    ) -> [String]? {
        let regex = compile(pattern, options: options)
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.range.location == range.location,
              match.range.length == range.length else {
            return nil
        }
        return (0..<match.numberOfRanges).map { idx in
            let r = match.range(at: idx)
            guard let swiftRange = Range(r, in: text) else { return "" }
            return String(text[swiftRange])
        }
    }
}
