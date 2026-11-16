# Vendored SwiftTerm — provenance and patches

Upstream: https://github.com/migueldeicaza/SwiftTerm
Tag: `v1.99.3` (commit `282c3c3a932b55c129628876b70f37d993af1615`), MIT license (see LICENSE).
Vendored: 2026-11-14.

## Why vendored

The upstream tag does not compile with the Swift 6.4 toolchain (Xcode 27 beta):
`ByteRunScanner.swift`'s `#if compiler(>=6.4)` branch calls
`RawSpan.load(fromByteOffset:as: SIMD16<UInt8>.self)`, but in Swift 6.4 that
method requires `ConvertibleFromBytes`, which `SIMD16<UInt8>` does not conform
to. Upstream CI builds with older toolchains where the branch is excluded.

## Patches

1. `Sources/SwiftTerm/ByteRunScanner.swift` — the three `vectorScan*` functions
   in the `compiler(>=6.4)` branch now use `withUnsafeBufferPointer` +
   `UnsafeRawPointer.loadUnaligned`, identical to upstream's own
   `compiler(<6.4)` fallback branch. Semantics and SIMD comparisons unchanged.

2. `Package.swift` — rewritten minimal manifest: library + build-info plugin
   only. Removed upstream's executables (termcast, SwiftTermFuzz), test targets,
   WASM/Embedded trait machinery, and the non-Apple `swift-png` dependency
   (platform-gated to Linux/Windows/WASI/Android upstream; never used on Apple
   platforms). Corresponding source directories were removed from Sources/.

## Updating

Re-vendor from a newer upstream tag, re-apply patch 1 if the scanner still uses
`RawSpan.load` with SIMD vectors, and re-run `swift build` + the app build.