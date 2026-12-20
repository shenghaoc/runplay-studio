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
    // Test-only image snapshots and numerical tolerance helpers. Neither is
    // linked into RunPlayCore or the RunPlayStudio app target.
    .package(url: "https://github.com/pointfreeco/swift-snapshot-testing", exact: "1.19.7"),
    .package(url: "https://github.com/apple/swift-numerics", exact: "1.1.1"),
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
    // Core: domain logic, persistence, import, export and the computational
    // kernels (RunPlayCore/Sources/Kernels), on Foundation and the Apple
    // frameworks that need no UI. ZIP access and the FIT SDK live here.
    .target(
        name: "RunPlayCore",
        dependencies: [
            .product(name: "ZIPFoundation", package: "ZIPFoundation"),
            .product(name: "FITSwiftSDK", package: "fit-swift-sdk"),
        ],
        path: "RunPlayCore/Sources",
        resources: [.process("../Localization/Localizable.xcstrings")],
        swiftSettings: [.strictMemorySafety()] + strictWarnings
    ),
    .testTarget(
        name: "RunPlayCoreTests",
        dependencies: [
            "RunPlayCore",
            "RunPlayFITTestSupport",
            .product(name: "FITSwiftSDK", package: "fit-swift-sdk"),
            .product(name: "SnapshotTesting", package: "swift-snapshot-testing"),
            .product(name: "RealModule", package: "swift-numerics"),
        ],
        path: "RunPlayCore/Tests/RunPlayCoreTests",
        // `Fixtures` holds one generated archive plus the script that wrote it.
        // Copied rather than processed so the bytes are exactly what the
        // generator produced.
        resources: [
            .copy("Fixtures")
        ],
        swiftSettings: strictWarnings
    ),
    // Test-only FIT fixture support shared by the Core and Studio suites.
    .target(
        name: "RunPlayFITTestSupport",
        path: "RunPlayCore/TestSupport/FIT",
        swiftSettings: strictWarnings
    ),
    // Test-only snapshot support re-exported to the Xcode-hosted Studio tests.
    // The app and Core targets never link this product.
    .target(
        name: "RunPlayTestSupport",
        dependencies: [
            .product(name: "SnapshotTesting", package: "swift-snapshot-testing"),
        ],
        path: "RunPlayCore/TestSupport/Snapshot",
        swiftSettings: strictWarnings
    ),
]

let products: [Product] = [
    .library(name: "RunPlayCore", targets: ["RunPlayCore"]),
    .library(name: "RunPlayFITTestSupport", targets: ["RunPlayFITTestSupport"]),
    .library(name: "RunPlayTestSupport", targets: ["RunPlayTestSupport"]),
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
