// swift-tools-version:5.5

import Foundation
import PackageDescription

#if os(macOS)
let portableOnly = ProcessInfo.processInfo.environment["LOOM_PORTABLE"] == "1"
#else
let portableOnly = true
#endif
let images: [Target.Dependency] = portableOnly ? [.product(name: "ImageDecodeXPC", package: "ImageDecodeXPC")] : []
let macPackages: [Package.Dependency] = portableOnly ? [] : [.package(name: "PlatformMac", path: "../../../../packages/PlatformMac")]
let macProducts: [Target.Dependency] = portableOnly ? [] : [.product(name: "ImageDecodeServer", package: "ImageDecodeXPC"), .product(name: "PlatformMac", package: "PlatformMac")]

let deps: [(String, String)] = [
    ("DocumentXPC", "../../../../packages/DocumentXPC"),
    ("TelegramContext", "../../../../packages/TelegramContext"),
    ("AgentAccessibility", "../AgentAccessibility"),
    ("LockdownMode", "../../../../packages/LockdownMode"),
    ("PlatformServices", "../../../../packages/PlatformServices"),
    ("TelegramLinks", "../../../../packages/TelegramLinks"),
]

let package = Package(
    name: "LocalAgent",
    platforms: [.macOS(.v10_13)],
    products: [
        .library(name: "LocalAgent", targets: ["LocalAgent"]),
    ],
    dependencies: [
        .package(name: "BoundedInflate", path: "../../../../packages/BoundedInflate"),
        .package(name: "LoomTelegramAPI", path: "../../../../packages/LoomTelegramAPI"),
        .package(name: "SharedCore", path: "../../../../packages/SharedCore"),
        .package(name: "HiddenChats", path: "../../../../packages/HiddenChats"),
        .package(name: "ImageDecodeXPC", path: "../../../../packages/ImageDecodeXPC"),
        .package(name: "Loom", path: "../../../../packages/Loom"),
    ] + deps.map { .package(name: $0.0, path: $0.1) } + macPackages,
    targets: [
        .target(
            name: "LocalAgent",
            dependencies: [
                .product(name: "SharedCore", package: "SharedCore"),
                .product(name: "HiddenChats", package: "HiddenChats"),
                .product(name: "ContentDigest", package: "BoundedInflate"),
                .product(name: "TextDetection", package: "LoomTelegramAPI"),
                .product(name: "LoomAssetWire", package: "Loom"),
            ] + images + deps.map { .product(name: $0.0, package: $0.0, condition: nil) },
            path: "Sources/LocalAgent",
            exclude: ["Resources/telegram-tools.json"],
            resources: [.copy("Resources/harness-marker.txt")]),
        .testTarget(
            name: "LocalAgentTests",
            dependencies: [
                "LocalAgent",
                .product(name: "SharedCore", package: "SharedCore"),
                .product(name: "TelegramContext", package: "TelegramContext"),
                .product(name: "ContentDigest", package: "BoundedInflate"),
                .product(name: "PlatformServices", package: "PlatformServices"),
                .product(name: "TextDetection", package: "LoomTelegramAPI"),
            ] + images + macProducts,
            path: "Tests/LocalAgentTests"),
    ]
)
