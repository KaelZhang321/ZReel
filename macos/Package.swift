// swift-tools-version: 5.9
import Foundation
import PackageDescription

let enableKSPlayer = ProcessInfo.processInfo.environment["ZREEL_ENABLE_KSPLAYER"] == "1"

var packageDependencies: [Package.Dependency] = []
var coreDependencies: [Target.Dependency] = []

if enableKSPlayer {
    packageDependencies.append(
        .package(url: "https://github.com/kingslay/KSPlayer.git", from: "2.3.4")
    )
    coreDependencies.append(.product(name: "KSPlayer", package: "KSPlayer"))
}

let package = Package(
    name: "ZReel",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "ZReelCore", targets: ["ZReelCore"]),
        .executable(name: "ZReel", targets: ["ZReelApp"])
    ],
    dependencies: packageDependencies,
    targets: [
        .target(
            name: "ZReelCore",
            dependencies: coreDependencies,
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedLibrary("z")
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
