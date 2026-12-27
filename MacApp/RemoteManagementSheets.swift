import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

struct RemoteMgmtIntroSheet: View {
    @ObservedObject var viewModel: KioskViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Remote Management Setup")
                .font(.title2.bold())

            Text(
                "Android Management API lets you manage the tablet remotely through a web dashboard.\n\n"
                + "Prerequisites:\n"
                + "• A Google account (for the admin console)\n"
                + "• The tablet will be factory reset\n"
                + "• Internet access on the tablet\n\n"
                + "This is optional — local USB ADB provisioning works without it."
            )
            .font(.body)

            HStack {
                Button("Open Android Enterprise Console") {
                    viewModel.openEnterpriseConsole()
                }
                Spacer()
            }

            Divider()

            HStack {
                Button("Cancel", role: .cancel) {
                    viewModel.activeSheet = nil
                }
                Spacer()
                Button("Enter Enrollment Token") {
                    viewModel.advanceToTokenEntry()
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("remoteIntroContinueButton")
            }
        }
        .padding(22)
        .frame(width: 480)
    }
}

struct RemoteMgmtTokenSheet: View {
    @ObservedObject var viewModel: KioskViewModel
    @State private var tokenInput: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Enter Enrollment Token")
                .font(.title2.bold())

            Text("Paste the enrollment token from the console (starts with 'afw#setup' or is a long alphanumeric code):")
                .font(.subheadline)
                .foregroundColor(.secondary)

            TextField("afw#setup...", text: $tokenInput)
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
                .accessibilityIdentifier("enrollmentTokenField")

            Divider()

            HStack {
                Button("Cancel", role: .cancel) {
                    viewModel.appendLog("Setup cancelled.")
                    viewModel.activeSheet = nil
                }
                Spacer()
                Button("Continue to Reset Confirmation") {
                    viewModel.submitRemoteToken(tokenInput)
                }
                .buttonStyle(.borderedProminent)
                .disabled(tokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("enrollmentTokenSubmitButton")
            }
        }
        .padding(22)
        .frame(width: 480)
    }
}

struct RemoteMgmtQRCodeSheet: View {
    let token: String
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Text("Scan This QR Code")
                .font(.title2.bold())

            Text(
                "After the tablet reboots to the setup screen:\n"
                + "Tap the welcome text 6 times, then scan this QR code."
            )
            .multilineTextAlignment(.center)
            .font(.subheadline)
            .foregroundColor(.secondary)

            if let image = QRCodeGenerator.makeImage(from: token, dimension: 240) {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 240, height: 240)
                    .padding(10)
                    .background(Color.white)
                    .cornerRadius(8)
                    .accessibilityLabel("Enrollment QR Code")
                    .accessibilityIdentifier("enrollmentQRCodeImage")
            } else {
                Text("Could not render QR code. Enter token manually.")
                    .foregroundColor(.red)
            }

            Text("Token: \(token.prefix(36))\(token.count > 36 ? "…" : "")")
                .font(.system(.caption, design: .monospaced))
                .foregroundColor(.secondary)

            HStack {
                Button("Copy Token") {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(token, forType: .string)
                }
                Spacer()
                Button("Close") {
                    onClose()
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("enrollmentQRCloseButton")
            }
        }
        .padding(22)
        .frame(width: 380)
    }
}

enum QRCodeGenerator {
    private static let context = CIContext()

    static func makeImage(from text: String, dimension: CGFloat) -> NSImage? {
        guard let data = text.data(using: .utf8) else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let outputImage = filter.outputImage else { return nil }
        let extent = outputImage.extent
        let scaleX = dimension / max(extent.width, 1)
        let scaleY = dimension / max(extent.height, 1)
        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: dimension, height: dimension))
    }
}
