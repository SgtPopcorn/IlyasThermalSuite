// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "IlyasThermalSuite",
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
            name: "IlyasThermalSuite",
            dependencies: ["CSensors"],
            path: "Sources/IlyasThermalSuite",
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
