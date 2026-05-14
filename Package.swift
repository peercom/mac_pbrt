// swift-tools-version: 6.2
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "mac_pbrt",
    platforms: [.macOS(.v26)],
    products: [
        .library(
            name: "RayLoom_Core",
            targets: ["RayLoom_Core"]
        ),
        .library(
            name: "RayLoom_ArchitectKit",
            targets: ["RayLoom_ArchitectKit"]
        ),
        .executable(
            name: "RayLoom_Architect",
            targets: ["RayLoom_Architect"]
        ),
    ],
    targets: [
        .target(
            name: "RayLoom_Core"
        ),
        .target(
            name: "RayLoom_DracoBridge",
            publicHeadersPath: "include",
            cxxSettings: [
                .unsafeFlags(["-IThirdParty/draco-install/include"])
            ],
            linkerSettings: [
                .unsafeFlags(["-LThirdParty/draco-install/lib", "-ldraco", "-lc++"])
            ]
        ),
        .target(
            name: "RayLoom_ArchitectKit",
            dependencies: ["RayLoom_Core", "RayLoom_DracoBridge"]
        ),
        .executableTarget(
            name: "RayLoom_Architect",
            dependencies: ["RayLoom_ArchitectKit"],
            resources: [
                .process("Resources")
            ]
        ),
        // Targets are the basic building blocks of a package, defining a module or a test suite.
        // Targets can depend on other targets in this package and products from dependencies.
        .executableTarget(
            name: "mac_pbrt",
            exclude: [
                "Shaders"
            ],
            resources: [
                .process("Resources")
            ]
        ),
        .testTarget(
            name: "mac_pbrtTests",
            dependencies: ["mac_pbrt"]
        ),
        .testTarget(
            name: "RayLoom_ArchitectKitTests",
            dependencies: ["RayLoom_ArchitectKit"]
        ),
    ]
)
