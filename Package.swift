// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "FileIntakeNative",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "TidyFolder", targets: ["FileIntakeNativeApp"])
    ],
    targets: [
        .target(
            name: "FileIntakeNativeCore",
            path: "Sources/FileIntakeNativeCore"
        ),
        .target(
            name: "FileIntakeNativeActions",
            dependencies: ["FileIntakeNativeCore"],
            path: "Sources/FileIntakeNativeActions"
        ),
        .executableTarget(
            name: "FileIntakeNativeApp",
            dependencies: [
                "FileIntakeNativeCore",
                "FileIntakeNativeActions"
            ],
            path: "Sources/FileIntakeNativeApp"
        ),
        .testTarget(
            name: "FileIntakeNativeTests",
            dependencies: ["FileIntakeNativeCore", "FileIntakeNativeActions", "FileIntakeNativeApp"]
        )
    ]
)
