import SwiftUI

struct ContentView: View {
    @ObservedObject var viewModel: KioskViewModel

    private var scale: CGFloat { viewModel.isAccessibilityMode ? 1.4 : 1.0 }
    private var accentNavy: Color {
        viewModel.isDarkMode
            ? Color(red: 0x56 / 255.0, green: 0x9C / 255.0, blue: 0xD6 / 255.0)
            : Color(red: 0x1A / 255.0, green: 0x3C / 255.0, blue: 0x6D / 255.0)
    }
    private var highContrastBorder: Color {
        viewModel.isAccessibilityMode ? Color(red: 1.0, green: 0.8, blue: 0.0) : Color.clear
    }
    private var statusColor: Color {
        switch viewModel.statusKind {
        case .verified: return Color(red: 0x1A / 255.0, green: 0x7A / 255.0, blue: 0x1A / 255.0)
        case .connected: return accentNavy
        case .selectNeeded: return .orange
        case .error: return .red
        case .neutral: return .secondary
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            headerSection
            deviceStatusSection
            primaryActionsSection
            secondaryControlsSection
            dangerSection
            logSection
            footerInstructions
        }
        .padding(18)
        .preferredColorScheme(viewModel.isDarkMode ? .dark : .light)
        .alert(item: $viewModel.activeAlert) { alert in
            switch alert {
            case .result(let title, let message):
                return Alert(
                    title: Text(title),
                    message: Text(message),
                    dismissButton: .default(Text("OK"))
                )
            case .confirmRestore(let serial):
                return Alert(
                    title: Text("Restore Setup Changes"),
                    message: Text(
                        "Restore only optional apps changed by this tool on the selected tablet? "
                        + "Apps already disabled before setup remain disabled."
                    ),
                    primaryButton: .default(Text("Restore")) {
                        viewModel.confirmRestoreChanges(serial: serial)
                    },
                    secondaryButton: .cancel(Text("Cancel"))
                )
            case .confirmRemoteReset(let serial, let token):
                return Alert(
                    title: Text("Factory Reset Required"),
                    message: Text(
                        "Tablet \(serial) must be factory reset to enroll in Android Management API.\n\n"
                        + "This will erase ALL data on the tablet. A QR code will be displayed after reset is requested."
                    ),
                    primaryButton: .destructive(Text("Factory Reset & Show QR")) {
                        viewModel.confirmRemoteResetAndShowQR(serial: serial, token: token)
                    },
                    secondaryButton: .cancel(Text("Cancel")) {
                        viewModel.appendLog("Remote setup cancelled.")
                    }
                )
            case .confirmFactoryResetStep1(let serial):
                return Alert(
                    title: Text("Factory Reset"),
                    message: Text("Permanently erase ALL data on tablet \(serial)? This cannot be undone."),
                    primaryButton: .destructive(Text("Continue")) {
                        viewModel.confirmFactoryResetStep1(serial: serial)
                    },
                    secondaryButton: .cancel(Text("Cancel"))
                )
            case .confirmFactoryResetStep2(let serial):
                return Alert(
                    title: Text("Final Warning"),
                    message: Text("Erase tablet \(serial) now?"),
                    primaryButton: .destructive(Text("Erase Tablet")) {
                        viewModel.confirmFactoryResetFinal(serial: serial)
                    },
                    secondaryButton: .cancel(Text("Cancel"))
                )
            }
        }
        .sheet(item: $viewModel.activeSheet) { sheet in
            switch sheet {
            case .remoteIntro:
                RemoteMgmtIntroSheet(viewModel: viewModel)
            case .remoteToken:
                RemoteMgmtTokenSheet(viewModel: viewModel)
            case .remoteQRCode(let token):
                RemoteMgmtQRCodeSheet(token: token) {
                    viewModel.activeSheet = nil
                }
            }
        }
    }

