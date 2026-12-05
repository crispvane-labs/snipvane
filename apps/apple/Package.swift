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
        .testTarget(
            name: "TextExpanderAppleCoreTests",
            dependencies: ["TextExpanderAppleCore", "TextExpanderAppleUI"],
            path: "Tests/TextExpanderAppleCoreTests"
        ),
    ]
)
