import Foundation

/// Pure parsers for Android `dumpsys` / device-policy diagnostic text.
public enum AndroidDiagnosticsParser {
    private static let componentPattern = #"[\w.]+/[\w.$]+"#

    public static func componentName(_ value: String) throws -> String {
        let parts = value.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else {
            throw ProvisioningError("Invalid component name: \(value)")
        }
        let package = String(parts[0])
        let cls = String(parts[1])
        return package + "/" + (cls.hasPrefix(".") ? package + cls : cls)
    }

    public static func ownerComponent(from output: String) throws -> String? {
        guard RegexHelper.contains(#"Device Policy Manager|Device Owner:"#, in: output, options: [.caseInsensitive]) else {
            throw ProvisioningError("Could not parse device-owner state.")
        }
        let blocks = RegexHelper.allMatches(
            #"^\s*Device Owner:\s*\n((?:[ \t]+[^\n]*\n?)+)"#,
            in: output,
            options: [.caseInsensitive, .anchorsMatchLines]
        )
        if blocks.isEmpty {
            if RegexHelper.contains(#"Device Owner:"#, in: output) {
                throw ProvisioningError("Unrecognized device-owner record.")
            }
            return nil
        }
        if blocks.count != 1 {
            throw ProvisioningError("Ambiguous device-owner records.")
        }
        let block = blocks[0][1]
        guard let adminMatch = RegexHelper.firstMatch(#"admin=ComponentInfo\{("# + componentPattern + #")\}"#, in: block),
              let userMatch = RegexHelper.firstMatch(#"User ID:\s*(\d+)"#, in: block),
              userMatch[1] == "0" else {
            throw ProvisioningError("Device owner could not be verified for user 0.")
        }
        return try componentName(adminMatch[1])
    }

    /// Collects the indented body that follows a header match.
    public static func extractIndentedBlock(
        after headerRange: Range<String.Index>,
        parentIndent: Int,
        in text: String
    ) -> String {
        let tail = String(text[headerRange.upperBound...])
        var blockLines: [String] = []
        for lineSub in tail.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" }) {
            let line = String(lineSub)
            let stripped = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !stripped.isEmpty {
                let leadingSpaces = line.prefix(while: { $0 == " " || $0 == "\t" }).count
                if leadingSpaces <= parentIndent {
                    break
                }
            }
            blockLines.append(line)
        }
        return blockLines.joined(separator: "\n")
    }

    /// Fallback for Android 16+ where `mLockTaskFeatures` moved from `dumpsys activity activities`
    /// into `dumpsys device_policy` under `User 0:` -> `DefaultPolicyKey lockTask` -> `Resolved Policy (...)`.
    public static func devicePolicyLockTaskFlagsZero(policyOutput: String) -> Bool {
        guard !policyOutput.isEmpty else { return false }
        let userMatches = RegexHelper.allMatchesWithRanges(
            #"^([ \t]*)User 0:[ \t]*$"#,
            in: policyOutput,
            options: [.anchorsMatchLines]
        )
        guard !userMatches.isEmpty else { return false }

        for match in userMatches {
            guard match.groups.count > 1 else { continue }
            let indent = match.groups[1].count
            let block = extractIndentedBlock(after: match.range, parentIndent: indent, in: policyOutput)
            if let resolved = RegexHelper.firstMatch(
                #"DefaultPolicyKey lockTask\b.*?Resolved Policy \([^)]+\):\s*\n[ \t]*LockTaskPolicy \{mPackages=\s*([^;]+);\s*mFlags=\s*0\s*\}"#,
                in: block,
                options: [.dotMatchesLineSeparators]
            ), resolved.count > 1 {
                let packages = Set(
                    resolved[1]
                        .split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                )
                if packages == KioskConstants.lockPackages {
                    return true
                }
            }
        }
        return false
    }

    public static func verifyLockTask(activityOutput: String, policyOutput: String = "") throws {
        guard let packagesBlock = RegexHelper.firstMatch(
            #"mLockTaskPackages \(userId:packages\)=\s*\n((?:[ \t]+u\d+:\[[^\n]*\]\s*\n?)+)"#,
            in: activityOutput
        ),
              let userPackages = RegexHelper.firstMatch(
                #"^\s*u0:\[([^\]]*)\]"#,
                in: packagesBlock[1],
                options: [.anchorsMatchLines]
              ) else {
            throw ProvisioningError("User 0 lock-task packages are missing, unexpected or unrecognized.")
        }

        let allowed = Set(
            userPackages[1]
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        )
        if allowed != KioskConstants.lockPackages {
            throw ProvisioningError("User 0 lock-task packages are missing, unexpected or unrecognized.")
        }

        if let featuresBlock = RegexHelper.firstMatch(
            #"mLockTaskFeatures \(userId:flags\)=\s*\n((?:[ \t]+u\d+:[^\n]+\n?)+)"#,
            in: activityOutput
        ) {
            if !RegexHelper.contains(#"^\s*u0:0\s*$"#, in: featuresBlock[1], options: [.anchorsMatchLines]) {
                throw ProvisioningError("User 0 lock-task features are not verified as disabled.")
            }
        } else if !devicePolicyLockTaskFlagsZero(policyOutput: policyOutput) {
            throw ProvisioningError("User 0 lock-task features are not verified as disabled.")
        }

        if !RegexHelper.contains(#"\bmLockTaskModeState=LOCKED\b"#, in: activityOutput) {
            throw ProvisioningError("Managed lock task is not active (screen pinning does not qualify).")
        }

        guard let tasksBlock = RegexHelper.firstMatch(
            #"mLockTaskModeTasks=\s*\n(.*?)(?=\n\s*mLockTaskPackages|\z)"#,
            in: activityOutput,
            options: [.dotMatchesLineSeparators]
        ),
              RegexHelper.contains(
                #"\b"# + NSRegularExpression.escapedPattern(for: KioskConstants.packageName) + #"(?:/|\s|\})"#,
                in: tasksBlock[1]
              ) else {
            throw ProvisioningError("The kiosk package was not found in active locked tasks.")
        }

        let escapedHome = NSRegularExpression.escapedPattern(for: KioskConstants.homeActivity)
        if !RegexHelper.contains(#"(?:topResumedActivity|mResumedActivity)[^\n]*"# + escapedHome, in: activityOutput) {
            throw ProvisioningError("The kiosk Home activity is not resumed; unlock the test tablet and retry.")
        }
    }

    public static func verifyRestrictions(userOutput: String) throws {
        guard let userRange = RegexHelper.firstMatchRange(
            #"^[ \t]*UserInfo\{0:[^\n]*\n"#,
            in: userOutput,
            options: [.anchorsMatchLines]
        ) else {
            throw ProvisioningError("User 0 restrictions could not be inspected.")
        }
        let afterUser0 = String(userOutput[userRange.upperBound...])
        let block: String
        if let nextUserRange = RegexHelper.firstMatchRange(
            #"^[ \t]*UserInfo\{\d+:"#,
            in: afterUser0,
            options: [.anchorsMatchLines]
        ) {
            block = String(afterUser0[..<nextUserRange.lowerBound])
        } else {
            block = afterUser0
        }

        var enabled = Set<String>()
        if let effective = RegexHelper.firstMatchWithRange(
            #"^([ \t]*)Effective restrictions:[ \t]*$"#,
            in: block,
            options: [.anchorsMatchLines]
        ), effective.groups.count > 1 {
            let indentation = effective.groups[1].count
            let restrictionBlock = extractIndentedBlock(
                after: effective.range,
                parentIndent: indentation,
                in: block
            )
            for lineSub in restrictionBlock.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" }) {
                let line = String(lineSub)
                if line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    continue
                }
                if let restrictionMatch = RegexHelper.fullMatch(#"\s*(no_[a-z_]+)(?:=true)?\s*"#, in: line),
                   restrictionMatch.count > 1 {
                    enabled.insert(restrictionMatch[1])
                }
            }
        }

        let missing = KioskConstants.requiredRestrictions.subtracting(enabled).sorted()
        if !missing.isEmpty {
            throw ProvisioningError(
                "Required user restrictions are missing or unrecognized: \(missing.joined(separator: ", "))"
            )
        }
    }
}