    private var headerSection: some View {
        VStack(spacing: 4) {
            Text("CU Denver Equity — Kiosk Manager")
                .font(.system(size: 19 * scale, weight: .bold))
                .foregroundColor(accentNavy)
                .accessibilityIdentifier("headerTitle")

            Text("Lock a Lenovo Android tablet to the equity office website via ADB.")
                .font(.system(size: 12 * scale))
                .foregroundColor(.secondary)

            HStack(spacing: 8) {
                Label("APK: \(viewModel.apkDisplayName)", systemImage: "shippingbox")
                    .font(.system(size: 10 * scale, weight: .medium))
                if viewModel.apkBadgeState != .checking {
                    Text("(\(viewModel.apkBadgeState.displayText))")
                        .font(.system(size: 10 * scale, design: .monospaced))
                        .foregroundColor(viewModel.apkBadgeState.isError ? .red : .secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .background(Color.secondary.opacity(0.12))
            .cornerRadius(6)
            .accessibilityIdentifier("apkStatusBadge")
        }
        .padding(6)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(highContrastBorder, lineWidth: viewModel.isAccessibilityMode ? 3 : 0)
        )
    }

    private var deviceStatusSection: some View {
        GroupBox("Device Status") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(viewModel.statusTitle)
                        .font(.system(size: 13 * scale, weight: .semibold))
                        .foregroundColor(statusColor)
                        .accessibilityIdentifier("statusLabel")
                    Spacer()
                    if viewModel.isBusy {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityIdentifier("busyIndicator")
                    }
                }

                Text(viewModel.statusDetail)
                    .font(.system(size: 11 * scale))
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                    .accessibilityIdentifier("statusDetails")

                HStack(spacing: 10) {
                    Picker("Target Tablet", selection: $viewModel.selectedSerial) {
                        Text("— Select a tablet —").tag("")
                        ForEach(viewModel.readyDevices) { device in
                            Text(device.displayLabel).tag(device.serial)
                        }
                    }
                    .labelsHidden()
                    .accessibilityIdentifier("devicePicker")

                    Button("Refresh Devices") {
                        viewModel.refreshDevices()
                    }
                    .disabled(viewModel.isBusy)
                    .accessibilityIdentifier("refreshDevicesButton")
                }
            }
            .padding(8)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(highContrastBorder, lineWidth: viewModel.isAccessibilityMode ? 3 : 0)
        )
    }

    private var primaryActionsSection: some View {
        HStack(spacing: 10) {
            Button {
                viewModel.setupKiosk()
            } label: {
                Label("Setup Kiosk", systemImage: "lock.fill")
                    .font(.system(size: 12 * scale, weight: .medium))
            }
            .buttonStyle(.borderedProminent)
            .tint(accentNavy)
            .disabled(viewModel.isBusy)
            .accessibilityIdentifier("setupKioskButton")

            Button {
                viewModel.verifyKiosk()
            } label: {
                Label("Verify Status", systemImage: "checkmark.shield")
                    .font(.system(size: 12 * scale))
            }
            .disabled(viewModel.isBusy)
            .accessibilityIdentifier("verifyKioskButton")

            Button {
                viewModel.exitKiosk()
            } label: {
                Label("Exit Kiosk", systemImage: "lock.open")
                    .font(.system(size: 12 * scale))
            }
            .disabled(viewModel.isBusy)
            .accessibilityIdentifier("exitKioskButton")

            Button {
                viewModel.requestRestoreChanges()
            } label: {
                Label("Restore Setup Changes", systemImage: "arrow.uturn.backward")
                    .font(.system(size: 12 * scale))
            }
            .disabled(viewModel.isBusy)
            .accessibilityIdentifier("restoreChangesButton")
        }
    }

    private var secondaryControlsSection: some View {
        HStack(spacing: 10) {
            Button {
                viewModel.beginRemoteManagement()
            } label: {
                Label("Setup Remote Management", systemImage: "globe")
                    .font(.system(size: 11 * scale))
            }
            .disabled(viewModel.isBusy)
            .accessibilityIdentifier("remoteMgmtButton")

            Spacer()

            Button {
                viewModel.toggleFullscreen()
            } label: {
                Label("Fullscreen", systemImage: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 11 * scale))
            }
            .accessibilityIdentifier("fullscreenButton")

            Button {
                viewModel.toggleDarkMode()
            } label: {
                Label(viewModel.isDarkMode ? "Light Mode" : "Dark Mode", systemImage: viewModel.isDarkMode ? "sun.max" : "moon")
                    .font(.system(size: 11 * scale))
            }
            .accessibilityIdentifier("darkModeButton")

            Button {
                viewModel.toggleAccessibilityMode()
            } label: {
                Label(viewModel.isAccessibilityMode ? "Accessibility ✓" : "Accessibility", systemImage: "accessibility")
                    .font(.system(size: 11 * scale))
            }
            .accessibilityIdentifier("accessibilityButton")
        }
    }

    private var dangerSection: some View {
        VStack(spacing: 3) {
            Button(role: .destructive) {
                viewModel.requestFactoryReset()
            } label: {
                Label("Factory Reset Tablet", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11 * scale, weight: .medium))
            }
            .disabled(viewModel.isBusy)
            .accessibilityIdentifier("factoryResetButton")

            Text("This erases ALL data and returns the tablet to its original state.")
                .font(.system(size: 10 * scale))
                .foregroundColor(.red)
        }
    }

    private var logSection: some View {
        GroupBox {
            VStack(spacing: 6) {
                HStack {
                    Text("Log")
                        .font(.system(size: 12 * scale, weight: .semibold))
                    Spacer()
                    Button("Copy Log") {
                        viewModel.copyLog()
                    }
                    .controlSize(.small)
                    .accessibilityIdentifier("copyLogButton")

                    Button("Clear") {
                        viewModel.clearLog()
                    }
                    .controlSize(.small)
                    .accessibilityIdentifier("clearLogButton")
                }

                ScrollViewReader { proxy in
                    ScrollView {
                        Text(viewModel.logText.isEmpty ? "Ready." : viewModel.logText)
                            .font(.system(size: (viewModel.isAccessibilityMode ? 12 : 10.5) * scale, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .padding(6)
                            .id("LOG_BOTTOM")
                            .accessibilityIdentifier("logOutputText")
                    }
                    .background(Color(nsColor: .textBackgroundColor))
                    .cornerRadius(6)
                    .onChange(of: viewModel.logLines.count) { _, _ in
                        withAnimation(.easeOut(duration: 0.15)) {
                            proxy.scrollTo("LOG_BOTTOM", anchor: .bottom)
                        }
                    }
                }
            }
            .padding(6)
        }
        .frame(maxHeight: .infinity)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(highContrastBorder, lineWidth: viewModel.isAccessibilityMode ? 3 : 0)
        )
    }

    private var footerInstructions: some View {
        Text("1. Connect Android tablet via USB  2. Select serial & click 'Setup Kiosk'  3. Require 'Setup Complete'")
            .font(.system(size: 10 * scale))
            .italic()
            .foregroundColor(.secondary)
    }
}
