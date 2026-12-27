import Foundation
import KioskCore

func printStderr(_ message: String) {
    if let data = (message + "\n").data(using: .utf8) {
        FileHandle.standardError.write(data)
    }
}

func runCLI() -> Int32 {
    let args = Array(CommandLine.arguments.dropFirst())
    if args.first == "--check-bundle" {
        return BundleResources.runCheckBundleCLI(arguments: Array(args.dropFirst()))
    }

    guard let action = args.first else {
        printStderr(
            """
            Usage:
              kiosk-cli devices [--adb PATH]
              kiosk-cli setup [--adb PATH] [--serial SERIAL] [--apk PATH] [--state PATH]
              kiosk-cli verify [--adb PATH] [--serial SERIAL]
              kiosk-cli exit [--adb PATH] [--serial SERIAL]
              kiosk-cli restore [--adb PATH] [--serial SERIAL] [--state PATH]
              kiosk-cli inspect-apk <APK_PATH> [--aapt2 PATH]
              kiosk-cli --check-bundle --expected-apk-sha256 <HEX> --report <PATH>
            """
        )
        return 1
    }

    let defaults = BundleResources.resolveResourcePaths()
    var adbPath = defaults.adbPath
    var serial: String?
    var apkPath = defaults.apkPath
    var stateURL = PackagePolicy.defaultStatePath()
    var aapt2Path: String?
    var positional: [String] = []

    var idx = 1
    while idx < args.count {
        switch args[idx] {
        case "--adb":
            guard idx + 1 < args.count else { printStderr("Missing value for --adb"); return 1 }
            adbPath = args[idx + 1]
            idx += 2
        case "--serial":
            guard idx + 1 < args.count else { printStderr("Missing value for --serial"); return 1 }
            serial = args[idx + 1]
            idx += 2
        case "--apk":
            guard idx + 1 < args.count else { printStderr("Missing value for --apk"); return 1 }
            apkPath = args[idx + 1]
            idx += 2
        case "--state":
            guard idx + 1 < args.count else { printStderr("Missing value for --state"); return 1 }
            stateURL = URL(fileURLWithPath: args[idx + 1])
            idx += 2
        case "--aapt2":
            guard idx + 1 < args.count else { printStderr("Missing value for --aapt2"); return 1 }
            aapt2Path = args[idx + 1]
            idx += 2
        default:
            positional.append(args[idx])
            idx += 1
        }
    }

    do {
        if action == "inspect-apk" {
            guard let target = positional.first else {
                printStderr("Usage: kiosk-cli inspect-apk <APK_PATH> [--aapt2 PATH]")
                return 1
            }
            let apkURL = URL(fileURLWithPath: target)
            let summary = try DexInspector.inspectApkDex(apkURL: apkURL)
            print("SHA-256: \(summary.sha256)")
            print("DEX files: \(summary.dexFiles.joined(separator: ", "))")
            print("Classes: \(summary.classCount)")
            print("LauncherActivity present: \(summary.hasLauncherActivity)")
            print("KioskDeviceAdminReceiver present: \(summary.hasDeviceAdminReceiver)")
            if let aapt2Path {
                let components = try DexInspector.verifyApkWithAapt2(apkURL: apkURL, aapt2Path: aapt2Path)
                print("aapt2 verified components: \(components.map(\.name).joined(separator: ", "))")
            }
            return 0
        }

        let client = AdbClient(executable: adbPath)
        switch action {
        case "devices":
            for row in try client.devices() {
                print("\(row.serial)\t\(row.state)\t\(row.detail)")
            }
            return 0
        case "setup":
            let device = try client.select(serial: serial)
            try ProvisioningEngine.setup(device: device, apkPath: apkPath, statePath: stateURL) { line in
                print(line)
            }
            print("setup completed on \(device.serial).")
            return 0
        case "verify":
            let device = try client.select(serial: serial)
            try ProvisioningEngine.verifySetup(on: device)
            print("verify completed on \(device.serial).")
            return 0
        case "exit":
            let device = try client.select(serial: serial)
            try ProvisioningEngine.exitKiosk(on: device)
            print("exit completed on \(device.serial).")
            return 0
        case "restore":
            let device = try client.select(serial: serial)
            let result = try ProvisioningEngine.restore(device: device, statePath: stateURL)
            print("Restored \(result.changed.count) setup change(s) on \(device.serial).")
            print("restore completed on \(device.serial).")
            return 0
        default:
            printStderr("Unknown action: \(action)")
            return 1
        }
    } catch {
        printStderr("\(action) failed: \(error.localizedDescription)")
        printStderr("Setup may be partial; inspect the selected device before retrying.")
        return 1
    }
}

exit(runCLI())
