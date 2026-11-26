// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "M1ThermalStats",
    platforms: [
        .macOS(.v14)
    ],
    targets: [
        .target(
            name: "CSensors",
            path: "Sources/CSensors",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation")
            ]
        ),
        .executableTarget(
            name: "M1ThermalStats",
            dependencies: ["CSensors"],
            path: "Sources/M1ThermalStats",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI")
            ]
        )
    ]
)
