// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "ProcessScope",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "ProcessScope", targets: ["ProcessScope"]),
        .library(name: "ProcessCore", targets: ["ProcessCore"])
    ],
    targets: [
        .target(
            name: "CProcessProbe",
            path: "Sources/CProcessProbe",
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("include")
            ]
        ),
        .target(
            name: "ProcessCore",
            dependencies: ["CProcessProbe"],
            path: "Sources/ProcessCore"
        ),
        .executableTarget(
            name: "ProcessScope",
            dependencies: ["ProcessCore"],
            path: "Sources/ProcessScope"
        ),
        .testTarget(
            name: "ProcessCoreTests",
            dependencies: ["ProcessCore", "CProcessProbe"],
            path: "Tests/ProcessCoreTests"
        ),
        .testTarget(
            name: "ProcessScopeTests",
            dependencies: ["ProcessScope", "ProcessCore"],
            path: "Tests/ProcessScopeTests"
        )
    ],
    swiftLanguageVersions: [.v5]
)
