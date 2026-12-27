import Foundation

public enum ProvisioningEngine {
    private static let componentPattern = #"[\w.]+/[\w.$]+"#

    public static func componentName(_ value: String) throws -> String {
        try AndroidDiagnosticsParser.componentName(value)
    }

    public static func ownerComponent(from output: String) throws -> String? {
        try AndroidDiagnosticsParser.ownerComponent(from: output)
    }

    public static func protectedPackages(on device: AdbDevice) throws -> Set<String> {
        var packages = Set<String>()
        for setting in ["default_input_method", "enabled_accessibility_services"] {
            let value = try device.output(["shell", "settings", "get", "secure", setting])
            packages.formUnion(PackagePolicy.componentPackages(from: value))
        }
        return packages
    }

    public static func verifyRequiredPackages(on device: AdbDevice) throws {
        for package in PackagePolicy.requiredPackages.sorted() {
            let dump = try device.output(["shell", "dumpsys", "package", package])
            guard let userMatch = RegexHelper.firstMatch(
                #"^\s*User 0:\s*(.*)$"#,
                in: dump,
                options: [.anchorsMatchLines]
            ) else {
                throw ProvisioningError("Required package \(package) is absent, disabled, hidden or suspended.")
            }
            let userLine = userMatch[1]
            let requiredPatterns = [
                #"\binstalled=true\b"#,
                #"\bhidden=false\b"#,
                #"\bsuspended=false\b"#,
                #"\benabled=[01](?:\s|$)"#
            ]
            for pattern in requiredPatterns {
                if !RegexHelper.contains(pattern, in: userLine) {
                    throw ProvisioningError("Required package \(package) is absent, disabled, hidden or suspended.")
                }
            }
        }
    }

    public static func verifyOwner(on device: AdbDevice) throws {
        let policy = try device.output(["shell", "dumpsys", "device_policy"])
        let owner = try ownerComponent(from: policy)
        let expected = try componentName(KioskConstants.adminReceiver)
        if owner != expected {
            throw ProvisioningError("The exact kiosk receiver is not device owner for user 0.")
        }
    }

    public static func verifyHome(on device: AdbDevice) throws {
        let output = try device.output([
            "shell", "cmd", "package", "resolve-activity", "--brief", "--user", "0",
            "-a", "android.intent.action.MAIN", "-c", "android.intent.category.HOME"
        ])
        let matches = RegexHelper.allMatches(
            #"^\s*("# + componentPattern + #")\s*$"#,
            in: output,
            options: [.anchorsMatchLines]
        )
        guard matches.count == 1,
              try componentName(matches[0][1]) == KioskConstants.homeActivity else {
            throw ProvisioningError("The kiosk launcher is not the resolved Home activity for user 0.")
        }
    }

    /// Fallback for Android 16+ where `mLockTaskFeatures` moved from `dumpsys activity activities`
    /// into `dumpsys device_policy` under `User 0:` -> `DefaultPolicyKey lockTask` -> `Resolved Policy (...)`.
    public static func devicePolicyLockTaskFlagsZero(policyOutput: String) -> Bool {
        AndroidDiagnosticsParser.devicePolicyLockTaskFlagsZero(policyOutput: policyOutput)
    }

    public static func verifyLockTask(activityOutput: String, policyOutput: String = "") throws {
        try AndroidDiagnosticsParser.verifyLockTask(activityOutput: activityOutput, policyOutput: policyOutput)
    }

    public static func verifyRestrictions(userOutput: String) throws {
        try AndroidDiagnosticsParser.verifyRestrictions(userOutput: userOutput)
    }

    private static func readLockTaskPolicyFallback(on device: AdbDevice, activityState: String) throws -> String {
        if RegexHelper.contains(#"mLockTaskFeatures \(userId:flags\)="#, in: activityState) {
            return ""
        }
        return try device.output(["shell", "dumpsys", "device_policy"])
    }

    public static func verifySetup(on device: AdbDevice) throws {
        try device.requirePrimaryUser()
        try verifyOwner(on: device)
        try verifyHome(on: device)
        try verifyRequiredPackages(on: device)
        let userOutput = try device.output(["shell", "dumpsys", "user"])
        try verifyRestrictions(userOutput: userOutput)
        let activityState = try device.output(["shell", "dumpsys", "activity", "activities"])
        let policyState = try readLockTaskPolicyFallback(on: device, activityState: activityState)
        try verifyLockTask(activityOutput: activityState, policyOutput: policyState)
    }

