// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "GMS",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "GMSDaemon", targets: ["GMSDaemon"]),
        .executable(name: "gms-cli", targets: ["gms-cli"]),
        .library(name: "GMSDaemonCore", targets: ["GMSDaemonCore"]),
        .library(name: "SharedProtocol", targets: ["SharedProtocol"])
    ],
    targets: [
        .target(name: "CTerminal"),
        .target(name: "GMSConsole", dependencies: ["CTerminal"]),
        .target(name: "GMSManagement", dependencies: ["SharedProtocol"]),
        .target(
            name: "CPrivateBridge",
            path: "Sources/CPrivateBridge",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("Foundation"),
                .linkedFramework("CoreGraphics")
            ]
        ),
        .target(
            name: "SharedProtocol",
            path: "Sources/SharedProtocol"
        ),
        .target(
            name: "GMSDaemonCore",
            dependencies: [
                "CPrivateBridge",
                "SharedProtocol"
            ],
            path: "Sources/GMSDaemonCore",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Security"),
                .linkedFramework("OpenDirectory"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon")
            ]
        ),
        .executableTarget(
            name: "GMSDaemon",
            dependencies: [
                "GMSConsole",
                "GMSManagement",
                "GMSDaemonCore",
                "SharedProtocol",
                "CPrivateBridge"
            ],
            path: "Sources/GMSDaemon"
        ),
        .executableTarget(
            name: "gms-cli",
            dependencies: [
                "GMSConsole", "GMSManagement",
                "SharedProtocol"
            ],
            path: "Sources/MacGUI"
        ),
        .testTarget(
            name: "GMSTests",
            dependencies: [
                "GMSConsole", "GMSManagement",
                "GMSDaemonCore",
                "SharedProtocol",
                "CPrivateBridge"
            ],
            path: "Tests/GMSTests"
        )
    ]
)
