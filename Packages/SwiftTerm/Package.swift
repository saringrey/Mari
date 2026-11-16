// swift-tools-version:6.2
// Vendored from https://github.com/migueldeicaza/SwiftTerm tag v1.99.3
// (commit 282c3c3a932b55c129628876b70f37d993af1615). See PATCHES.md.
// Trimmed to the macOS/iOS library + build-info plugin; upstream executables,
// tests, WASM/Embedded traits, and non-Apple graphics dependencies removed.

import PackageDescription

let package = Package(
    name: "SwiftTerm",
    platforms: [
        .iOS(.v14),
        .macOS(.v11),
        .tvOS(.v13),
        .visionOS(.v1)
    ],
    products: [
        .library(name: "SwiftTerm", targets: ["SwiftTerm"])
    ],
    targets: [
        .target(
            name: "SwiftTerm",
            path: "Sources/SwiftTerm",
            exclude: [
                "Mac/README.md",
                "Apple/Metal/Shaders.metal",
            ],
            plugins: [
                .plugin(name: "SwiftTermBuildInfoPlugin")
            ]
        ),
        .executableTarget(
            name: "SwiftTermBuildInfoGenerator",
            path: "Sources/SwiftTermBuildInfoGenerator"
        ),
        .plugin(
            name: "SwiftTermBuildInfoPlugin",
            capability: .buildTool(),
            dependencies: ["SwiftTermBuildInfoGenerator"]
        ),
    ]
)