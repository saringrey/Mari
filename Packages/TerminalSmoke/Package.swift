// swift-tools-version:6.0
import PackageDescription

// Headless PTY smoke tests for the vendored SwiftTerm engine + MariCore
// terminal helpers. Run with: cd Packages/TerminalSmoke && swift test
let package = Package(
    name: "TerminalSmoke",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(path: "../SwiftTerm"),
        .package(path: "../MariCore"),
    ],
    targets: [
        .testTarget(
            name: "TerminalSmokeTests",
            dependencies: [
                .product(name: "SwiftTerm", package: "SwiftTerm"),
                .product(name: "MariCore", package: "MariCore"),
            ],
            path: "Tests/TerminalSmokeTests"
        ),
    ]
)