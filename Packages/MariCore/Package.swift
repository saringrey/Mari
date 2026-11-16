// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MariCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "MariCore", targets: ["MariCore"]),
    ],
    targets: [
        .target(
            name: "MariCore",
            path: "Sources/MariCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .testTarget(
            name: "MariCoreTests",
            dependencies: ["MariCore"],
            path: "Tests/MariCoreTests"
        ),
    ]
)