    public static func setup(
        device: AdbDevice,
        apkPath: String,
        statePath: URL,
        sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
        log: (String) -> Void = { _ in }
    ) throws {
        var isDirectory: ObjCBool = false
        guard !apkPath.isEmpty,
              FileManager.default.fileExists(atPath: apkPath, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            throw ProvisioningError("APK missing. Provide a reviewed APK with --apk or KIOSK_RELEASE_APK.")
        }

        let resolvedApkPath = URL(fileURLWithPath: apkPath).standardizedFileURL.resolvingSymlinksInPath().path
        log("Selected tablet: \(device.serial)")
        try device.requirePrimaryUser()

        let owner = try ownerComponent(from: device.output(["shell", "dumpsys", "device_policy"]))
        let expectedAdmin = try componentName(KioskConstants.adminReceiver)
        if let owner, owner != expectedAdmin {
            throw ProvisioningError("Another device owner is installed: \(owner). No migration or wipe attempted.")
        }

        log("[1/5] Installing the selected APK...")
        let installOutput = try device.output(["install", "-r", resolvedApkPath], timeout: 120)
        if !RegexHelper.contains(#"^Success\s*$"#, in: installOutput, options: [.anchorsMatchLines]) {
            throw ProvisioningError("Install did not confirm success; setup stopped.")
        }

        log("[2/5] Verifying device ownership...")
        if owner == nil {
            try device.run(["shell", "dpm", "set-device-owner", "--user", "0", KioskConstants.adminReceiver])
        }
        try verifyOwner(on: device)
        try verifyRequiredPackages(on: device)

        log("[3/5] Applying the reviewed optional-package policy...")
        let launchers = try device.output([
            "shell", "pm", "query-activities", "--brief", "--user", "0",
            "-a", "android.intent.action.MAIN", "-c", "android.intent.category.LAUNCHER"
        ])
        let protected = try protectedPackages(on: device)
        let result = try PackagePolicy.applyPackagePolicy(
            adbRunner: { args in device.runRaw(args) },
            statePath: statePath,
            deviceID: device.serial,
            discoveredLauncherPackages: PackagePolicy.launcherPackages(from: launchers),
            protectedPackages: protected
        )
        if !result.failures.isEmpty {
            throw ProvisioningError("Package changes failed verification: \(result.failures.joined(separator: ", "))")
        }
        try verifyRequiredPackages(on: device)

        log("[4/5] Setting Home and applying device-owner policy...")
        try device.run(["shell", "cmd", "package", "set-home-activity", "--user", "0", KioskConstants.homeActivity])
        try verifyHome(on: device)
        try device.run(["shell", "am", "start", "-W", "--user", "0", "-n", KioskConstants.homeActivity])

        log("[5/5] Verifying owner, Home, packages and active managed lock task...")
        // Policy application / startLockTask cross Binder asynchronously.
        // Device reads stay OUTSIDE the do/catch so a disconnect fails immediately on attempt 1.
        for attempt in 0..<5 {
            let activityState = try device.output(["shell", "dumpsys", "activity", "activities"])
            let policyState = try readLockTaskPolicyFallback(on: device, activityState: activityState)
            do {
                try verifyLockTask(activityOutput: activityState, policyOutput: policyState)
                break
            } catch let error as ProvisioningError {
                if attempt == 4 {
                    throw error
                }
                sleep(0.5)
            }
        }

        try verifySetup(on: device)
        log("Setup verified on \(device.serial).")
    }

    public static func exitKiosk(on device: AdbDevice) throws {
        try device.run(["shell", "am", "force-stop", "--user", "0", KioskConstants.packageName])
        let output = try device.output(["shell", "dumpsys", "activity", "activities"])
        if !RegexHelper.contains(#"\bmLockTaskModeState=NONE\b"#, in: output) {
            throw ProvisioningError(
                "Stop requested, but exit from lock task is unconfirmed. Device-owner policy remains installed."
            )
        }
    }

    public static func restore(device: AdbDevice, statePath: URL) throws -> PolicyResult {
        try device.requirePrimaryUser()
        let result = try PackagePolicy.restorePackagePolicy(
            adbRunner: { args in device.runRaw(args) },
            statePath: statePath,
            deviceID: device.serial
        )
        if !result.failures.isEmpty {
            throw ProvisioningError("Restoration failed: \(result.failures.joined(separator: ", "))")
        }
        return result
    }

    public static func factoryReset(on device: AdbDevice) throws {
        try device.run(["shell", "recovery", "--wipe_data"])
    }
}
