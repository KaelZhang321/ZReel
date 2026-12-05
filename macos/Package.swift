// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ZReel",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "ZReelCore", targets: ["ZReelCore"]),
        .executable(name: "ZReel", targets: ["ZReelApp"])
    ],
    dependencies: [
        // Phase 1 MVP: Uncomment to attach KSPlayer & GRDB.swift
        // .package(url: "https://github.com/kingslay/KSPlayer.git", from: "2.5.0"),
        // .package(url: "https://github.com/groue/GRDB.swift.git", from: "6.29.0"),
    ],
    targets: [
        .target(
            name: "ZReelCore",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(
            name: "ZReelApp",
            dependencies: ["ZReelCore"]
        ),
        .testTarget(
            name: "ZReelCoreTests",
            dependencies: ["ZReelCore"]
        )
    ]
)
