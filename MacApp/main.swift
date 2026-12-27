import Foundation
import KioskCore
import SwiftUI

// Headless bundle verification MUST run before AppKit/SwiftUI starts.
if CommandLine.arguments.contains("--check-bundle") {
    let args = Array(CommandLine.arguments.dropFirst().drop(while: { $0 != "--check-bundle" }).dropFirst())
    Foundation.exit(BundleResources.runCheckBundleCLI(arguments: args))
}

KioskManagerApp.main()
