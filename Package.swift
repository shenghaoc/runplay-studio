// swift-tools-version:6.4
import PackageDescription

// Remote dependencies, exact-pinned; bumps are manual, reviewable edits.
let remoteDependencies: [Package.Dependency] = [
    // A version bump MUST re-check the ZIP64 local-header-offset defect pinned by
    // AppleHealthArchiveServiceTests.testZip64OffsetSentinelArchiveIsRefusedBecauseZIPFoundationListsNoEntries:
    // 0.9.20's Entry.CentralDirectoryStructure.effectiveRelativeOffsetOfLocalHeader
    // (Entry.swift:311) reads the ZIP64 extra field only when the offset is > 0, so
    // an archive whose first entry stores offset 0 there lists zero entries.
    .package(url: "https://github.com/weichsel/ZIPFoundation", exact: "0.9.20"),
    // Garmin's official FIT SDK, used unmodified under the FIT Protocol License
    // (docs/rulings.md#garmin-fit-sdk). It brings apple/swift-collections,
    // which Package.resolved pins.
    .package(url: "https://github.com/garmin/fit-swift-sdk", exact: "21.223.0"),
]

// User-facing strings live in one String Catalog per Swift module
// (`<Module>/Localization/Localizable.xcstrings`), compiled into that module's
// resource bundle. Each catalog is named as a file, never through a directory
// rule: a directory resource is copied verbatim, and an uncompiled catalog
// resolves nothing. Catalogs compile with Xcode's xcstringstool.

/// Warnings are errors in the Swift targets we own. This lives in the manifest, not in a command-line
/// `-Xswiftc -warnings-as-errors`: that flag reaches every target, dependencies
/// included, and SwiftPM compiles dependencies with `-suppress-warnings`, which
/// swift-build on Swift 6.3 rejects as a conflicting option. A manifest setting
/// applies to our targets only, and gates every `swift build` and `swift test`.
let strictWarnings: [SwiftSetting] = [
    .treatAllWarnings(as: .error),
]

let targets: [Target] = [
    // Pure Swift computational engine. Core calls each kernel through its
    // adapter in RunPlayCore/Sources/Engine, one engine call per production
    // operation. Swift standard library and Apple system frameworks only: no
    // I/O or third-party dependencies.
    .target(
        name: "RunPlayEngine",
        path: "RunPlayEngine/Sources",
        swiftSettings: [.strictMemorySafety()] + strictWarnings
    ),
    // Test-only parity primitives shared by the engine and Core suites.
    .target(
        name: "RunPlayEngineTestSupport",
        path: "RunPlayEngine/TestSupport",
        swiftSettings: strictWarnings
    ),
    .testTarget(
        name: "RunPlayEngineTests",
        dependencies: ["RunPlayEngine", "RunPlayEngineTestSupport"],
        path: "RunPlayEngine/Tests",
        swiftSettings: strictWarnings
    ),
    // Core: Foundation and the Apple frameworks that need no UI.
    // RunPlayEngine is imported with `internal import`; engine types never
    // appear in public RunPlayCore APIs.
    .target(
        name: "RunPlayCore",
        dependencies: ["RunPlayEngine"],
        path: "RunPlayCore/Sources",
        resources: [.process("../Localization/Localizable.xcstrings")],
        swiftSettings: strictWarnings
    ),
    // Core-only tests.
    .testTarget(
        name: "RunPlayCoreTests",
        dependencies: ["RunPlayCore", "RunPlayEngineTestSupport"],
        path: "RunPlayCore/Tests/RunPlayCoreTests",
        resources: [
            .process("Fixtures")
        ],
        swiftSettings: strictWarnings
    ),
    // macOS non-UI platform layer: AppKit value types, MapKit, ImageIO,
    // and Combine are allowed; SwiftUI, Charts, and presentation code are not.
    // ZIP access is confined here — never imported by RunPlayCore.
    // This target must not import RunPlayEngine.
    .target(
        name: "RunPlayPlatform",
        dependencies: [
            "RunPlayCore",
            .product(name: "ZIPFoundation", package: "ZIPFoundation"),
            .product(name: "FITSwiftSDK", package: "fit-swift-sdk"),
        ],
        path: "RunPlayPlatform/Sources",
        resources: [
            .process("../Localization/Localizable.xcstrings")
        ],
        swiftSettings: strictWarnings
    ),
    // Test-only FIT fixture support shared by the Platform and Studio suites.
    .target(
        name: "RunPlayFITTestSupport",
        path: "RunPlayPlatform/TestSupport",
        swiftSettings: strictWarnings
    ),
    .testTarget(
        name: "RunPlayPlatformTests",
        dependencies: ["RunPlayCore", "RunPlayPlatform", "RunPlayFITTestSupport"],
        path: "RunPlayPlatform/Tests/RunPlayPlatformTests",
        // `Fixtures` holds one generated archive plus the script that wrote it.
        // Copied rather than processed so the bytes are exactly what the
        // generator produced.
        resources: [
            .copy("Fixtures")
        ],
        swiftSettings: strictWarnings
    ),
]

let products: [Product] = [
    .library(name: "RunPlayCore", targets: ["RunPlayCore"]),
    .library(name: "RunPlayPlatform", targets: ["RunPlayPlatform"]),
    .library(name: "RunPlayFITTestSupport", targets: ["RunPlayFITTestSupport"]),
]

let package = Package(
    name: "RunPlayStudio",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v27),
    ],
    products: products,
    dependencies: remoteDependencies,
    targets: targets,
    swiftLanguageModes: [.v6]
)
