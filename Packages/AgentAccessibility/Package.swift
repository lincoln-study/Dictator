// swift-tools-version:5.5

import Foundation
import PackageDescription

#if os(macOS)
let portableOnly = ProcessInfo.processInfo.environment["LOOM_PORTABLE"] == "1"
#else
let portableOnly = true
#endif
let macPackages: [Package.Dependency] = portableOnly ? [] : [.package(name: "PlatformMac", path: "../../../../packages/PlatformMac")]
let macProducts: [Target.Dependency] = portableOnly ? [] : [.product(name: "PlatformMac", package: "PlatformMac")]

let package = Package(
    name: "AgentAccessibility",
    platforms: [.macOS(.v10_13)],
    products: [
        .library(name: "AgentAccessibility", targets: ["AgentAccessibility"]),
    ],
    dependencies: [
        .package(name: "PlatformServices", path: "../../../../packages/PlatformServices"),
        .package(name: "SharedCore", path: "../../../../packages/SharedCore"),
    ] + macPackages,
    targets: [
        .target(
            name: "AgentAccessibility",
            dependencies: [
                .product(name: "PlatformServices", package: "PlatformServices"),
                .product(name: "SharedCore", package: "SharedCore"),
            ],
            path: "Sources/AgentAccessibility"),
        .testTarget(
            name: "AgentAccessibilityTests",
            dependencies: [
                "AgentAccessibility",
                .product(name: "PlatformServices", package: "PlatformServices"),
            ] + macProducts,
            path: "Tests/AgentAccessibilityTests"),
    ]
)
