// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "KioskManagerMacOS",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "KioskCore", targets: ["KioskCore"]),
        .executable(name: "kiosk-cli", targets: ["kiosk-cli"])
    ],
    targets: [
        .target(
            name: "KioskCore",
            path: "Sources/KioskCore"
        ),
        .executableTarget(
            name: "kiosk-cli",
            dependencies: ["KioskCore"],
            path: "Sources/kiosk-cli"
        ),
        .testTarget(
            name: "KioskCoreTests",
            dependencies: ["KioskCore"],
            path: "tests/KioskCoreTests"
        )
    ]
)
