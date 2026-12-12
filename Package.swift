// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "GwydionKit",
    defaultLocalization: "en",
    platforms: [
        .iOS(.v26),
        .macOS(.v26),
    ],
    products: [
        .library(name: "GwydionCore", targets: ["GwydionCore"]),
        .library(name: "GwydionStorage", targets: ["GwydionStorage"]),
        .library(name: "GwydionNetworking", targets: ["GwydionNetworking"]),
        .library(name: "GwydionConnectors", targets: ["GwydionConnectors"]),
        .library(name: "GwydionEditions", targets: ["GwydionEditions"]),
        .library(name: "GwydionDesignSystem", targets: ["GwydionDesignSystem"]),
        .library(name: "GwydionWebSpaces", targets: ["GwydionWebSpaces"]),
        .library(name: "GwydionFeatures", targets: ["GwydionFeatures"]),
    ],
    targets: [
        .target(
            name: "GwydionCore",
            path: "Packages/GwydionCore/Sources",
            // English (development) + Danish strings; each package resolves its own via `bundle: .module`.
            resources: [.process("Localizable.xcstrings")]
        ),
        .target(
            name: "GwydionStorage",
            dependencies: ["GwydionCore"],
            path: "Packages/GwydionStorage/Sources",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .target(
            name: "GwydionNetworking",
            dependencies: ["GwydionCore"],
            path: "Packages/GwydionNetworking/Sources",
            resources: [.process("Localizable.xcstrings")]
        ),
        .target(
            name: "GwydionConnectors",
            dependencies: ["GwydionCore", "GwydionNetworking"],
            path: "Packages/GwydionConnectors/Sources",
            resources: [.process("Localizable.xcstrings")]
        ),
        .target(
            name: "GwydionEditions",
            dependencies: ["GwydionCore"],
            path: "Packages/GwydionEditions/Sources",
            resources: [.process("Localizable.xcstrings")]
        ),
        .target(
            name: "GwydionDesignSystem",
            dependencies: ["GwydionCore"],
            path: "Packages/GwydionDesignSystem/Sources",
            // Media.xcassets: the owner's glass mark and the composed app icon (issue #40).
            resources: [.process("Localizable.xcstrings"), .process("Media.xcassets")]
        ),
        .target(
            // Experimental web spaces (ADR-0006): isolated WKWebView surfaces, one persistent website data
            // store each. The only package allowed to import WebKit.
            name: "GwydionWebSpaces",
            dependencies: ["GwydionCore", "GwydionDesignSystem"],
            path: "Packages/GwydionWebSpaces/Sources",
            resources: [.process("Localizable.xcstrings")]
        ),
        .target(
            name: "GwydionFeatures",
            dependencies: [
                "GwydionCore",
                "GwydionStorage",
                "GwydionNetworking",
                "GwydionConnectors",
                "GwydionEditions",
                "GwydionDesignSystem",
                "GwydionWebSpaces",
            ],
            path: "Packages/GwydionFeatures/Sources",
            resources: [.process("Localizable.xcstrings")]
        ),
        .testTarget(
            name: "GwydionCoreTests",
            dependencies: ["GwydionCore"],
            path: "Packages/GwydionCore/Tests"
        ),
        .testTarget(
            name: "GwydionStorageTests",
            dependencies: ["GwydionStorage", "GwydionCore"],
            path: "Packages/GwydionStorage/Tests"
        ),
        .testTarget(
            name: "GwydionNetworkingTests",
            dependencies: ["GwydionNetworking", "GwydionCore"],
            path: "Packages/GwydionNetworking/Tests"
        ),
        .testTarget(
            name: "GwydionConnectorsTests",
            dependencies: ["GwydionConnectors", "GwydionNetworking", "GwydionCore"],
            path: "Packages/GwydionConnectors/Tests"
        ),
        .testTarget(
            name: "GwydionEditionsTests",
            dependencies: ["GwydionEditions", "GwydionStorage", "GwydionConnectors", "GwydionNetworking", "GwydionCore"],
            path: "Packages/GwydionEditions/Tests"
        ),
        .testTarget(
            name: "GwydionFeaturesTests",
            dependencies: ["GwydionFeatures", "GwydionConnectors", "GwydionNetworking", "GwydionStorage", "GwydionCore"],
            path: "Packages/GwydionFeatures/Tests"
        ),
        .testTarget(
            name: "GwydionWebSpacesTests",
            dependencies: ["GwydionWebSpaces", "GwydionCore"],
            path: "Packages/GwydionWebSpaces/Tests"
        ),
    ],
    swiftLanguageModes: [.v6]
)
