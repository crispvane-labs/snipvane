// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TextExpanderApple",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
        .visionOS(.v1),
    ],
    products: [
        .library(
            name: "TextExpanderAppleCore",
            targets: ["TextExpanderAppleCore"]
        ),
        .library(
            name: "TextExpanderAppleUI",
            targets: ["TextExpanderAppleUI"]
        ),
        .executable(
            name: "SnipVane",
            targets: ["SnipVaneMacApp"]
        ),
    ],
    targets: [
        .target(
            name: "TextExpanderAppleCore",
            path: "Sources/TextExpanderAppleCore",
            resources: [
                .copy("Resources/PrivacyInfo.xcprivacy"),
            ]
        ),
        .target(
            name: "TextExpanderAppleUI",
            dependencies: ["TextExpanderAppleCore"],
            path: "Sources/TextExpanderAppleUI"
        ),
        .executableTarget(
            name: "SnipVaneMacApp",
            dependencies: ["TextExpanderAppleCore", "TextExpanderAppleUI"],
            path: "Sources/SnipVaneMacApp"
        ),
        .testTarget(
            name: "TextExpanderAppleCoreTests",
            dependencies: ["TextExpanderAppleCore", "TextExpanderAppleUI"],
            path: "Tests/TextExpanderAppleCoreTests"
        ),
        .testTarget(
            name: "SnipVaneMacAppTests",
            dependencies: ["SnipVaneMacApp", "TextExpanderAppleCore", "TextExpanderAppleUI"],
            path: "Tests/SnipVaneMacAppTests"
        ),
    ]
)
