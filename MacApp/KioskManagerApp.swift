import SwiftUI

// Intentionally NO @main attribute — MacApp/main.swift is the entry point so
// `--check-bundle` can run headlessly without initializing AppKit/SwiftUI.
struct KioskManagerApp: App {
    @StateObject private var viewModel = KioskViewModel()

    var body: some Scene {
        WindowGroup("CU Denver Equity — Kiosk Manager") {
            ContentView(viewModel: viewModel)
                .frame(
                    minWidth: viewModel.isAccessibilityMode ? 760 : 640,
                    minHeight: viewModel.isAccessibilityMode ? 680 : 560
                )
        }
        .defaultSize(width: 720, height: 640)
        .commands {
            CommandMenu("Kiosk") {
                Button("Refresh Devices") {
                    viewModel.refreshDevices()
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(viewModel.isBusy)

                Divider()

                Button(viewModel.isDarkMode ? "Switch to Light Mode" : "Switch to Dark Mode") {
                    viewModel.toggleDarkMode()
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])

                Button(viewModel.isAccessibilityMode ? "Disable Accessibility Mode" : "Enable Accessibility Mode") {
                    viewModel.toggleAccessibilityMode()
                }
                .keyboardShortcut("a", modifiers: [.command, .shift])

                Button("Toggle Fullscreen") {
                    viewModel.toggleFullscreen()
                }
                .keyboardShortcut("f", modifiers: [.command, .control])
            }
        }
    }
}
