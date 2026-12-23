// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "LUFSBar",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "LUFSBarCore",
            targets: ["LUFSBarCore"]
        ),
        .executable(
            name: "LUFSBar",
            targets: ["LUFSBarApp"]
        )
    ],
    targets: [
        .target(
            name: "LUFSBarCore",
            path: "Sources/LUFSBarCore"
        ),
        .executableTarget(
            name: "LUFSBarApp",
            dependencies: ["LUFSBarCore"],
            path: "Sources/LUFSBarApp",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox")
            ]
        ),
        .testTarget(
            name: "LUFSBarCoreTests",
            dependencies: ["LUFSBarCore"],
            path: "Tests/LUFSBarCoreTests"
        )
    ]
)
