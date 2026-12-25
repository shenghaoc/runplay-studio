# RunPlay Studio — Architecture

## Data Flow

```
Import File → Importer → RouteQualityProcessor → Normalized Route + Diagnostics
                                                ↓
                              WorkoutAnalysisContext
                              ├── WorkoutTimeline
                              └── ElevationProfile
                                        ↓
              Analyzer → Summary / Splits / Highlights → Workout Library
                 ├── Replay / Comparison / Exports
                 ├── Personal Heatmap (derived library-level aggregation)
                 └── Charts / Route Projection / Route Colouring
```

### Detailed Flow

1. **Import**: The user selects a file (JSON, GPX, TCX, FIT)
2. **Parse**: A format-specific importer parses the raw data
3. **Normalize**: `RouteQualityProcessor` validates fields and removes only strong isolated coordinate outliers. It infers supported recording gaps and normalizes distance. It records distance provenance and quality diagnostics
4. **Correct elevation**: `ElevationProfile` preserves source altitude on each `RoutePoint`. It derives an aligned, gap-safe corrected profile and threshold-confirmed ascent/descent
5. **Build context**: `WorkoutAnalysisContext` owns one immutable profile and a `WorkoutTimeline` built from that same profile
6. **Analyze**: `WorkoutAnalyzer` passes the context to summary, global-distance splits, source-recorded laps (`RecordedLapAnalyzer`), and notable-segment detection. Thus every elevation consumer shares one correction
7. **Persist**: `SwiftDataWorkoutLibraryStore` saves the run's row and its complete `RunWorkout` in one transaction
8. **Control**: `ReplayController` drives an elapsed-clock `PlaybackEngine` whose selected elevation comes from the corrected profile
9. **Render and export**: Charts, route projection/colouring, comparison, and exports consume corrected analysis. Raw imported altitude remains source data. Video export uses an independent `WorkoutVideoReplaySampler` (private `PlaybackEngine`), so live replay state is never mutated. Core owns MapKit map preparation, Core Graphics frames, and AVFoundation encoding. Studio owns the sheet, the save panel and the share menu.

## Module Structure

Dependency direction:

```text
RunPlayStudio → RunPlayCore
```

There are two modules, and the reverse dependency is forbidden
([ruling](rulings.md#two-modules)). `RunPlayCore` is the SwiftPM library
target of [`Package.swift`](../Package.swift);
`RunPlayStudio` is the app target of
[`RunPlayStudio.xcodeproj`](../RunPlayStudio.xcodeproj).

- **RunPlayCore** is the logic library. It contains domain models, `Codable`
  models, Swift errors/diagnostics, actors and concurrency adaptation,
  persistence, file import (`RunPlayCore/Sources/Importers`),
  export, video and map rendering, the macOS services that need no UI, and the
  [computational kernels](#computational-kernels)
  (`RunPlayCore/Sources/Kernels`), which Core calls with its own models.
  Kernel types have `internal` access and must not appear in public
  `RunPlayCore` APIs.
  Core uses the Apple frameworks that need no UI: Core Location for route
  distance ([ruling](rulings.md#apple-frameworks-first)), MapKit snapshots
  (AppKit's `NSAppearance` picks light or dark), Core Graphics and Core Text
  frames, AVFoundation encoding, ImageIO DEM tile decoding, CryptoKit and
  Accelerate array arithmetic
  ([ruling](rulings.md#accelerate-for-array-arithmetic)), plus the exact-pinned
  ZIPFoundation and FIT SDK dependencies. It contains no SwiftUI and no views,
  windows, panels or menus; UI stays in Studio. Core owns route-size
  validation, basic field sanitization, sorting, initial source-segment
  compaction, source-speed validation, diagnostics translation,
  public models, and persistence. For Route-Aware comparison, Core
  builds the compact alignment samples (at most 2,000 per route) and detects
  route direction. It constructs alignment blocks from the returned index path
  and calculates diagnostics and quality. It maintains the in-memory cache and
  task lifecycle and publishes the public alignment models. Use `GeoDistance`
  for Core geodesy stages: it measures distance with Core Location.
- **RunPlayStudio** owns SwiftUI, Charts, app lifecycle, GUI state, and UI
  export. It is not a SwiftPM target: it is the app target of the committed
  Xcode project `RunPlayStudio.xcodeproj`, with its unit tests
  (`RunPlayStudioTests`, hosted by the app) as the project's unit-test target.
  A separate XCUITest target (`RunPlayStudioDemoUITests`) holds the demo
  screenshot capture and the keyboard and menu checks that need the running
  app. They are run by hand, not by the unit-test scheme or CI.
  The project uses the package at the repository root as a local package and
  links its `RunPlayCore` product (the test target also links the test-only
  `RunPlayFITTestSupport` and `RunPlayTestSupport` products). Its build settings live in
  `RunPlayStudio/Configuration/*.xcconfig`, not in `project.xcproj`. Its
  source, catalog and test folders are synchronized folders, so adding or
  removing a file does not change `project.xcproj`. `RunPlayStudio/Resources`
  is a folder reference, copied as `Contents/Resources/Resources`. Studio's
  resources and catalog are in `Bundle.main`. No project generator is used.
  Studio is an Xcode app target outside the package, so any Core member
  Studio uses must be `public`, never `package`.

```
RunPlayCore/                   # The logic library (no SwiftUI, no views)
├── Localization/              # RunPlayCore's String Catalog
├── Sources/
│   ├── Models/                # Data structures (RunWorkout, RoutePoint, etc.)
│   ├── Accessibility/         # Pure spoken summaries and chart accessibility models
│   ├── Importers/             # File format parsers (JSON, GPX, TCX, FIT, Apple Health)
│   ├── Kernels/               # Computational kernels and their value types (`internal` access)
│   ├── Localization/          # coreLocalized helper
│   ├── QuickLook/             # The Finder preview of a workout file: model, route picture, HTML page
│   └── Services/              # Analysis, comparison, export, map/video rendering, archive import, DEM tiles
├── TestSupport/               # Test-only support for the Core and Studio tests
│   ├── FIT/                   # RunPlayFITTestSupport: FIT fixture support
│   └── Snapshot/              # RunPlayTestSupport: image snapshots
└── Tests/
    └── RunPlayCoreTests/      # The one package test target (kernel tests in Kernels/, Fixtures/ copied as a resource)

RunPlayStudio/                 # macOS app target of RunPlayStudio.xcodeproj (SwiftUI, Swift Charts)
├── Sources/                   # Synchronized folder: the app target's sources
│   ├── Commands/              # CommandRegistry, focused actions, shortcuts help
│   ├── DemoAssets/            # Debug-only --demo-assets renderer for the README media
│   ├── Localization/          # studioLocalized helper (Bundle.main tables)
│   ├── Models/                # Studio presentation models
│   ├── Services/              # UI-adjacent services (PNG export, saved files, announcements)
│   ├── ViewModels/            # View state management (AppState, ReplayController, PNG/video export)
│   └── Views/                 # SwiftUI views
├── Resources/                 # Folder reference: sample data and fixtures, copied to Contents/Resources/Resources
├── Localization/              # Synchronized folder: Studio's String Catalog, compiled into the main bundle
├── Configuration/             # Build settings (Shared, Debug, Release, app, extension and test xcconfigs)
├── QuickLookExtension/        # The Quick Look preview extension target (RunPlayStudioQuickLook)
│   ├── Sources/               # Synchronized folder: PreviewProvider
│   ├── Localization/          # Synchronized folder: the extension's String Catalog (no keys yet)
│   ├── Info.plist             # NSExtension: preview point, data-based, GPX, TCX and FIT
│   └── RunPlayStudioQuickLook.entitlements   # App Sandbox and read-only file access
├── ThumbnailExtension/        # The Quick Look thumbnail extension target (RunPlayStudioThumbnail)
│   ├── Sources/               # Synchronized folder: ThumbnailProvider (no user-facing text)
│   ├── Info.plist             # NSExtension: thumbnail point, GPX, TCX and FIT
│   └── RunPlayStudioThumbnail.entitlements   # App Sandbox and read-only file access
├── Info.plist                 # The app's Info.plist (version and build from build settings)
└── Tests/
    └── RunPlayStudioTests/    # Synchronized folder: unit tests, hosted by the app

RunPlayStudioDemoUITests/      # XCUITests run by hand (not in CI)
├── Fixtures/                  # Synthetic Apple Health export
└── Sources/                   # Synchronized folder: window capture, keyboard and menu checks

RunPlayStudio.xcodeproj/       # Committed Xcode project (no generator), JSON format (Xcode 27+)
├── project.xcproj             # App, Quick Look preview and thumbnail extensions, unit tests, and UI test target; local package at `.`
├── project.xcworkspace/xcshareddata/swiftpm/Package.resolved   # Xcode's package pins
└── xcshareddata/xcschemes/
    ├── RunPlayStudio.xcscheme              # Shared scheme; Test runs RunPlayStudio.xctestplan
    └── RunPlayStudioDemoScreenshots.xcscheme  # Runs the UI test target

RunPlayStudio.xcworkspace/     # The project and the package root, so Xcode sees both test targets
RunPlayStudio.xctestplan       # RunPlayCoreTests and RunPlayStudioTests, with a throwaway library
```

### Computational kernels

The computational kernels live in `RunPlayCore/Sources/Kernels` and are part
of the `RunPlayCore` module. Every kernel is an `enum` namespace with
`internal` access. The Core service that owns each operation calls its kernel
directly: it builds the kernel's input from its own models, makes the call,
and reads the kernel's result type. There is no conversion layer and no mirror
result type. This section lists the kernels, the contract every kernel
boundary follows, and how each kernel is verified.

| Kernel entry point | Production caller (Core service) |
|---|---|
| `RouteQuality.process`, over Core's `[RoutePoint]` | `RouteQualityProcessor.processGeometry` |
| `ElevationProfileKernel.build` | `ElevationProfile.build` |
| `PersonalHeatmapCoverage.compute` | `PersonalHeatmapBuilder` (samples collected by `PersonalHeatmapRoutes`) |
| `RouteAlignmentDtw.solve` | `ConstrainedDynamicTimeWarpingAligner`, `RouteGroupingMatcher` |
| `SegmentDetection.search` | `SegmentDetector.searchWindows` |
| `RouteMetricScaleBuckets.assign` | `RouteMetricProfileBuilder.assignScaleBucketsInKernel` |
| `DemTilePlanning.plan`, `DemElevationSampling.sample` | `DEMElevationCorrector.sampleRoute` |
| `GeoDistance` primitives (coordinate validation, local-metre projection) | Core services and importers, plus Core Location distance for route quality, comparison projection, route alignment, route grouping and the importers |

Core reads the kernel constants directly: the route input ceiling
(`RouteLimits.maxRouteInputSamples`) and the DEM grid limits
(`DemLimits`).

#### Kernel ownership

Kernels do no I/O, take no third-party dependency, retain no closure, and call
nothing back. They build with strict memory safety as part of `RunPlayCore`,
and only the Core service that owns an operation calls its kernel
([ruling](rulings.md#kernels-inside-core)). Route quality calls `GeoDistance`
directly for Core Location's WGS-84 distance; its optional
`RouteDistanceMeasure` parameter exists only so kernel tests can inject a
spherical haversine
([ruling](rulings.md#apple-frameworks-first)). The kernels provide the route
input value and its sample ceiling, and one kernel per production operation:

- combined route-quality geometry (`RouteQuality`): outlier evidence,
  isolated-point rejection, implicit gap inference, final segment
  compaction, the supplied-distance policy, and normalized cumulative
  distances, in one kernel call per route. Swift Core owns stage-1
  validation and the source-speed checks.
- per-workout personal heatmap coverage (`PersonalHeatmapCoverage`): Web
  Mercator projection, grid-cell quantization, effective-segment gap
  breaking, supercover interval traversal, per-workout cell de-duplication,
  and deterministic cell ordering, in one kernel call per workout per
  adaptive attempt. The kernel returns exactly the cells it found. Core
  owns date filtering, the adaptive resolution loop, cross-workout
  aggregation, the minimum-workout-count filter, and snapshot finalization.
  Core increments the cross-workout dictionary directly from the returned
  cells. The dictionary uses bounded reservation hints, not a product
  limit. `PersonalHeatmapCellID` equality and `Codable` identity remain
  the original X/Y pair.
- the constrained-DTW path solve for Route-Aware comparison and route grouping
  (`RouteAlignmentDtw`): band radius, packed row layout, band-cell budget
  validation, geometry-only point cost, open prefix/suffix seeding,
  constrained transitions with fixed tie priority, consecutive-warp
  capping, endpoint selection, and path reconstruction, in one kernel call
  per alignment attempt.
- the segment and personal-record window searches (`SegmentDetection`):
  fastest 400m, fastest/slowest 1km, biggest climb/descent, and the five
  fixed-distance personal-record windows (fastest 1 mile, 5 km, 10 km, half
  marathon, marathon), in one kernel call per `SegmentDetector` invocation.
  Core owns policy calculation, public `SegmentHighlight` and
  `PersonalRecordWindow` construction, UUIDs, titles, subtitles, final
  range metadata, HR averages, cancellation, diagnostics, and persistence.
- the multi-pass `ElevationProfile` build (`ElevationProfileKernel`):
  source altitude screening, endpoint and isolated spike rejection,
  short-excursion rejection, supported rejected-sample interpolation,
  continuous altitude-run identification, reliable-run classification,
  distance-domain smoothing, cumulative corrected signed change,
  reliable-interval counting, and deadband-confirmed cumulative
  ascent/descent, in one kernel call per profile build. Core owns
  route-point UUIDs, each point's source altitude (DEM or recorded) and the
  continuity break at a switch between them, the public
  `ElevationProfile`/`ElevationProfileSample` models, all distance-query
  APIs, policy ownership, cancellation, diagnostics, and persistence.
- pace, heart-rate and power route-metric scale and bucket finalization
  (`RouteMetricScaleBuckets`): deterministic distance-weighted
  lower/median/upper scale construction, numeric normalization, bucket
  assignment, and numeric summary construction, in one kernel call per
  profile finalization. Equal sort keys keep source order, so an
  equal-weight `+0`/`-0` metric tie has one result.
  Corrected-elevation scale/bucket finalization intentionally stays in
  Swift Core (`RouteMetricScaleBucketSwiftFinalizer`, which makes no kernel
  call). That is mode-owned ownership, not an error-driven fallback
  ([ruling](rulings.md#computations-that-are-not-kernels)). Core
  owns raw pace, heart-rate, and corrected-elevation extraction,
  distance-domain smoothing, scale direction, localized labels, public
  route-metric models, availability and caching, map line coalescing,
  cancellation, diagnostics, UI state, and persistence.
- DEM tile planning and bilinear sampling (`DemTilePlanning`,
  `DemElevationSampling`), in one kernel call each per correction pass. The
  planner lists the exact set of XYZ Web Mercator tiles that bilinear
  samples of a route read. That set includes neighbours within half a pixel
  of a tile edge and across the antimeridian. Coordinates beyond the
  projection limit need no tile. The sampler bilinearly samples
  Core-decoded tile heights at every coordinate. It returns a per-point
  status (sampled, invalid coordinate, outside projection, missing tile,
  implausible height). Both calls share one footprint rule, so sampling
  never reads a tile that planning did not list. Core owns tile
  discovery, file reading and image decoding, the tile budget, elevation
  precedence, public models, cancellation, and persistence. No kernel
  performs file I/O.

`GeoDistance` owns coordinate validation, local-metre projection, the
heatmap's sphere radius, and Core Location distance. Production route quality
calls `GeoDistance.distanceMeters` directly. Every production operation above
is one kernel call; see [Call cardinality](#call-cardinality).

#### Kernel boundary contract

- Core owns every input. The kernel borrows it as a `Span` for one synchronous
  call, retains nothing, and calls nothing back.
- The kernel returns its output by value: an array with exactly the entries it
  produced, or a result struct. A per-sample kernel returns one entry per
  input sample. No kernel takes a caller-owned output buffer, negotiates
  capacity, or asks for a retry.
- A failed call throws the kernel's typed error (`RouteQualityError`,
  `ElevationProfileError`, `PersonalHeatmapCoverageError`,
  `RouteAlignmentDtwError`, `SegmentDetectionError`,
  `RouteMetricScaleBucketError`, `DemTilePlanError`,
  `DemSamplingError`) and returns nothing, so no partial output exists.
- One kernel call occurs per production operation; none occurs per sample,
  row, cell, window, tile, or interval.
- Cancellation is cooperative Core work, checked before and after the kernel
  call and while Core builds the input or reads the output, never inside the
  call.
- Allocation failure is not recoverable in Swift. Core bounds every input
  before the call (`WorkoutImportResourceLimits`, the alignment sample and band-cell
  limits, the DEM tile budget).
- Kernel types have `internal` access, so no kernel type can appear in a
  public `RunPlayCore` signature.

#### Kernel policy

These defaults apply to the kernels. Every kernel boundary also follows the
[kernel boundary contract](#kernel-boundary-contract) above.

Allowed and encouraged in the kernels: value semantics, `internal` access,
borrowed `Span` inputs, `[T]` outputs built with `map` or
`reserveCapacity` and `append`, `InlineArray`, `MutableSpan` over a
caller-visible output as the working buffer, typed `throws` with one error
enum per kernel, `@inline(__always)` on measured hot helpers, and standard
library algorithms.

Requires explicit justification: an `unsafe` expression, classes or reference
semantics, `@unchecked Sendable`, mutable global state, generics on a hot path,
a `fatalError`/`precondition` that input data can reach. Strict memory safety
makes each unsafe expression visible; the kernels have none.

Forbidden: third-party dependencies, I/O, retained closures, callbacks into Core,
per-element kernel calls from Core, kernel types in a public `RunPlayCore`
signature, and test-only code in `RunPlayCore/Sources`.

#### Kernel-specific bounds

- Constrained DTW: Core bounds the alignment sample count
  (`RouteAlignmentPolicy.maximumSamplesPerRoute`, 2,000 per route).
  `maximumBandCells` (4,000,000) bounds the solve. That bound is checked
  twice: as an estimate before allocation, and exactly after the packed row
  layout is built. A valid path never exceeds
  the two sample counts plus one cells. A failed solve throws and returns no
  path.
- Segment detection returns at most ten candidates: the five
  segment-highlight kinds plus one candidate per personal-record window that
  the route actually covers. The eight internal searches (fastest 400m,
  combined one-kilometre pace, five personal-record windows, and combined
  elevation) each keep their per-search evaluation bound.
- Elevation profile: the output array is the route-sized workspace. The build
  makes no other route-sized allocation.
- DEM tile planning returns the tiles strictly ascending by (y, x). The tile
  budget that Core passes bounds it. A route that needs more tiles throws
  `DemTilePlanError.tileBudgetExceeded`. Core treats that error as "keep
  recorded elevation for this workout", not as a retry signal. The listed tiles
  are exactly those that hold a bilinear corner with non-zero weight. Pixels
  hold the height at their centre, so a sample within half a pixel of a tile
  edge also needs the neighbouring tile. Columns wrap across the antimeridian.
  Rows clamp at the Web Mercator limit (±85.0511°) and never wrap across a pole.
- DEM sampling takes the tiles present as a directory, strictly ascending by
  (y, x) and within the tile budget. The heights follow in directory order, one
  tile after the other, row by row from the north-west pixel. They are single
  precision because every Terrarium height, a multiple of 1/256 m within
  ±32,768 m, is exact in a `Float`. The kernel validates that whole contract
  before it produces any output, and a violation throws
  `DemSamplingError.invalidTileDirectory`. A tile absent from the directory is
  not an error: each affected coordinate reports `DemSampleStatus.missingTile`
  and falls back on its own. A height that is not finite or is outside the
  policy's plausible range marks the coordinate `implausibleHeight`.

#### Workout size limits

Supported workout size is bounded in Core, never at the kernel boundary.
`WorkoutImportResourceLimits` defines the product limits once: 1,000,000 route
points per resulting workout and a 100 MB source payload. Every importer and
the `RouteQualityProcessor` preflight read them from there. The kernels'
`RouteLimits.maxRouteInputSamples` (1,250,000) is an internal safety ceiling 25%
above the product limit. A kernel therefore can never reject a route that
the app accepts, and `RouteQualityError.resourceLimit` means that a Core-side
limit failed to run, not that a user's workout is too long. Raising the product limit requires raising that ceiling to
preserve the margin. A parity test enforces the relationship. Do not add a
second copy of either number to an importer.

#### Literal translation

The kernels are a literal translation of the C++23 code they come from, and stay
one until a change of behaviour is explicitly decided. The
[ruling](rulings.md#literal-translation) states the rule, the decided
differences and the reasons.

#### Call cardinality

- Route quality: 1 kernel call per analysis.
- Personal heatmap: 1 kernel call per workout per adaptive resolution attempt.
- DTW path solve: 1 kernel call per alignment attempt (Route-Aware comparison or
  one candidate pair of route grouping); never per cell or row.
- Segment detection: 1 kernel call per `SegmentDetector` invocation.
- Elevation profile: 1 kernel call per build.
- Pace, heart-rate and power scale/bucket finalization: 1 kernel call per
  finalization. Corrected-elevation finalization and solid mode: 0.
- DEM elevation correction: 1 planning call and 1 sampling call per correction
  pass; 1 planning call and no sampling call when the route needs more tiles
  than the budget; 0 calls for an empty route. Tile decoding between the two
  calls is Core work outside the kernels.

Each count follows from the code of the calling service, which makes the
call once per operation, outside every per-sample loop. No test counts the
calls.

#### Kernel verification

| Kernel | Kernel tests (`RunPlayCoreTests/Kernels`) | Core tests of the calling service (`RunPlayCoreTests`) |
|---|---|---|
| Route quality | `RouteQualityTests` | `RouteQualityProcessorTests` |
| Personal heatmap coverage | `PersonalHeatmapCoverageTests` | `PersonalHeatmapBuilderTests`, `PersonalHeatmapAggregationOptimizationTests` |
| Constrained DTW | `RouteAlignmentDtwTests` | `DynamicTimeWarpingRouteAlignerTests`, `RouteGroupingTests` |
| Segment detection | `SegmentDetectionTests` | `SegmentDetectorTests`, `PersonalRecordsTests` |
| Elevation profile | `ElevationProfileKernelTests` | `ElevationProfileTests`, `ElevationProfileDEMSourceTests` |
| Scale buckets | `RouteMetricScaleBucketTests` | `RouteMetricProfileTests`, `RouteMetricScaleBucketCompatibilityTests` |
| DEM planning and sampling | `DemElevationSamplingTests` | `DEMElevationCorrectorTests` |
| Geodesy | `GeodesyTests` | `GeoDistanceTests` pin the Core Location distances |

- **Kernel tests** exercise each kernel directly. They live in
  `RunPlayCore/Tests/RunPlayCoreTests/Kernels` and run in `RunPlayCoreTests`.
  Seeded inputs come from `GKMersenneTwisterRandomSource` with fixed seeds.
  The GPS-noise alignment snapshot instead uses the literal draws in
  `DynamicTimeWarpingPinnedNoise`.
- **Behaviour, not digests.** Each kernel test asserts observable behaviour:
  for example, identical routes align on the diagonal, and the fastest
  kilometre is found where it was run. No test pins a digest of exact float
  outputs ([ruling](rulings.md#literal-translation)).
- **Unsafe code.** `RunPlayCore` (kernels included) builds with strict
  memory safety, so each `unsafe` expression is visible in source, and the
  [safe-code ruling](rulings.md#safe-code-by-default) asks each to record its
  reason where it is used.
  The kernels have none. The rest are interop with no safe form: the
  C-variadic `String(format:)` behind printf-exact fixed-point text, C and
  framework interop in the importers and services (CoreVideo pixel
  buffers, CoreGraphics bitmap contexts, `XMLParser.delegate`,
  `NSImage.cgImage`), and the two AVFoundation objects the video exporters'
  task cancellation handlers reach.

#### Route quality

```text
Core stage-1 ordered [RoutePoint], borrowed as a Span
    + optional [UInt8] selection
    → RouteQuality.process(...) throws(RouteQualityError)
    → RouteQualityKernelResult (one output sample per input sample)
    → Core retained points / diagnostics / provenance
    → Core source-speed validation and elevation
```

The kernel reads the route points in place, in source order; output index
matches input index, and point UUID ownership stays in Core. It reads each
timestamp as `Date.timeIntervalSinceReferenceDate` with no rounding. It
exposes no batch inspection, status, or digest call.

#### Geodesy primitives

`GeoDistance` (`RunPlayCore/Sources/Services/GeoDistance.swift`) provides
allocation-free coordinate validation, the local-metre projection, the
heatmap's Web Mercator sphere radius, and Core Location's ellipsoidal distance.
Route quality calls `GeoDistance.distanceMeters` directly. Its optional
`RouteDistanceMeasure` seam exists only for kernel tests that inject a
spherical haversine; production passes nil.

```swift
enum GeoDistance {
    static let earthRadiusMeters = 6_371_000.0

    static func distanceMeters(
        fromLat: Double, lon: Double, toLat: Double, lon: Double
    ) -> Double
    static func isValidCoordinate(lat: Double, lon: Double) -> Bool
    static func latLonToMeters(
        lat: Double, lon: Double, centerLat: Double, centerLon: Double
    ) -> (x: Double, z: Double)
}
```

The projection is a literal translation, not an accuracy redesign. Its
coefficients and operation order are unchanged, including `degrees * pi / 180`
evaluated left to right. It does not validate, clamp, or wrap its inputs, and
it propagates non-finite values. Distance is the one exception to literal
translation: it comes from Core Location on the WGS-84 ellipsoid
([ruling](rulings.md#apple-frameworks-first)).

Results can differ between toolchains only through the platform math library,
so kernel tests compare such results with a tolerance or by behaviour.

#### Production combined route-quality geometry

`RouteQuality` exposes one kernel for stages 2–4:

```swift
enum RouteQuality {
    static func process(
        _ samples: borrowing Span<RoutePoint>,
        policy: RouteQualityKernelPolicy,
        distancePolicy: RouteQualityDistancePolicy,
        selection: consuming Span<UInt8>?,
        distanceMeters: RouteDistanceMeasure? = nil
    ) throws(RouteQualityError) -> RouteQualityKernelResult
}
```

Semantics:

- output index matches input index;
- isolated coordinate outliers are rejected; adjacent candidates are retained;
- implicit gaps and explicit source segments form contiguous final segments;
- supplied-distance validity resets per final segment;
- coordinate-derived steps reuse internal geodesy helpers;
- no distance is added across explicit or inferred boundaries;
- point identity and order are preserved.

### Commands and accessibility

Menu shortcuts are owned by `CommandRegistry` and `WorkoutViewCommands`, with
focused action bundles (such as `ReplayActions`, `LibraryActions` and `MapActions`)
published from the active workspace. Pure summary text lives in RunPlayCore so its tests
cover spoken semantics without a UI. See
[accessibility-audit.md](accessibility-audit.md).

### Swift concurrency

Swift 6 strict concurrency is enforced across the package.

- Studio uses Swift 6's app-oriented defaults in
  `RunPlayStudio/Configuration/Shared.xcconfig`:
  `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, approachable concurrency, and
  explicit member import visibility. `RunPlayCore` stays nonisolated (SwiftPM
  defaults).
- Studio view models rely on that default `MainActor` isolation and use Swift
  Observation's `@Observable` model. Declarations that must be called from
  nonisolated code are explicitly `nonisolated`, and async work that must leave
  the main actor is explicitly `@concurrent`.
- Workout-library persistence and mutations are serialized through
  `WorkoutLibraryStoreActor` (an `actor` in `RunPlayCore`).
- `WorkoutImportService` is an `actor` in `RunPlayCore`. Parsing never runs on
  `@MainActor`.
- Values passed across actor boundaries must conform to `Sendable`. Preserve
  the checked conformances on these `RunPlayCore` models.

Rules:

- Do not add `@unchecked Sendable` merely to suppress a concurrency error.
  Prefer checked conformance. `@unchecked Sendable` and `nonisolated(unsafe)`
  are reserved for genuine SDK wrappers whose immutable values or callbacks the
  SDK does not annotate (`CGImage`, `MKMapSnapshotter.Snapshot`, and
  AVFoundation's concurrent cancellation handles); each carries a one-line
  rationale.
- Shared mutable state uses `Synchronization.Mutex`, in production and in test
  probes. Do not add `NSLock` or `OSAllocatedUnfairLock`.
- Cancel work through structured task handles and `Task.isCancelled`; do not
  add lock-backed cancel flags.
- Never mutate `@MainActor` state from a background task directly. Use `await
  MainActor.run { }` or `@MainActor` method dispatch.
- Do not introduce `DispatchQueue` or `OperationQueue`. Use Swift structured
  concurrency (`async`/`await`, `Task`, `actor`) exclusively. The only
  exception is MapKit's callback API, which requires a dispatch queue in the
  macOS snapshot wrapper.
- Neither Core nor Studio imports Combine. Studio view models use Swift
  Observation; Core values remain plain `Sendable` models.

Studio view models use Observation under the target's default `MainActor`
isolation:

```swift
@Observable
final class AppState {
    var workouts: [WorkoutSummary] = []
    var selectedWorkout: RunWorkout?
    // ...
}
```

Views read observable properties directly and use `@Bindable` where they need a
SwiftUI binding. `RunPlayStudioApp` owns `AppState` with `@State`. Do not add
`ObservableObject`, `@Published`, `@ObservedObject`, `@StateObject`, or Combine
back into the UI layer.

`ContentView` owns the three presentation values that survive a relaunch
through SwiftUI scene and app storage. For their keys and fallbacks, see
[Application scene and presentation continuity](#application-scene-and-presentation-continuity).

Data crosses the layers in one direction, and every hop is an `await`:

```
WorkoutLibraryStoreActor (actor, RunPlayCore)
    ↓ await
AppState (@MainActor, RunPlayStudio)
    ↓ observed property
SwiftUI View (implicit MainActor)
```

Never skip a layer or call across this chain without `await`.

### UI layer (RunPlayStudio)

`RunPlayStudio` owns all SwiftUI, Swift Charts, app lifecycle, and `@MainActor`
UI state. `RunPlayCore` does not import it.

| Type | Role |
|------|------|
| `AppState` | Central `@MainActor @Observable` coordinator. Owns `workouts`, `selectedWorkout`, `workspaceMode`, `replayController` and library operation state. Holds one model per concern: `comparisonViewModel`, `libraryOrganization`, `detailsEditor`, `imports`, `elevationCorrection`, `navigation`, `libraryLoader`, `deletion`, `personalHeatmap`, `trends`, `personalRecords`, `routeGroupsViewModel` and `workoutLibrary`. |
| `WorkoutDetailLoader` | Reads the full `RunWorkout` of a listed summary from the library. Keeps the runs opened last and the workouts that the library does not hold. |
| `LibraryOrganizationModel` | Favourites, tags and smart collections with their editor errors, and the saving of a workout name and notes. |
| `LibraryUndoModel` | Puts library edits on the window's `UndoManager`; see [Undo of library edits](#undo-of-library-edits). |
| `WorkoutImportModel` | Every way a workout enters the library: single files, Strava archives, multi-session FIT files and Apple Health exports, with their review sheets. |
| `AppWorkspaceMode` | Mutually exclusive top-level destinations; the cases are listed in [Workspace navigation](#workspace-navigation). |
| `WorkoutLibraryViewModel` | All Runs search/filter/sort/tag state, smart-collection query context, multi-select, search documents, cancellable off-main queries, stale-result suppression. |
| `WorkoutLibraryView` | All Runs table UI (Tags column), the `.searchable` toolbar search field with tag tokens, filters, tag/collection sheets, Modified/Revert/Update chrome, empty states, and the system `.inspector`. |
| `WorkoutDetailsEditor` | The name and notes that the inspector edits; see [All Runs inspector](#all-runs-inspector). |
| `WorkoutInspectorView` | The inspector of one run: name, notes, tags and source. |
| `WorkoutTagViews.swift` | Tag chips, single/bulk tag editors, Manage Tags, Save/Manage Smart Collections. |
| `PersonalHeatmapViewModel` | Dedicated heatmap filters, background aggregation, stale-request suppression, and in-memory cache. |
| `PersonalHeatmapView` | Heatmap workspace UI: filters, statistics, map areas, legend, empty/loading/error states. |
| `ReplayController` | `@MainActor @Observable` timer wrapper around `PlaybackEngine`. Drives timeline, playback speed, and current route point. |
| `ContentView` | Injected root view. Hosts the sidebar and detail split, owns the `.fileImporter` modifier, mirrors scene and app storage values, and delegates import and workspace actions to app-owned state. |
| `FITSessionImportSession` | `@MainActor @Observable` model for one multi-session FIT import: security-scoped URL, scan result, selection, phase, progress, report. Holds descriptors only — never decoded FIT messages. |
| `FITSessionImportView` | Import FIT Sessions review / progress / report sheet. Mirrors `StravaArchiveImportView` so keyboard, modal blocking, and dismissal behave identically. |
| `WorkoutDetailView` | Detail host. Provides shared replay controls, metrics panel, and tab picker (Overview / Charts / Splits / Segments). |
| `OverviewView` | Default landing tab. Embeds `MapReferenceView` / `RouteMapCanvas` and passes the current point index from `ReplayController`. |
| `WorkoutRouteMapViewModel` | Single-workout metric route lines: off-main builds, cache, cancellation; does not rebuild on replay ticks. |
| `RouteMapCanvas` | Shared SwiftUI `Map` surface for single-run, comparison, and heatmap maps. Owns `MapCameraPosition`, optional `RouteMapArea` fills, and the 2D/3D pitch toggle. |
| `RouteMetricLegendView` | Focused numeric/no-data/accessibility legend for workout-relative route coloring. |
| `HeartRateZonesPanel` | Time in each heart-rate zone on the Charts tab, or a prompt that opens Settings. |
| `MetricsChartView` | Pace, elevation, HR, power, speed charts. Pace and speed come from `SmoothedSpeedSeries`. Drag-to-seek pauses playback and updates `ReplayController`. |
| `CompareView` | Comparison host. Shows the comparison held in `ComparisonViewModel` (`comparisonWorkout`, `comparisonPair`), which `AppState` holds as `comparisonViewModel`. `WorkoutComparisonService` builds the results. The Route-Aware alignment state is in the same model. |

- `RunPlayStudioApp` holds `AppState` as its one `@State` and passes it to
  `ContentView(appState:)`. Dependent views hold the observable models as plain
  references, using `@Bindable` only where a SwiftUI binding is needed.
  Presentation continuity is described in
  [Application scene and presentation continuity](#application-scene-and-presentation-continuity).
- Chart drag-to-seek: `WorkoutDetailView` pauses `ReplayController`, then calls
  `seekToDistance(_:)` with the distance emitted by `MetricsChartView`. A drag
  past an edge of the plot stops at the start or the finish. `ChartScrubFeedback`
  decides the trackpad feedback of a drag (`.sensoryFeedback`): one kind when
  the position crosses a whole kilometre, another when it stops at the start or
  the finish. Only the drag handler counts these events, so replay, which moves
  the same position 30 times a second, gives none.
- `RouteMapCanvas` is the only map type (see [RouteMapCanvas](#routemapcanvas));
  do not create a second one. Heatmap uses filled `MapPolygon`
  areas under routes. Heat intensity must not reuse primary-blue vs
  comparison-orange semantics. Route metric coloring applies only to the
  single-workout map. Comparison stays blue/orange.
- Heatmap aggregation runs off the main actor via `PersonalHeatmapViewModel`
  and must not set global `LibraryOperationState` busy for the whole app.
- PNG export follows [PNG Summary Export](#png-summary-export). It renders the
  concrete `ExportSummaryCardView`, never at `NSScreen` scale, and never
  screenshots `RouteMapCanvas` or requires Screen Recording. The export sheet
  and `PNGSummaryExportViewModel` own configuration, preview, and cancellation.
  Keep that workflow out of `AppState`.
- FIT import routing through `WorkoutImportModel.importWorkout(from:)` is described in
  [Multi-session FIT import](#multi-session-fit-import).
- Files opened from Finder, dropped on the window or dropped on the Dock icon
  enter one queue, `WorkoutImportModel.openFiles(_:)`. It imports them one at a
  time and waits while `AppState.canImportOpenedFile` is false. See
  [Opening files from Finder](import-formats.md#opening-files-from-finder) and
  the [ruling](rulings.md#opened-files-need-an-app-delegate).
- Batch review sheets own their own progress. `LibraryOperationState`
  `.importingArchive` and `.importingFITSessions` deliberately do **not** disable
  the main window. `.scanningFITFile` disables it. `.scanningArchive` disables it
  unless the Apple Health sheet owns the scan (`WorkoutImportModel.appleHealthScan` is
  set), because that sheet shows the progress and can cancel.
- `AppState.isModalPresentationActive` is the app-owned half of modal command
  blocking. `ContentView` combines it with its view-local presentations.

Where a concern belongs:

| Concern | Layer |
|---------|-------|
| SwiftUI views and modifiers | RunPlayStudio |
| `@MainActor` state, Observation models | RunPlayStudio |
| PNG summary export | Split across layers; see [PNG Summary Export](#png-summary-export) |
| Distance/pace calculations | RunPlayCore |
| Route projection, segment detection | RunPlayCore |
| Workout library store (SwiftData), persistence | RunPlayCore |
| Presentation continuity for selected workout, detail tab, sidebar | RunPlayStudio |

## All Runs search

All Runs search is the system search field (`.searchable`). The tags that the
Tags filter selects are its tokens: `WorkoutLibraryTagFilter.tokenTags(from:)`
reads them and `settingTokenTags(_:)` writes them, so the field and the Filters
menu show one state.

## All Runs inspector

`WorkoutLibraryView` shows the selected run in a system `.inspector`. SwiftUI's
`InspectorCommands` adds its View menu item. The source details come from
`WorkoutSummary`; the inspector stores nothing of its own.

There is no Save button. `WorkoutDetailsEditor` holds a `WorkoutDetailsDraft`
for the run it shows, and `endEditing()` saves the changed texts as one
`updateWorkoutMetadata` call, thus one undo step. It is called on Return, when
the focus leaves a field, when another run is selected, when the inspector
closes or All Runs goes away, and when the app quits. A draft belongs to one
run for good: another selection gets a new draft, so a late end of editing
cannot write to the newly selected run. A text that breaks
`WorkoutMetadataEditingPolicy` is not saved. Between edits the fields follow the
library, for example after an undo. A field with an unsaved text keeps it.

After a save, the draft follows the saved run itself, because All Runs may not
be on screen to tell it. The error of a failed save stays with the draft, thus
the inspector shows it only under its own run. When that run is not in the
inspector any more, the app's error alert names it.

`AppState` owns the editor, so a quit can reach it. In
`applicationShouldTerminate`, `AppDelegate` commits a text that the input
method is still composing, ends the editing and asks the editor for its running
saves. It answers `.terminateLater` until they have ended, also those of a run
that is no longer selected, and `.terminateNow` without any. A text that is not
valid or a save that fails does not stop the quit.

`TextUndoScope` hosts the inspector in an `NSHostingView` with its own
`UndoManager`. AppKit asks the responder chain for the undo manager, so ⌘Z in a
field acts on its text and never on the library edits of the next section.

The sidebar, the table and the inspector do not fit in a window under
`AppDesign.WindowLayout.sidebarAndInspectorWidth`. `ContentView` then hides the
sidebar once, as its toolbar button does. When the user brings it back, macOS
widens the window.

## Undo of library edits

`ContentView` gives the window's `UndoManager` (`@Environment(\.undoManager)`)
to `AppState.libraryUndo`. An edit is recorded after the store has saved it, as
two asynchronous steps: one takes it back, one makes it again.
`LibraryOrganizationModel` records a change of name, notes, favourite mark and
tags. One tag edit of several runs is one step, and the store restores the
runs' tags in one save.

`UndoManager` runs a handler synchronously and the store is an actor. The
handler therefore records the opposite step at once, which puts it on the redo
stack, and then starts the step. `LibraryUndoModel.inOrder` runs edits,
deletions and steps one after another, in the order of the commands, so an edit
records the state that it really changed. A step first checks that the library
still holds what it takes back, so it cannot write over a newer edit. It
restores a name or notes as they were, without the limits for typed text.

A deletion is not recorded, and the app keeps nothing of a deleted run.
Deleting a run or a tag clears the recorded steps, because a step can name
that run or tag, and a step that still waits does not run. A step that fails
leaves the library in a state that the other steps do not describe. The model
then clears its steps too, and the app shows an error.

## Video export activity and notice

`WorkoutVideoExportViewModel` reaches the system through the
`VideoExportSystemSupport` seam. `SystemVideoExportSupport` holds a
`ProcessInfo` activity (user-initiated, idle system sleep disabled) from the
start of an encode to its end by any path, asks for notification permission
when an export starts and the user has not yet answered, and posts a local
notification when an export finishes or fails while the app is not active. The
notice comes after the encode has released the activity and handed the video to
the sheet, so a slow notification centre holds neither.
The view model's default is `NoVideoExportSystemSupport`, so tests ask macOS
for nothing.

The view model also owns the `AVPlayer` that the sheet shows in AVKit's
`VideoPlayer` once a video is finished. `removeEncodedVideo()` is the one place
where the sheet lets go of a video, on closing, after a save and when an option
changes. It stops the player and takes its item out before the file goes.

## PNG Summary Export

PNG summary export is a **data-driven card**, not a screenshot of the live window.

| Layer | Responsibility |
| --- | --- |
| **RunPlayCore** | `PNGSummaryExportConfiguration`, layout limits, `ExportSummaryCardModel`, `WorkoutMapSnapshotting` / `MKMapSnapshotter`, region planner, overlay composer, metric palette |
| **RunPlayStudio** | Configuration sheet, `PNGSummaryExportViewModel`, presentation model, export palettes, fixed-scale `ImageRenderer` |

Pipeline: prepare route lines with the same metric profile/line builders as the
live map → optional MapKit basemap snapshot → composite routes/markers → render
card at **1200×1600** with scale **1.0** → atomic save. Appearance is resolved
Light/Dark before rendering. Map failures preserve configuration and offer
Retry / Export Without Map. Map imagery is cached only in memory for identical
request keys and is never persisted.

## Personal Heatmap

The Personal Heatmap is a **derived, library-level** visualization. It is not
stored on each `RunWorkout` and adds no persisted format version.

| Layer | Responsibility |
| --- | --- |
| **RunPlayCore** kernels (`RunPlayCore/Sources/Kernels`) | Per-workout coverage kernel: Web Mercator projection, grid-cell quantization, effective-segment gap breaking, Amanatides–Woo supercover traversal, per-workout de-duplication, deterministic cell ordering |
| **RunPlayCore** | `PersonalHeatmap*` models, `PersonalHeatmapRoutes` date filtering and compact route collection (the coverage kernel's samples), `PersonalHeatmapBuilder` adaptive resolution, the coverage kernel call per workout, cross-workout aggregation, and snapshot finalization. The builder increments the Core counts dictionary directly from the cell array the kernel returns, without a production per-workout `[PersonalHeatmapCellID]`. `PersonalHeatmapProjection` maps each cell back to its geographic bounds for display |
| **RunPlayCore** map services | `RouteMapArea` polygons and map-rect fitting for areas |
| **RunPlayStudio** | `PersonalHeatmapViewModel`, workspace mode, sidebar/menu entry, SwiftUI map fills |

### Intensity semantics

Primary heat is the number of **distinct included workouts** whose route
traverses a cell. Within one workout, loops and dense GPS samples contribute at
most once per cell. Intensity is log1p-normalized against the maximum aggregated
count so low-frequency cells remain visible.

### Gap safety

Rasterization only walks adjacent valid points in the same effective route
segment. Pause/resume, track boundaries, inferred gaps, and discarded invalid
coordinates never draw a corridor between segments.

### Adaptive performance

The default rendered-cell budget is **5,000** polygons. When the filtered cell count
exceeds the budget, the builder doubles cell size until the result fits. All
included workouts are preserved. Cells are not randomly dropped. Effective cell
size is exposed in the snapshot and UI.

`PersonalHeatmapViewModel` always requests
`PersonalHeatmapConfiguration.defaultMaximumRenderedCellCount`, so the adaptive
loop bounds deterministic sorting and cell materialization to that budget in
every shipping configuration.

### Filters

- Resolution presets are Fine (25 m), Standard (50 m), and Broad (100 m)
  cells. Minimum repeats are 1, 2, 3, or 5 runs. Date ranges are All Time,
  Last 30 Days, Last 90 Days, This Year, and Custom.
- A Custom range has its own row beneath the filter bar. Each From/To picker
  is bounded by the other, so the range cannot be inverted.
- The primary filter row uses the widest `ViewThatFits` arrangement that
  fits. Only in the last arrangement can the route title truncate.
- When the date range excludes every workout, the map shows a filter-empty
  state with **All Time** and **Reset Filters**. Reset Filters also resets
  the route filter to Any Route.
- The map fits the heat cells when a new result arrives. The **Fit Map**
  toolbar item fits them on demand.

### Aggregation ownership

Cross-workout aggregation stays in Core. The builder reserves its counts
dictionary with a bounded adaptive hint. For each workout the kernel returns
exactly the cells it found, and the builder increments the dictionary directly
from that array. The production path creates no per-workout
`[PersonalHeatmapCellID]`.

`PersonalHeatmapCellID` mixes both signed X/Y coordinates into one 64-bit input
to Swift `Hasher`. That mixed word is neither persisted nor stable external
identity: equality, ordering, geographic meaning, and keyed `Codable` continue
to use the original coordinates. Reservation hints are capped Swift allocation
advice only. They never truncate aggregation or become a product/library limit.

The reasons for keeping aggregation in Core are in the
[rulings register](rulings.md#computations-that-are-not-kernels).

#### Remaining Core ownership conclusion

No further kernel is selected. `MovementProfile` remains in Core
([ruling](rulings.md#computations-that-are-not-kernels)).

**Intentional Core ownership:**

- `WorkoutLibraryQueryService` over lightweight library entries;
- `RouteAlignmentSampleBuilder` and Core post-DTW block/diagnostics work
  (the DTW path solve runs in a kernel);
- route-metric extraction, smoothing, label formatting, public profile
  materialization, and map-line presentation;
- public elevation models, distance queries, and SegmentDetector snapshot
  materialization;
- cancellation, identity, Codable models, and persistence.

### Trends workspace

Trends is a **derived, library-level** visualization of whole-workout summaries
over time. Like the personal heatmap, it stores nothing per view open. Unlike
the heatmap, it never walks route points at view time either.

| Layer | Responsibility |
| --- | --- |
| **RunPlayCore** | `WorkoutTrends*` models (period, range, scope, summary row, period key, bucket, aggregation), `WorkoutTrendsSummaryRow.make` (summary-only row derivation), `WorkoutTrendsAggregator` (bucketing, range anchoring, gap semantics), `WorkoutTrendsScopeResolver` (scope → workout ID set through `WorkoutLibraryQueryService`), persisted raw ascent/descent totals in `RunSummary` at analysis time, `TrendsAccessibilitySummary` / `TrendsChartAccessibilitySummary` spoken summaries |
| **RunPlayStudio** | `TrendsViewModel` (filters, cancellable off-main aggregation, in-memory revision-keyed cache), `TrendsView` (Swift Charts panels, inspector, navigation), workspace and command wiring |

#### Derivation model

Rows derive only from stored snapshot summaries and metadata. They never
derive from route points and never re-parse source files. Thus building rows
for the whole library is linear in workout count. There is deliberately **no
disk sidecar**. `AppState` already holds
a summary of every stored snapshot in memory, so a parallel cache file would be a second
source of truth whose only job is defending against itself. Freshness comes
from the same in-memory revision-keyed cache pattern that the heatmap uses. The
row revision is (id, start date, recorded UTC offset, and the derived fields
in the request key).

The **raw ascent fallback** is persisted once at analysis time: `WorkoutAnalyzer`
adds `rawElevationGainMeters` / `rawElevationLossMeters` (sum of positive and
negative adjacent altitude deltas within one route segment, skipping missing
or non-finite samples) to `RunSummary`. This is an extraction-stage linear sum
in Core. It is deliberately in the same ownership bucket as raw pace/heart-rate
extraction, not a kernel
([ruling](rulings.md#computations-that-are-not-kernels)).

#### Bucketing, ranges, and gaps

- Each run belongs to exactly one period: the period containing its canonical
  start **local date**. Runs crossing midnight or a week boundary count
  entirely in their start period.
- The local date resolves in the run's recorded UTC offset when the source
  format carried one (GPX/TCX/JSON capture the literal designator, `Z` being
  0). FIT logs UTC instants only, so those runs fall back to the system zone.
  `WorkoutMetadata.recordedUTCOffsetSeconds` carries the value.
- Weeks follow a `WorkoutTrendsWeekConvention` (first weekday and minimum
  days in the first week). Core defaults to ISO 8601 (Monday start; the key
  year is the week-date year). The app passes the user's calendar convention,
  so weeks start on the locale's first weekday or the one chosen in System
  Settings. Months and years share Gregorian boundaries in every convention.
- "Last N months" includes whole periods: the anchor instant `now − N months`
  (display zone) resolves to its period. Every period with a nominal key
  at or after the anchor's is included. The trailing in-progress period is
  included whole and annotated. The enumerated window is clamped to 5,000
  periods by dropping the oldest. The enumeration itself runs backwards
  from the newest period, so it never exceeds that bound.
- The window ends at the current period, extended by at most one period. That
  one period is what a run recorded in a zone ahead of the display zone needs.
  Beyond it, a row is clock skew or a corrupt date. If such a row set the end,
  it would push the real data out of the capped window. Rows outside the window at
  either end are counted in `outOfWindowRunCount` and disclosed in the spoken
  summary, never silently dropped.
- Trends state is **active time**: totals, aggregate pace (total active
  seconds ÷ total kilometres), and heart-rate weighting (active-time-weighted
  mean of run averages) never include pauses.
- Distance, active time, and run count are true sums (zero in empty periods).
  Pace, HR, and ascent are gaps (`nil`) when no contributing run carries the
  metric. Mixed periods aggregate the runs that do. They disclose contributor
  counts ("HR from 4 of 7 runs") in the inspector, spoken summaries, and chart
  accessibility values, so sparse periods cannot be misread as trends.
- Ascent per run uses corrected elevation when the summary carries a
  meaningful profile, else the persisted raw totals.
- The workspace draws four charts: Distance, Active Pace, Heart Rate, and
  Ascent. Each stretch of adjacent periods with a value is its own chart
  series (`TrendsChartPoint.gapSplitSeries`), so a line breaks at a gap.

#### Scoping and navigation

Scope is the entire library, the current All Runs query, or a smart collection.
The latter two resolve through `WorkoutLibraryQueryService` over lightweight
entries. Thus search text, filters, tags, favourites, and relative dates behave
identically to the All Runs table. Entering Trends for the first time in a
session while All Runs shows a smart collection preselects that collection
once. Later manual scope choices are never overwritten. Clicking a bar/point
(or the keyboard/VoiceOver inspector button) navigates to All Runs filtered to
that period's bounds in the system zone. This preserves the manual search/tag
scope. Over an active collection, the date filter marks the working query
Modified.
Mixed-zone libraries accept one display edge: a run recorded abroad near a
period boundary can contribute to a nominal period whose system-zone filter
excludes it.

Trends filters are transient: they stay in memory while the app runs and reset
on relaunch.

### Personal Records

Personal Records is a **derived, library-level** table like Trends. Best
fixed-distance windows are computed once per workout in the same analysis
pass as segments (one kernel detection call produces both) and stored on the
snapshot as `RunWorkout.personalRecords`. The field is optional: absence
(`nil`) is the backfill marker, and a non-`nil` value with zero windows means
the run attempted no window.

| Layer | Responsibility |
| --- | --- |
| **RunPlayCore** kernels (`RunPlayCore/Sources/Kernels`) | The five extra fixed-window fastest searches (1 mile, 5 km, 10 km, half marathon, marathon) inside the single segment-detection kernel call; canonical window lengths live in kernel constants so Core record identity cannot drift |
| **RunPlayCore** | `PersonalRecordCategory`/`PersonalRecordWindow`/`WorkoutPersonalRecords` models, window finalization (HR averages, point ranges), `PersonalRecordsAggregator` (standing bests, strict-improvement progression capped at 10, longest run, corrected-else-raw biggest ascent), the resumable store-actor backfill, `PersonalRecordsAccessibilitySummary` |
| **RunPlayCore** map services | `RouteMapLineStyle.highlight` and gap-split `highlightedRangeLines` for the map emphasis overlay |
| **RunPlayStudio** | `PersonalRecordsViewModel` (scope, off-main aggregation, revision cache, inline backfill state), `PersonalRecordsView`, record click-through, Overview standing-record chips |

Semantics:

- **Pause semantics.** Windows continue in cumulative distance and may span a
  recording gap. Every fastest window (400 m, 1 km, mile, 5 km, 10 km, half
  and full marathon) uses the elapsed clock, so paused time counts, as in a
  race. A pause exactly at an edge of a window stays outside it. The slowest
  kilometre and the climb and descent windows use the active clock. On the
  elapsed clock, the kilometre with the longest rest would always be the
  slowest. The kernel selects each window on the same clock that Core stores
  (`SegmentType.clock`), and the 120 to 1,200 s/km limits apply to the pace on
  that clock. Windows longer than the run are *not attempted*: the row shows
  no value (em dash / "not attempted"), never zero.
- **Standing bests and progression.** A record improves only on a strictly
  better effort. An exactly equal effort never replaces the earlier holder.
  The history list is the progression of set-or-beat events (oldest →
  newest, capped at the last 10). The standing best is always its last
  event. Longest run uses summary distance. Biggest single-run ascent uses
  corrected ascent with the raw adjacent-delta fallback, the same rule that
  Trends uses. The Records inspector lists the history newest first, so the
  standing record leads.
- **Scoping.** Scope reuses `WorkoutTrendsScopeResolver` verbatim: entire
  library, the current All Runs query, or a smart collection, so a tagged
  subset such as "race" gets its own record tables. Entering Records while
  All Runs shows a smart collection preselects that collection on first open
  only, exactly like Trends.
- **Badges reflect only the current standing record, whole-library scope.**
  A run whose record was later beaten shows no Overview chip by design. Its
  history lives in the Records progression. This is intended behaviour, not
  a stale-data bug.
- **One-off backfill.** Existing libraries never re-analyze at load. The
  backfill runs through `WorkoutLibraryStoreActor.backfillPersonalRecords`
  when the Records workspace first opens over snapshots missing records. It
  walks the whole library and reports progress against that total. It skips
  snapshots that already carry the marker. It honours task cancellation,
  whether it arrives between workouts or inside a detection, by ending the
  pass and returning the partial totals. Cancellation is never counted as a
  failure: completed snapshots stay saved, the interrupted workout keeps its
  unset marker, and the pass resumes on the next open. It yields between
  workouts so library operations interleave. It is idempotent: a second
  pass skips every workout that already carries the marker. Each computed
  snapshot is applied in memory as it arrives, but the library is not rebuilt
  per workout. Entries and search documents derive from metadata and
  summaries, never from record windows.
- **Search cost.** Each fixed-window pace search is O(E log n) with
  E = ⌊(total − window)/step⌋ + 1. The *spare* distance beyond the
  window drives the cost, not the window length (a marathon window on a
  marathon run is one evaluation). Every pace search asks for a 10 m step
  (`SegmentDetector.paceSearchStepMeters`), so a best effort is found within
  10 m of where it starts. Core's `RouteAnalysisBudget.boundedStep` raises each step to
  at least the distance span ÷ (evaluation limit − 1) before the kernel call. Thus a
  compliant configuration can never exceed the per-search budget. Exhaustion
  degrades to a coarser step, and a candidate is never silently dropped. The
  kernel's `SegmentDetectionError.resourceLimit` pre-check remains a
  contract-violation safety net.
- **Click-through.** Opening a record selects the workout, seeks replay to
  the window start, and sets a transient `highlightedWorkoutRange` rendered
  as a heavier same-hue route overlay (split per route segment, so it never
  bridges a pause geographically) and a translucent chart band. Whole-run
  records open the workout without a range. The highlight clears when
  another workout is selected and is never persisted. Opening a record also
  shows the workout's Overview tab.
- **Segments panel.** The panel lists the five segment kinds
  first, then any long record window (1 mile and up) this run actually
  attempted, shortest window first. Windows longer than the run are absent,
  not "not attempted" rows. Each record row takes its own display priority
  and reuses its stored `PersonalRecordWindow` id. Thus the order does not
  depend on sort stability, and the row keeps one identity across view
  updates.

Records scope is transient and resets on relaunch.

### Route grouping (Routes workspace)

Automatic route grouping clusters runs that follow substantially the same
route and shows progression on each route. It is derived library-level
state. Membership lives in the library store, while geometry never persists
beyond each group's cached representative summary.

Two-stage matching, both owned by RunPlayCore:

1. **Stage 1 — candidate filter (scalar arithmetic in Core).** Per-workout
   `RouteGroupingRouteFacts` (bounding box, endpoints, distance, valid point
   count, discarded-point count) are computed from stored route points. A
   pair is a candidate when the bounding boxes overlap with margin and one
   route's start is near either endpoint of the other (admitting reversed
   traversals). There is no distance-ratio bound. With mutual coverage as the
   guard, it is redundant for correctness. The bounding-box and endpoint
   tests do the filtering work.
2. **Stage 2 — shape confirmation over the existing constrained-DTW
   boundary.** The pair goes through `RouteAlignmentSampleBuilder` and the
   same one-kernel-call `RouteAlignmentDtw.solve` used by
   Route-Aware comparison. There is no second DTW. A Swift scoring walk
   over the returned path accumulates **diagonally matched** distance per
   side and advance-weighted separations, exactly mirroring how the aligner
   derives its diagnostics.

Decision thresholds (all in `RouteGroupingPolicy`, documented values):
**mutual coverage ≥ 0.90**, distance-weighted **median separation ≤ 35 m**,
**p90 separation ≤ 100 m**, at a grouping unmatched budget of **100 m**.
Mutual coverage is matched distance ÷ total distance evaluated on BOTH
routes — the smaller of the two per-side coverages — from the single
existing solve. It is the discriminating axis and is deliberately stricter
than comparison acceptance. Separation stays at the comparison "good" band
because GPS quality dominates it. A false merge silently corrupts a
progression chart, while a false split is visible and fixable with Merge.
A run participates only when its route has at least 20 points
(`minimumRoutePointCount`) and 500 m (`minimumRouteDistanceMeters`).

**Containment.** A route that wholly contains another is not the same
route, whether the extra distance is a spur, a warm-up, or a longer
finish. The two runs do not group. Mutual coverage is the guard. The
contained side can be fully covered while the containing side covers at
most shared/total. Thus containment pairs cap at their geometric ratio
(1/length-ratio) no matter how cleanly the shared section aligns. No
budget or separation setting can lift them above it. This is a deliberate
product decision. The measured grid behind the
(budget, threshold) pair is `RouteGroupingMeasurementTests`
(`RUNPLAY_ROUTE_GROUPING_MEASURE=1`). At 100 m / 0.90 the margins are
0.038 below the line (loop-plus-spur at 0.862, the closest reject) and
0.050 above (a 2 km identical pair at 0.950, the closest accept: the
budget is a larger share of a short route, down to the 10 %-of-length cap
below 1 km, which is why the grid includes one). Prefixes never fail to solve
at tight budgets. They solve with mutual coverage pinned at
shorter/longer and, when the shared section is small, separation blown
out (5-of-10 km: coverage 0.500, p90 ≈ 4.5 km). 40 %-shared loops are
rejected by separation (median 400–520 m) at every budget. The recovery
path for a genuine containment pair the user wants unified is the manual
merge control.

**Opposite direction** runs group with their route (no user toggle). The
coarse ordered-sequence direction probe (the same one that comparison uses)
orients the solve. The Routes detail list marks reversed members (a
hilly loop run backwards has a different pace profile).

**Representatives.** The effective representative of a group is a pure
function of its member set: highest route quality (fewest discarded
coordinate points, then densest sampling), earliest canonical date
tiebreak, with a user pin overriding until the pinned workout no longer
clusters into the group. Because it never depends on join order,
chronological incremental assignment and a full re-cluster produce
identical partitions. A cached `WorkoutRouteGroupSummary` (representative
identity + stage-1 facts) persists with each group. Thus a new import matches
only against representatives without loading the library. Re-cluster repairs
drift.

**Durability and revision discipline.** A workout's assignment record is
the nil marker. *Absence* means assignment has not run, and a later pass
picks it up (the records-backfill argument). A present record with a `nil`
group ID means evaluated and deliberately ungrouped (below participation
minimums, or removed by the user — never auto re-added). Only a manual
removal sets `removedByUser`; there is no version-based reassignment rule.
New imports assign asynchronously after the commit. An interrupted pass
leaves its workouts pending. Because the pass suspends while matching representatives,
it merges its route-group result into the re-read library state before
that single write: deletes and manual decisions committed inside the
window (rename, re-pin, merge, deliberate removal — never auto re-added)
win over the pass's stale copies, groups written by another overlapping
pass survive the last write, a group removed inside the window is not
resurrected — a workout the pass matched into it falls back to the
backlog for the next pass — references to workouts that left the
library or their group are repaired, and groups left empty are dropped.
The route-groups library revision bumps once per pass, never per workout.
Per-item progress lives in the Routes view model. Deletion repairs
membership transactionally in the store actor.

**Naming.** There is no geocoding, because the privacy model forbids it.
Unnamed groups derive a descriptive default from the representative's own
geometry ("5.2 km Loop" versus "10.1 km Route" by start-to-finish closure).
Users can rename at any time. Because `%.1f km` rounding widens name collisions
(1.16 km and 1.24 km both render "1.2 km"), surfaces that list groups
derive names for the whole set at once through
`WorkoutRouteGroup.derivedDisplayNames(for:loopClosureDistanceMeters:)`:
a colliding base name gains an eight-point compass token — the bearing
from the representative's start point to the centre of its bounding box,
never start-to-finish, which for a loop is numerical noise — refined to a
sixteen-point sector, then to a stable digest of the group id ("1.2 km
Loop (NE·7f3)"), each group at the shortest of 3, 6, 8 hex digits that
no sibling shares — the abbreviated-object-name rule, as with short git
object names — until the names differ. A collision is a shared *rendered
name*, not a shared sector: every member of a set of groups that emit the
same string escalates together, to a fixpoint. That matters because a
sixteen-point sector can straddle an eight-point boundary (NNE spans the
N/NE boundary at 22.5°), so two groups from different coarse sectors can
render the same fine-tier name. Every discriminator is intrinsic
to the group (persisted facts or the persisted id). No rank, count, or
sort order participates. Thus importing another colliding group (bulk
historical imports included) never renames groups already named. A
discriminator lengthens only for the groups that share its prefix. Thus an
arrival cannot change a name it does not collide with, and names revert
when the collision goes away. (Read-time derivation follows the current
representative, so a re-pick would move a derived base name and token; the
store prevents that by materializing names — see below.) User-assigned names are returned
verbatim and never participate in disambiguating others. The
derivation is a pure function of the input set: input order decides
nothing. The loop-closure threshold
(`defaultLoopClosureDistanceMeters`, 100 m) lives on `WorkoutRouteGroup`,
the single product copy of the number.

Derived names are **materialized**, not recomputed on every read. A group
carries two fields: `name` (user-assigned) and `derivedName` (automatic).
Display is `name ?? derivedName ?? fallback`. `settleRouteGroups()` runs
before a change to route groups is saved. It fills `derivedName` for any group that has a
representative summary but no stored name. Thus a group is named once, when
it is first persisted, as a set lookup against every name already stored.
A newcomer that collides refines to the first free rung of its own ladder
(bare, eight-point, sixteen-point, id digest), and the name already shown
stays put. Stored names are then frozen. A representative change (a user
pin, or the quality rule re-picking when a joiner outranks the current
representative) moves neither the base name nor the compass token. The
trade-off is that a stored name describes the representative the group had
when it was first saved, and only a rename changes it. Renaming is
non-destructive: clearing a rename returns the stored original. User-named groups get a derived name too, chosen
after the unnamed ones so it collides with nothing. Missing
names are materialized once, against the whole set. Both fields are optional on the value type until
materialization.

Manual controls: rename, merge two routes, remove a run from a route
(evaluated-nil marker), and pin a representative. A full re-cluster action
replays the greedy rule chronologically with progress and cancellation,
replaces the groups in one save (cancelled or failed passes leave
the previous groups untouched), and carries over user names, derived names,
and pins whose referenced workouts still cluster together. When several
previous groups' reference workouts land in one new group, the previous
group contributing the most members to it wins, then the one whose
contributed members start earliest. The others' names are dropped. A merge
moves the source route's members into the target, which keeps its own name
and pin.

The All Runs query filter and the Personal Heatmap filter row both gain a
"route" restriction. The filter evaluates `WorkoutLibraryEntry.routeGroupID`
through the ordinary query service and is saved-query compatible. Each
route entry in both menus carries a secondary line with its run count and
month span ("5 runs · Mar – Aug 2026"). `RouteGroupMenuDetail` derives it on
the fly from library entries (the same `routeGroupID` membership that the
filter evaluates), and it is never persisted. The Routes destination and
selected route are transient table state; neither is restored on relaunch.

The route detail shows best, median, and latest active pace over the members
with a valid pace. The "Active Pace over Date" chart draws only when at least
two members have an active pace. With no routes, the workspace shows "No
routes yet". While runs wait for assignment, the header also gives their number,
for example "2 routes · 3 runs awaiting analysis".

### Workspace navigation

`AppWorkspaceMode` is `.workout`, `.comparison`, `.personalHeatmap`,
`.trends`, `.personalRecords`, `.routeGroups`, or `.workoutLibrary` (All
Runs). These modes are mutually exclusive. Selecting a workout leaves
heatmap. Entering comparison leaves heatmap. Heatmap calculation runs off the
main actor and does not block normal library interaction beyond heatmap-local
loading indicators.
`ContentView` applies one `fillsWorkspace()` modifier to the detail column, so
every workspace is pinned to the window height.

### Library-level revision discipline

Derived, library-level workspaces invalidate through lightweight revision
tokens rather than by observing mutations: the Personal Heatmap cache key,
the Trends request key, and the workout-detail records revision
(`AppState.personalRecordsLibraryRevision`). One rule governs all of them:
**a revision changes once per semantic pass, never per item inside a pass.**
A backfill that computes records for N workouts mutates the in-memory
library N times but bumps the revision exactly once, when the pass
finishes. A per-item bump would make a visible view re-derive the whole
library once per completed workout. This causes quadratic work during one pass
and visible re-render churn. Treat it as a rule, not a
per-feature decision. Progress a consumer must see per item (import counts,
backfill progress) belongs to that feature's own published state, never to
library-wide invalidation tokens.

### Application scene and presentation continuity

`RunPlayStudioApp` owns one stable-ID SwiftUI `Window` and one `AppState`.
`ContentView` is an injected root view and does not construct a second
production coordinator. `RunPlayStudioEntryPoint` is the process entry point
and launches `RunPlayStudioApp`. In debug builds only, it first routes a
`--demo-assets` launch to the headless README media generator
([demo-assets.md](demo-assets.md)). That mode never constructs `AppState` or
opens a window. Closing and reopening the main window in the same process reuses
the app-owned state. Native macOS window restoration owns frame, minimise, zoom,
and full-screen behavior.

`ContentView` keeps three workspace values across launches:

- the selected workout ID and the workout-detail tab use `@SceneStorage`;
- sidebar visibility uses `@AppStorage`.

`WorkoutLibraryView` keeps whether its inspector is open, also in
`@SceneStorage`.

The route color mode, the map style, the split-table column choices, the heart-rate zone
settings and the open Settings pane are saved preferences, also in
`@AppStorage`, owned by the views that show them.

Startup is library-first. `ContentView` captures the scene-restored values
before `await appState.startOnce()` and applies them after the library load. An
absent selected-workout ID keeps the library's normal startup selection. An ID
that the library no longer holds falls back to no selected workout and clears
the stored ID. When the library or the workout's data cannot be read, nothing is
selected either, but the stored ID stays for the next launch until another
workout is selected (`AppState.workoutIDToRemember`). A selection made during
the restore wins over it. Subsequent selection and tab changes are mirrored back
to scene storage. Replay pauses when the scene becomes inactive or disappears.

`AppState.startOnce()` is that load. The window calls it, and so do the App
Intents below, so the library loads once whichever asks first.

#### Shortcuts and Spotlight

`RunPlayStudioApp.init()` registers `AppState` with `AppDependencyManager`.
`RunEntity` is a library run as an `IndexedEntity`: identifier, name, date and
distance. `RunEntityQuery` answers Shortcuts from `AppState.libraryRuns()`, with
text search over the name and the date and distance text. `OpenRunIntent` is an
`OpenIntent` that calls `AppState.openRunFromOutside(id:)`, which loads the
library when needed and then takes the same `openWorkout` path as the sidebar.
A run that is gone, an open sheet or a running import, and an unreadable run
each give their own `RunIntentError`. A run that an intent asks for at launch
is not replaced by the restored selection. When the request fails, the
selection is restored.

`RunSpotlightIndexer` (an actor) keeps the Core Spotlight index in step. An
`Observations` sequence over `AppState.indexableLibrary` hands it each new
library as two values that are not copied; the entities are made on the actor.
Every write is one batch that ends with a client state, a digest of the
indexed text. The first library after launch is compared with the stored
state, and a difference replaces the index; later libraries write only the
runs that changed. A write that fails is followed at once by one write of
the whole index. `RunSearchIndex` is the seam that tests replace.
`RunSpotlightIndexer.isEnabled` turns indexing off for a
`RUNPLAY_LIBRARY_ROOT` library and under XCTest, and demos are not library
runs ([privacy.md](privacy.md#shortcuts-and-spotlight)).

The library store remains authoritative for library membership, order,
favourites, tags, route-group assignments, smart collections, and selection
metadata. The rest of the workspace context is transient and resets on
relaunch: destination, All Runs query and smart-collection context, Personal
Heatmap filters, Trends filters and scope, comparison pair and alignment,
replay position and speed, map display mode, selections, sheets, alerts,
caches, query results, and in-progress operations. Replay always starts paused.

### Route metric coloring

Single-workout Apple Maps routes can be colored by Solid, Pace, Heart Rate,
Power, or Corrected Elevation. `RouteMetricProfileBuilder` (Core) is the only
source of interval metrics, distance-weighted relative scales, and
palette-independent buckets. `RouteMetricMapLineBuilder` (Core) coalesces
buckets into a bounded set of `RouteMapLine`s. Studio’s
`WorkoutRouteMapViewModel` caches results off the main actor and does not
rebuild on replay ticks. Its initial availability probe returns reusable metric
profiles, so the selected metric is not built twice. Only lightweight
availability remains cached for later mode switches.

For every non-solid profile, Core performs raw metric extraction and
distance-domain smoothing. Pace, heart-rate, and power then make exactly one
`RouteMetricScaleBuckets.assign` call over a borrowed sample span. The kernel
groups the eligible weighted samples by sort key, constructs the deterministic
numeric scale, normalizes values, assigns buckets, and returns the output
samples and coverage/count summaries by value. Equal sort keys keep source
order, so an equal-weight `+0`/`-0` metric tie has one result
([ruling](rulings.md#literal-translation)).
Corrected elevation intentionally finalizes scale and buckets
in Core (`RouteMetricScaleBucketSwiftFinalizer`). That is
mode-owned ownership, not an error-driven fallback
([ruling](rulings.md#computations-that-are-not-kernels)). Policy `bucketCount` and
output `bucketIndex` use `Int64` so the public Swift `Int` domain is
preserved. Valid intervals may carry positive-infinite weights (coverage may
be `+infinity`). Only finite positive weights contribute to weighted quantiles.
When a scale is known to be impossible after the read-only validation pass,
the kernel returns the output in source order and performs no sort. Core then
creates localized labels and
public intervals in source order. Solid mode makes no kernel call.

Comparison maps keep primary blue / comparison orange identity. The personal
heatmap retains its own density palette. Missing HR is neutral no-data, not a
median fill. Elevation uses `WorkoutAnalysisContext.elevationProfile` only and
requires that profile to be meaningful. Single-point route segments remain as
no-data map-fitting placeholders without being passed to `MapPolyline`.
Preference storage is UI-only (`@AppStorage`). There is no workout migration.
Solid is the default mode. The map and the export sheet share the
`@AppStorage("routeColorMode")` key. A mode the workout cannot color stays in
the menu as "<mode> — Unavailable", disabled, and its help gives the reason.

### WorkoutImporting Protocol

All importers conform to `WorkoutImporting`:

```swift
public protocol WorkoutImporting: Sendable {
    var supportedExtensions: [String] { get }
    func importWorkout(from url: URL) throws -> RunWorkout
    func importWorkout(from input: WorkoutImportInput) throws -> RunWorkout
}
```

The `WorkoutImporterFactory` dispatches by file extension. The SwiftUI file picker allows generic data files. Thus `.tcx` and `.fit` files remain selectable even when the system does not declare dedicated UTIs. The importer factory rejects unsupported extensions.

Every importer passes its output through `RoutePointSanitizer` before any
analysis or persistence.

Untrusted files are read defensively:

- Every `XMLParser` over a user-supplied file sets
  `shouldResolveExternalEntities = false`.
- An entry point that reads a local file checks `url.isFileURL` before any
  `Data(contentsOf:)`, path-based `FileManager` call or `Archive(url:)` open.
  `FileManager.fileExists(atPath: url.path)` alone does not stop a non-file URL.
- `CSVRow.escape` prefixes `'` to a non-numeric field whose first
  non-whitespace character is `=`, `+`, `-` or `@`. Leading tabs and carriage
  returns go through the whitespace-trimming slow path. Never add whitespace
  to `dangerousPrefixes`, which would escape ordinary fields such as `\tHello`.

### FIT activity decoding

`FITParser` reads the file with Garmin's FIT SDK (`FITSwiftSDK`) and maps the
messages it needs into ordered standard message values before `FITDecoder`
interprets one running activity. Before the SDK decodes, the parser checks the
header and the file size, and the SDK's `Decoder.checkIntegrity()` checks
both CRCs; a listener (`FITMessageCollector`)
enforces the resource limits and cancellation during the decode. Files with
compressed-timestamp record headers are refused: the SDK does not read them.
It retains
file-ID, record, event, lap, session, activity, and device-info messages in
source order. `FITDecoder` selects one unambiguous GPS-bearing running session,
filters its records and timer events, and assigns `routeSegmentIndex` values so
normalization, analysis, replay, and map rendering do not bridge pause/resume
gaps. The implementation targets common running activities. Field numbers and
the `sport` enum come from the SDK's profile. Developer data fields are
decoded: the SDK binds each developer field to the field description known
when it reads the record's definition message, and skips the field's values
when no description came before that definition, so the import report cannot
count them. The importer
scales each raw value after parse with the scale and offset of the description
the SDK decoded it with; for names, units and statistics, the latest description
of a field wins, as in the SDK.
Recognition is name-based,
with the application identity retained as provenance. Recognized running power
and running dynamics map onto `RoutePoint` fields. Unrecognised fields persist
as metadata plus statistics (`WorkoutDeveloperFieldSummary`). Component
accumulation stays out of scope, and accumulating fields decode as
instantaneous samples. Native record running dynamics (fields 39/41/83/84/85)
and native power (field 7) also decode, under the same per-metric precedence.
A developer value wins, and the native field fills what the developer path left
absent. The summary records which source supplied each. Other
unsupported FIT profile features remain skipped rather than interpreted.
Selected-session `total_elapsed_time` and `total_timer_time` are validation
signals only. Route timestamps and timer-derived segment indexes remain the
cross-format source of truth. A difference greater than five seconds or two
percent of the route-derived value, whichever is larger, produces an import
warning without replacing the route result.

### RouteQualityProcessor

`RouteQualityProcessor` is the UI-independent, local-only normalization
boundary. Importers choose a distance policy and then hand raw points to the
same ordered stages:

1. validate coordinates and optional numeric fields, normalize point order and
   elapsed values, and discard invalid source speed/pace samples;
2. identify an isolated interior coordinate spike only when both adjacent legs
   imply excessive speed, the direct neighbour bridge is plausible, and the
   detour is both materially longer and sufficiently distorted;
3. introduce an implicit segment boundary only when a large relocation is
   supported by implausible speed or a long interval and the following points
   form a coherent cluster;
4. normalize cumulative distance without adding distance across explicit or
   inferred segment boundaries and record per-segment provenance;
5. sanitize altitude for analysis without replacing finite source altitude on
   `RoutePoint`;
6. smooth each continuous, non-missing altitude run in the distance domain;
7. calculate threshold-confirmed ascent and descent independently per run; and
8. return retained points, an aligned `ElevationProfile`, persisted diagnostics,
   distance provenance, and non-fatal warnings.

`RoutePointSanitizer` remains a compatibility entry point and delegates to this
processor. Existing explicit route segments are authoritative. First/last
points and adjacent spike candidates are retained because they lack the
neighbourhood evidence required for conservative removal. Invalid or ambiguous
signals fall back to valid-coordinate behavior rather than deleting a route.
No map matching, routing, network elevation, telemetry, or source-file rewrite
is involved.

### RouteQualityPolicy defaults

All tunable route and elevation thresholds live in `RouteQualityPolicy`. The
running defaults deliberately favour retention:

| Policy value | Default | Role |
| --- | ---: | --- |
| Maximum plausible running speed | 12 m/s (43.2 km/h) | Evidence for coordinate discontinuities, never a sole rejection rule |
| Maximum source speed | 15 m/s (54 km/h) | Rejects impossible device speed so normalized geometry can derive a replacement |
| Stale zero-speed movement threshold | 1 m/s | Treats a recorded zero as missing when normalized movement clearly continues |
| Maximum stationary source speed | 1 m/s | Treats a positive device speed as stale when normalized geometry is stationary |
| Maximum source-speed/geometry disagreement | 4× | Rejects a supplied speed that materially disagrees with its normalized step |
| Maximum useful horizontal accuracy | 100 m | Poor accuracy can support a spike decision only when neighbours are better |
| Coordinate-spike minimum excess / distortion | 200 m / 3× | Requires a substantial detour through an isolated candidate; good neighbour accuracy may halve only the excess requirement |
| Implicit-gap minimum jump / long interval | 200 m / 120 s | A long interval is supporting evidence only when the route also relocates |
| Long-gap cadence discontinuity | 3× | The suspected gap must be at least three times the resumed sampling cadence, avoiding false gaps in uniformly sparse tracks |
| Relocated-cluster confirmation | 3 points | Uses time-derived plausible speed when timestamps are valid; falls back to a 200 m maximum step only when timing is unavailable |
| Plausible altitude range | -500...9,000 m | Preserves below-sea-level routes while rejecting impossible values |
| Altitude-spike evidence | 35 m deviation, neighbours within 12 m, at most 150 m travelled span | Rejects only a locally unsupported interior or one-sided endpoint vertical spike |
| Short altitude-excursion evidence | At most 2 samples, each at least 100 m from the returned baseline, at most 150 m travelled span | Rejects only an extreme, tightly bounded receiver plateau while retaining sustained terrain changes |
| Elevation smoothing radius | 15 m (30 m full window) | Makes smoothing stable across sampling rates while preserving run endpoints |
| Minimum reliable altitude run | 2 samples | A lone sample may remain displayable but cannot produce meaningful gain/loss |
| Gain/loss deadband | 3 m | Confirms trend reversals before committing ascent or descent |
| Elevation-highlight window | 20% of total distance, clamped to 100...1,000 m | Defines one comparable continuous window for biggest climb/descent |
| Pace-window evaluation step | 10 m | Finds a best effort close to where it starts, while the evaluation budget still bounds the search |
| Elevation-highlight evaluation step | max(25 m, window / 10) | Bounds window evaluations while retaining useful distance resolution |
| Cancellation stride | 2,048 points | Bounds cooperative cancellation latency in long processing loops |

### Distance-source precedence and provenance

A complete, finite, non-negative, monotonic device-distance series is preferred
when the importer can establish it. It is rebased at every compact segment
boundary and is never allowed to decrease. FIT evaluates supplied distance per
segment. TCX and JSON preserve it only when the complete supplied series is
valid. GPX derives distance from retained coordinates. Invalid or missing
series fall back to coordinate distances after spike removal, and neither path
adds a jump across a gap.

`RouteDistanceSource` records the normalized workout as coordinate-derived,
device-supplied, or mixed. `RouteDistanceProvenance` records the
decision for each compact segment. Both are required snapshot fields. GPX
remains coordinate-derived, and other complete monotonic series follow the
importer's distance policy.

### ElevationProfile and WorkoutAnalysisContext

`RoutePoint.altitudeMeters` is the finite altitude read from the source. The
processor does not overwrite it with corrected data. `ElevationProfile` is a
one-to-one derived view that exposes corrected altitude, source-rejection state,
cumulative ascent/descent, corrected altitude at cumulative distance, and
ascent, descent, or signed change over a distance range.

A point's source altitude is its DEM elevation when it has one and its
recorded altitude otherwise. The switch between the two breaks the altitude run
the way a route-segment boundary does. `DEMElevationCorrector` writes the DEM
elevation and decides precedence per point. Recorded barometric altitude
outranks DEM. DEM outranks any other recorded altitude and fills missing
altitude. A point that no present tile covers keeps its recorded altitude.

Each continuous non-missing altitude run is processed independently. Broad
range validation first rejects impossible values. Local checks can then reject
one unsupported interior or one-sided endpoint sample, or an extreme plateau of
at most two interior samples, only when the comparison baseline agrees and the
candidate occupies at most 150 m of travelled normalized distance. This
travelled span preserves legitimate switchbacks whose endpoint coordinates
happen to be close. A single rejected interior sample can be filled only from
its immediate reliable neighbours in the same segment. Rejected endpoints and
adjacent rejected samples remain gaps. A centred rolling average then uses a
15 m distance radius and keeps reliable run endpoints. Missing spans and route
boundaries remain gaps. Runs shorter than two samples keep their sanitized
source values but return no meaningful gain/loss.

Gain and loss use a 3 m trend-reversal deadband. Minor oscillations do not
commit ascent or descent. A sustained trend is included, and a confirmed
reversal commits the prior trend exactly once. This is threshold-confirmed
cumulative ascent/descent, not a sum of every positive or negative adjacent
sample.

`WorkoutAnalyzer` creates one immutable `WorkoutAnalysisContext` containing the
profile and its `WorkoutTimeline`, then shares it with summary, split, and
notable-segment calculation. Biggest climb/descent evaluates a window equal to
20% of route distance clamped to 100...1,000 m, stepping by the larger of 25 m
or one tenth of the window. It selects the largest threshold-confirmed
ascent/descent only when the full window has continuous reliable elevation. It
never uses raw endpoints or bridges a gap. UI and platform code receive the
same immutable profile. `AppState` retains context values by workout
(`WorkoutAnalysisContextCache`) rather than using a global mutable cache. Charts, route colouring/projection,
comparison, replay metrics, and exports therefore use the same correction.

### SmoothedSpeedSeries

`WorkoutAnalysisContext` also holds the speed that the app shows at a point.
For each route point, `SmoothedSpeedSeries` gives the time-weighted mean speed
of the 15 seconds centred on that point, clipped to its route segment. A step
between two points has the speed of the point that ends it. It counts for the
time that it overlaps the window, so the spacing of the points does not change
the result. A step without a speed is skipped, and a zero counts as zero. A
segment without a time span uses each point's own speed. The build is linear in
the points: Accelerate running totals, read at the two edges of each window.

Pace is `1000 / speed`. There is no pace at 3,600 s/km or slower. The series
averages speeds, never paces. At a distance between two points of a segment, the
speed is interpolated and then converted. Replay by time holds the distance of
the last point, so it shows that point's own value. While the runner stands
still, many points share one distance, and replay still shows each point's own
value. The metric chart takes its current value from replay for every metric:
the readout, the cursor label and the accessibility value. Only the cursor's
position comes from the distance. A heart-rate reading outside the valid range
is no value: replay and the chart both show none.

The pace and speed charts, their cursor and accessibility values, replay, the
video readout, and both comparison charts read this one series. It is never
stored. The recorded speed and pace of a `RoutePoint` do not change. Exports,
summaries, splits, records, stop detection and route colours do not use the
series.

### MovementProfile

`MovementProfile` is another immutable analysis product created from normalized
route points and the authoritative `WorkoutTimeline`. It classifies same-segment
intervals as moving, stopped, paused, or uncertain using geometric speed,
displacement, cumulative distance, dwell time, and hysteresis. A resumed state
requires sustained evidence by duration or distance. Paused intervals remain
owned by `WorkoutTimeline` and never count as moving or stopped. Uncertain
active time counts as moving. Sparse or irregular timing uses the conservative
fallback `moving = active`, `stopped = 0`. Compact `MovementDiagnostics` are
persisted, while detailed interval state is derived at runtime.

JSON summary export carries route-distance provenance, quality diagnostics,
warnings, and an `elevationAnalysis` description. Segment JSON pairs
`elevationMetric` with `correctedElevationValueMeters`. Corrected ascent and
descent are positive magnitudes matching the UI subtitle. Split CSV uses
`Corrected_Elevation_Gain_m`. Segment CSV pairs `Elevation_Metric` with
`Corrected_Elevation_Value_m`. PNG summary labels use `Corrected Gain` and
`Corrected Loss`. Raw route-point altitude remains source data in snapshots.

### WorkoutTimeline

`WorkoutTimeline` is the UI-independent clock and distance authority consumed by
`WorkoutAnalyzer`, `SplitCalculator`, `SegmentDetector`, `PlaybackEngine`,
`WorkoutComparisonService`, and export models. Its elevation APIs delegate to
the `ElevationProfile` supplied by the shared analysis context rather than
maintaining a raw-delta implementation.

- elapsed time is the final timestamp minus the first timestamp, falling back
  to normalized per-point elapsed values only when timestamps do not span;
- active time sums positive adjacent deltas within one route segment. The
  timestamp-free fallback treats elapsed time as active because it cannot infer
  pauses;
- paused time is elapsed minus active;
- distance sampling returns both clocks and never interpolates geography across
  a segment boundary;
- duplicate-distance range starts use the resumed point, while range ends use
  the pre-pause endpoint;
- replay lookup returns the latest real point whose elapsed time is at or before
  the replay clock.

Global kilometre splits and pace windows may span route segments because their
distance axis is cumulative. Primitive time, elevation, smoothing, and
coordinate interpolation remain segment-local, so no synthetic cross-gap
sample is created. A split may aggregate corrected ascent from multiple
continuous runs while interpolation remains confined to each run.

### Workout library persistence

`SwiftDataWorkoutLibraryStore` keeps the library in one SwiftData store,
`Library.store` in the library folder. Its `@Model` classes are internal to
RunPlayCore's persistence code. No model object leaves the store: it takes and
returns `RunWorkout`, `WorkoutSummary` and `WorkoutLibraryState` values. Studio
does not import SwiftData. The [data model](data-model.md#library-store) lists
the records.

- **List and data are apart.** A run has one `RunRecord`, with the values of its
  `WorkoutSummary`, and one `RunPayload`, with the complete encoded
  `RunWorkout`. `WorkoutLibraryStoreActor.loadLibrary()` reads the records only
  and never fetches a payload.
- **Links are UUIDs, not relationships.** Fetching a model also queries its
  to-many relationships, and large data belongs in a separate entity. The store
  deletes dependent rows itself, in the same save.
- **One context for each operation.** Autosave is off and a write ends in one
  `save()`, so it is applied in full or not at all. When something fails, the
  context is dropped. `rollback()` is not used, because it can crash after a
  delete.
- **Only changes are written.** The actor edits a `WorkoutLibraryState` value and
  the store writes the rows that differ. Selection and favourites, the most
  frequent edits, write one row without reading the others.
- **A run's data is read outside the actor.** Opening a run does not wait for a
  library pass. A lock keeps the read apart from a write: Core Data traps when a
  fetch meets a save that replaces the same external file. The read waits for
  one write at most.
- **Batches stage payloads.** `stageWorkout(_:in:)` collects encoded runs and
  saves their payloads in groups of about 4 MB. The commit inserts all records
  in one save. A payload without a record is invisible to the library. It is
  deleted when the batch is cancelled or fails. After an interrupted batch it is
  deleted at the next launch, once the list is on screen.
- **A damaged run stays listed.** Opening it reports the error, and the other
  runs are not affected. A payload whose embedded `RunWorkout.id` differs from
  its record counts as damaged.
- **A store that cannot be opened is left alone.** The app shows the error and
  the bundled demos. It never deletes, replaces or falls back from the file, and
  the next operation tries to open it again.

`AppState.workouts`, All Runs, the sidebar, Trends, Personal Records and the
duplicate checks of the importers work on summaries. `WorkoutSummary` has no
route, so code that needs one must load the `RunWorkout`.
`AppState.openWorkout(id:)` and `ComparisonViewModel.openComparison(id:)` do
that through `WorkoutDetailLoader`. The previous run stays on screen until the
load ends. A route group loads the runs it draws. A heatmap build streams its
routes: `PersonalHeatmapRoutes` lists the runs that the date filter keeps, the
view model reads them in batches of eight, three batches at a time, and each run
is released once a compact copy of its coordinates is appended. A run whose data
is missing or damaged is left out, and the statistics row says how many were;
the build fails only when no run could be read. Bundled demo runs are not in the
library, so `WorkoutDetailLoader` holds them.

`WorkoutDetailLoader` keeps the last six runs that a view opened, and
`WorkoutAnalysisContextCache` the contexts of the last six runs it served, both
up to 200,000 route points in all. The open run and its comparison are held
by ID outside those bounds, so they are never read again while they are on
screen, whatever was opened since. A task that reads a route once (a route
group's members) does not change which runs stay. A value that could not be
saved (a correction or backfill whose write failed) is held apart from the
saved snapshots until a save succeeds, and a read that a deletion or a library
replacement overtook is not kept. A read that takes longer than 300 ms shows
"Opening run…" over the workspace, for a selection and for a comparison.

### All Runs library browser

The All Runs workspace (`AppWorkspaceMode.workoutLibrary`) is driven by
`WorkoutLibraryViewModel`. Lightweight `WorkoutLibraryEntry` rows and
in-memory `WorkoutLibrarySearchDocument`s support search, filters, and sort
without iterating route points. `WorkoutLibraryQueryService` runs filtering and
sorting off the main actor with cooperative cancellation and stale-result
suppression. All Runs filters never change Personal Heatmap inputs.

In both sort directions, missing dates and missing or invalid pace sort after
valid values. A custom range starts at the start of its From day and ends after
the whole of its To day. A date picked beyond the other bound's day is clamped to
that day. An off bound leaves that side open.

`WorkoutLibrarySidebarPolicy` caps
Favourites (8) and Recent (10, excluding all favourites), with a
one-row Selected Run section when the selection is outside those bounds.
**All Favourites…** clears the search and all other filters and shows the
complete favourites collection as a manual All Runs query. **Delete Run** asks
for confirmation. Deleting the comparison workout clears comparison mode.

The library stores favourites, ordered tags, tag assignments, smart
collections, route groups, and route-group assignments. Order, selection, and
favourites are preserved. Tags are not written into the run data. Smart collections store `WorkoutLibrarySavedQuery` (no membership
IDs). Relative date filters resolve when opened. There is no schema
version and no migration, because no version of the app was released.
`WorkoutLibraryStoreActor.setFavorite` and `updateWorkoutMetadata` persist
favourites and editable name/notes without rerunning analysis.

`SwiftDataWorkoutLibraryStore` and `WorkoutLibraryState` live in `RunPlayCore`.
`RunPlayStudio` supplies the production root URL, and `WorkoutLibraryLoadModel`
applies background load results to `AppState`. Bundled demos are app-bundle resources in
`RunPlayStudio/Resources` (loaded through `Bundle.main`) rather than user
library entries.

When the user library is empty, the two bundled demo runs appear. They are not
persisted, not inserted alongside the persisted library, and cannot be
favourited. An empty persisted library keeps its tags and collections.

Stored run data is current-format only. Loading decodes it without
renormalizing, reanalyzing, or rewriting it, and missing required fields fail
decoding. Normalization still preserves workout identity, metadata, source,
retained route-point IDs, library order, and selection: deliberately rejected
points are removed and segment indexes are compacted when an importer analyzes
a new workout. The app does not read or change the files of an
earlier pre-release library (`manifest.json` and `workouts/`). Import the original
files again.

### Performance and cancellation

Quality processing uses compact segment ranges, rolling distance windows,
reserved arrays, binary-search distance sampling, and linear timestamp-run
resolution. Sorting within source segments bounds normalization at O(n log n).
With `runningDefault`, coordinate, distance, smoothing, and cumulative-profile
work is linear. Neighbourhood confirmation remains O(n × k), where the policy
keeps `k` to at most three relocated-cluster points or two altitude-excursion
samples. No stage scans the full route once per point, and no unsafe global
cache is introduced.

Distance-stepped split, segment, comparison, and chart work uses a fixed
`RouteAnalysisBudget`: at most 100,000 evaluations, scaled to eight evaluations
per route point with a minimum budget of 1,000. Impossible split cardinality is
returned as unavailable instead of allocating an unbounded result.

Long processor, elevation, and derived-analysis loops check cancellation.
Interactive import propagates `CancellationError` instead of converting it to a
parse failure. Analyzer work is assembled in a local copy and assigned only
after quality, summary, splits, and highlights complete. Persistence
checks cancellation before it begins the transaction. A cancelled pass
therefore cannot expose a partially analyzed workout or leave a partial library
entry. `RoutePointSanitizer` uses the same deterministic processor without
task cancellation for synchronous callers.

Hot-path conventions for route-sized work (importers, analysis, map and export
preparation):

- Accumulate in one inline `for` loop rather than chaining `map`, `compactMap`,
  `filter`, `reduce` or `+` over a route array. Each chained step allocates a
  throwaway O(n) buffer or pays a closure call per element. When several
  arrays derive from one source, build them in the same loop with
  `reserveCapacity`. Find the first or last non-nil value with `for case let`,
  not `compactMap { $0 }.first`.
- Precompute a reduction that depends only on immutable construction inputs once
  in `init`.
- Cache `DateFormatter` and `ISO8601DateFormatter` as `static let`, never one
  per parse, cell or render. `DateFormatter` is `Sendable`.
  `ISO8601DateFormatter` is not, so a shared instance sits behind a `Mutex`.
  `Date.formatted(date:time:)` is slower than a cached formatter and has no
  `.medium` date style, so it is not a drop-in replacement on model paths.
  Measure before replacing a cached formatter, and test the style against a
  reference `DateFormatter` in a non-English locale.

### RoutePointInterpolator

Distance-based interpolation helpers used for route coordinates and chart
metrics. Pause-aware clocks and split boundaries use `WorkoutTimeline` instead:

```swift
public enum RoutePointInterpolator {
    static func point(at distance: Double, in points: [RoutePoint]) -> RoutePoint?
    static func firstIndex(atOrAfter: Double, in: [RoutePoint]) -> Int?
    static func lastIndex(atOrBefore: Double, in: [RoutePoint]) -> Int?
}
```

Corrected elevation comes from `ElevationProfile`; pause-aware heart-rate
queries come from `WorkoutTimeline`; the pace and speed that the app shows come
from `SmoothedSpeedSeries`.

### Averages of sensor readings

`TimeWeightedMean` is the one rule for the average of heart rate, power, cadence
and running dynamics. Each interval between two neighbouring valid readings of
one route segment counts at their mean, weighted by its active time, so the
recording interval does not skew an average. The two readings must be at most
60 seconds of elapsed time apart (`maximumSeriesGapSeconds`). A missing reading
between them does not end the interval, because many devices record heart rate
less often than position. The rule is the same for route points and for a
standalone series. If no interval counts, the result is the plain mean of the
valid readings.

`WorkoutAnalyzer` uses it for the summary, and `WorkoutTimeline` for splits,
highlights and records. `RecordedLapMetricIndex` holds its running totals in a
`TimeWeightedMeanIndex`, so a lap's average still takes constant time.
`HeartRateZoneTimes` sorts the same intervals into zones.
`TimeWeightedMeanTests` checks that the summary, a split and a lap over the same
range agree.

The charts speak the summary's averages for pace, speed, heart rate and power,
so they agree with the header and the panels.

### Heart-rate zones and grade-adjusted pace

Both are derived when a run is shown and never stored, so every run in the
library has them without a new import.

- `HeartRateZones` holds five lower limits in whole bpm, from the maximum and
  the percentages the user enters in Settings → Heart Rate
  (`HeartRateZoneSettings`, in local preferences). Without a maximum there are
  no zones; the app never estimates one.
- `HeartRateZoneTimes` reads the readings of `RunWorkout.heartRateSamples`: the
  route points or a standalone series, with or without a route. It counts the
  intervals of `TimeWeightedMean`, each at the mean of its two readings, on the
  active clock. The rest of the active time is time without a reading: before
  the first valid reading of a segment, after the last one, and between valid
  readings more than 60 seconds apart. Below zone 1, the zones and the time
  without a reading add up to active time.
- `GradeAdjustedPace` estimates the flat pace that would take the same effort in
  a race. It uses the pace at each gradient relative to the flat, from hill-race
  records ([Kay 2012](https://doi.org/10.1515/1559-0410.1456)), with gradients
  clamped to -25% and 32%. It reads corrected altitude in windows of about 100 m
  inside reliable elevation runs, adds up the flat distance that takes the same
  effort as each window, and spreads the active time over that distance. A
  stretch has a value only if 90% of its distance has a gradient. It is an
  estimate beside the active pace; records, trends and exports do not use it.

### WorkoutComparisonService

Distance-mode comparison remains equal cumulative distance. Route-Aware
comparison is a separate optional path implemented by
`ConstrainedDynamicTimeWarpingAligner` and owned at the UI boundary by
`ComparisonViewModel`. The primary workout is never offered as its own
comparison.

```swift
public struct WorkoutComparisonService {
    public func compare(primary: RunWorkout, comparison: RunWorkout) -> WorkoutComparisonSummary
    public func compareSplits(primary: RunWorkout, comparison: RunWorkout) -> [SplitComparison]
    public func compareRecordedLaps(primary: RunWorkout, comparison: RunWorkout) -> [RecordedLapComparison]
    public func compareMetricsOverDistance(primary: RunWorkout, comparison: RunWorkout, sampleIntervalMeters: Double = 100) -> [ComparisonMetricPoint]
    public func metricsAtDistance(_ distance: Double, primary: RunWorkout, comparison: RunWorkout) -> ComparisonDistanceMetrics
}

public protocol RouteComparisonAligning: Sendable {
    func align(
        primary: RunWorkout,
        comparison: RunWorkout,
        primaryContext: WorkoutAnalysisContext,
        comparisonContext: WorkoutAnalysisContext,
        policy: RouteAlignmentPolicy,
        isCancelled: @Sendable () -> Bool
    ) throws -> RouteAlignmentSnapshot
}
```

**Distance mode** clamps metric series to the common distance, filters
non-finite metric values, handles missing heart-rate/elevation data, and
returns warnings instead of crashing on weak comparisons. Summary comparison
distinguishes elapsed, active, paused, active-pace, and elapsed-pace deltas.
At selected distance, `WorkoutTimeline` supplies elapsed and active time plus
cumulative active pace. Route coordinates still use segment-local
interpolation. Runs with materially different pause durations receive an
informative warning. Recorded laps are paired by ordinal only and are never
presented as route-aligned intervals.

**Route-Aware mode** matches geographic route shape with constrained DTW:

- segment-aware resampling in distance space (preferred 20 m, cap 2 000 samples)
- shared local metre-space origin (same policy family as comparison projection)
- geometry-only point cost (spatial separation + heading + progress); never pace/time/HR/elevation
- Sakoe–Chiba-style band, warp-run caps, bounded open prefix/suffix
- opposite-direction probe rejects cumulative-time alignment when reverse is preferred
- gap-preserving alignment blocks; mapping never interpolates across blocks
- matched-section clocks start at the current block’s start anchor
- quality: Excellent / Good / Limited / structured unavailable reasons
- complexity O(samples × bandWidth); slider lookup does not recompute DTW
- in-memory cache only; alignment paths are never written to disk

The path solve runs in a kernel. The split is:

| Layer | Responsibility |
| --- | --- |
| **RunPlayCore** kernels (`RunPlayCore/Sources/Kernels`) | Bounded band-packed constrained-DTW path solve: band radius, unmatched prefix/suffix expansion, packed row layout, band-cell budget validation, geometry-only point cost, open-beginning seeding, constrained transitions with fixed diagonal → primary-only → comparison-only tie priority, consecutive-warp capping, open-suffix endpoint selection, deterministic path reconstruction |
| **RunPlayCore** | `RouteAlignmentSampleBuilder` compact alignment samples, route-direction detection, the `RouteAlignmentDtw.solve` call, alignment blocks and anchors, diagnostics and quality classification, public alignment models |
| **RunPlayStudio** | `ComparisonViewModel` cache, task lifecycle, request-generation stale-result suppression, Compare/Map/Chart UI |

Bounds and boundary semantics:

- at most **2,000 samples per route** (`RouteAlignmentPolicy.maximumSamplesPerRoute`)
  and at most **4,000,000 band cells** (`maximumBandCells`), the latter checked
  as an estimate before allocation and exactly after the packed layout is built;
- **one kernel call per alignment attempt**. Neither the aligner nor the grouping
  matcher calls a kernel per row or cell;
- input spans are borrowed synchronously and the kernel returns an owned path
  only on success;
- cancellation is checked before and after the kernel call and while Core builds
  the input or reads the output, not inside the solve;
- `resourceLimit` surfaces as `.unavailable(.resourceLimit)` and `noPath` as
  `.unavailable(.routesTooFarApart)`. Contract violations surface as
  `.unavailable(.algorithmFailure)`.

Whole-workout summary cards, kilometre splits, and recorded laps remain
independent of alignment mode.

Replay remains on elapsed time, so its total duration equals summary elapsed
time. Inside a route gap the clock advances while the marker, distance, point
metrics, and active time remain at the stop endpoint. The resume point appears
only at its exact timestamp. No pause coordinates are synthesized.

### RouteMapCanvas

`RouteMapCanvas` is the shared SwiftUI MapKit surface for single-run,
comparison, and personal-heatmap maps. It owns a `MapCameraPosition`, draws `MapPolyline` and
`Annotation` content, and shows MapKit's own pitch toggle (2D/3D), compass and
zoom buttons. The camera fits the content, and fits it again when the view
changes size, until the user moves the map or the camera follows the runner. The
2D/3D state changes the same map camera:

- realistic elevation in both modes;
- `MapCamera.pitch` of 0° versus a pitched perspective

The map style is one saved preference for every route map
(`RouteMapStyleChoice`: standard, satellite or hybrid, in `@AppStorage`). The
canvas reads it and sets the matching `MapStyle`. On satellite imagery the
route lines are 1.5 pt wider and a stretch without metric data is white, not
gray. Exports do not read this preference: the summary card and the video keep
their own map.

#### Open in Maps

`MapsOpener` makes an `MKMapItem` for the current replay point, names it by
its distance along the run, and calls `openInMaps`. The call is a closure, so
a test checks the item and Maps does not start. The single-workout map's
button and the View menu command do the same.

#### Follow Runner

The single-workout map has a **Follow Runner** toggle, also in the View menu.
While it is on, `MapReferenceView` passes each replay tick to
`RunnerFollowCamera`, a value type with no MapKit in it. Replay ticks 30 times a
second; `RunnerFollowCamera` lets through one camera target each 250 ms, counted
in the run's own time at the replay speed, so a late tick does not change which
point is next. A target comes at once after a seek (`ReplayController.seekCount`
tells a short seek from playback) and at the start of a route segment. A drag is
many seeks, so it also gives one target each 250 ms, and its last point is held
until it is due. In 3D, `RouteMapCanvas` gives each target along the route to
`mapCameraKeyframeAnimator`, which moves and turns the camera at an even speed
until the next target is due: the first point 250 ms or more ahead, at most 2
seconds away. A new `MapCameraPosition` cannot do this: MapKit moves to it in
about 0.3 seconds, whatever `withAnimation` asks for, and turns the map at once.
A seek and a 2D move are such a short move.

- **3D:** the camera centre is the runner and its heading is the direction of
  travel. The direction is the bearing between the route points 40 m behind
  and 40 m ahead in the same route segment, then smoothed over several
  targets, so GPS noise does not turn the map. While the runner stands (the
  speed limit of moving time), the last heading stays.
- **2D:** the map stays north up, and moves only when the runner leaves the
  middle 60% of the visible region.
- **Zoom:** following keeps the camera distance the map has when it starts,
  up to 6 km. From a wider view, such as the whole route, it goes to 1.2 km.
- **Off:** moving, turning, tilting or zooming the map, **Fit Map**, and
  another run turn following off (`MapCameraPosition.positionedByUser`). It
  starts again only from the toggle. A seek, a pause and a change of replay
  speed leave it on.
- **Reduce Motion:** the camera moves to each target without animation.

`ReplaySpeedPicker` is an `Equatable` view under `.equatable()`. Without that,
`ViewThatFits` measured both speed pickers on every replay tick, and a tick
took longer than its 33 ms.

`RouteMapContent` filters invalid coordinates, computes fitting bounds, and
interpolates selected-distance markers without introducing another renderer.

## Dependencies

### Quick Look preview extension

`RunPlayStudioQuickLook` is an app extension that the app target embeds in
`Contents/PlugIns`. Finder asks it for the preview of a GPX, TCX or FIT file.
It is a sandboxed target: its entitlements are App Sandbox and read-only
access to the file, and the app itself has none
([ruling](rulings.md#distribution-portable-zip-on-github-releases)).

The extension holds one class, `PreviewProvider` (a data-based
`QLPreviewProvider`). The work is in `RunPlayCore/Sources/QuickLook`, where
the package tests reach it:

- `WorkoutFilePreview.load(fileAt:)` imports the file with
  `WorkoutImporterFactory`, so there is no second parser and the importers'
  byte and point limits hold. An importer's error becomes the preview's
  message. The importers block and cannot be cancelled, so the import has a
  thread of its own and a time limit of 10 seconds gives a message as well.
- `WorkoutFilePreviewRoute` holds the route as `MKMapPoint` values, one line
  per route segment, and draws it with Core Graphics into a transparent PNG.
  The conversion is arithmetic, so the shape has the proportions of the
  app's map without a map view, tiles or the network. A long route is thinned
  to 4,000 points. Each segment that it draws keeps its first and last point, so
  it is a line. When there are too many segments for that, whole segments are
  left out, spread over the route.
- `WorkoutFilePreviewPage` is the HTML page that Quick Look shows: name, date,
  distance, time and average pace as text, and the route picture by its `cid:`
  name. Text keeps the preview readable by VoiceOver and lets the system's
  light and dark colours apply. Every text from the file is escaped, and the
  page's content security policy allows only that picture and inline styles.

### Quick Look thumbnail extension

`RunPlayStudioThumbnail` is a second app extension with the same sandbox. It
holds one class, `ThumbnailProvider` (a `QLThumbnailProvider`), and no text.
`WorkoutFileThumbnail` in `RunPlayCore/Sources/QuickLook` does the work:
`load(fileAt:)` calls `WorkoutFilePreview.load` with a time limit of 5 seconds
and keeps its `WorkoutFilePreviewRoute`, so the icon and the preview share one
import and one route drawing. `draw(in:size:)` puts the route on a light
rounded card. Without a route, or when the file cannot be read, the provider
gives no reply and Finder keeps the file's normal icon.

macOS 27 sends GPX and TCX files to its own text thumbnail extension, because
their types conform to `public.text`. The provider declares all three types,
and macOS asks it for FIT files.

### Apple frameworks

`RunPlayCore` uses the frameworks that need no UI:

- **Foundation**: models, parsing and analysis
- **SwiftData**: the library store
- **Core Location**: route distances (`GeoDistance`)
- **Accelerate**: running sums, means, minimums and maximums over arrays (vDSP)
- **TabularData** and **Compression**: the Strava activities CSV and GZIP files
- **CryptoKit**: content hashing
- **ImageIO**: DEM tile decoding
- **MapKit** (with AppKit's `NSAppearance`), **Core Graphics**, **Core Text**,
  **Core Video** and **AVFoundation**: map snapshots and video frames

`RunPlayStudio` adds:

- **SwiftUI** and **Observation**: the UI and its state
- **Swift Charts**: the metric, comparison, Trends and Routes charts
- **MapKit**: one SwiftUI map with a top-down and a pitched view
- **AVKit**: the player for a finished video in the export sheet
- **ImageIO** and **UniformTypeIdentifiers**: PNG files, file import and export
- **App Intents** and **Core Spotlight**: the Open Run action and the run
  entries in the system's search index

- **User Notifications**: the notice when a video export ends in the background

`RunPlayStudioQuickLook` adds **Quick Look UI** (`QLPreviewProvider`), and
`RunPlayStudioThumbnail` adds **Quick Look Thumbnailing**
(`QLThumbnailProvider`).

`Package.swift` declares only `.macOS(.v27)`, and every package target is
unconditional.

### Third-Party Dependencies

- **ZIPFoundation** (MIT), exact-pinned in `Package.swift`: ZIP archive access,
  confined to `RunPlayCore`. See
  [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md) and the
  [ruling](rulings.md#zipfoundation-exact-pin).
- **Garmin FIT Swift SDK** (FIT Protocol License), exact-pinned in
  `Package.swift`: FIT decoding in `RunPlayCore`. See the
  [ruling](rulings.md#garmin-fit-sdk).

Direct HealthKit access is not planned. See the
[ruling](rulings.md#apple-health-export-archive-instead-of-direct-healthkit).

## Strava bulk-export archive import

- **RunPlayCore** owns archive-independent candidate models, activities CSV
  reading (TabularData; a row with the wrong number of fields is refused),
  path validation, sport policy, `WorkoutImportProvenance`, and staged batch
  library APIs. It also owns ZIP access through ZIPFoundation, GZIP envelope decoding (Compression framework),
  the `WorkoutImportInput` data importers, SHA-256 content hashing
  (CryptoKit), and `StravaArchiveService` (actor).
- **RunPlayStudio** owns the file picker, review/progress/report sheet, and
  `WorkoutImportModel` orchestration. Archive parsing never runs on `@MainActor`.
- Staged runs are saved to the library store in small groups and stay invisible
  until one save lists them all. The personal heatmap refreshes once after commit.
- `StravaArchiveService` reads and deduplicates the selected candidates in
  order on the actor, parses up to
  `WorkoutArchiveSecurityPolicy.parsingConcurrency` of them at a time outside
  it (`parseWindow`; two by default, one makes the import serial), and records and stages them in selection order, so the
  report, the progress and the library are those of a serial import.

## Multi-session FIT import

- **RunPlayCore** owns everything FIT: `FITSportPolicy` (one classifier for scan
  and import), `FITSessionAttribution` (boundary resolution, shared-boundary
  ownership, overlap detection, and the bounded attribution walk),
  `FITSessionMessageIndex` (one-pass record/event/lap buckets per container),
  `FITSessionIdentity`, `FITMultiSessionImportPolicy`, and the
  `FITSessionImportService` actor implementing `FITFileScanning` and
  `FITSessionBatchImporting`.
- `FITImporter.buildSession(index:sessionIndex:suggestedName:provenance:)` is the
  single workout builder. The direct importer resolves the existing
  single-workout selection policy and then delegates to it, so direct and batch
  import can never drift apart. `FITDecoder.decodeRawResult(index:sessionIndex:)`
  is the explicit decode-by-index entry point. No global decoder selection state
  exists.
- Hashing goes through `ContentDigesting`: production uses
  `CryptoKitContentDigest`, and tests can inject a deterministic stand-in.
  The repository forbids hand-rolled hashes.
- **RunPlayStudio** owns `FITSessionImportSession` (main actor) and
  `FITSessionImportView`. `WorkoutImportModel.importWorkout(from:)` sends only `.fit` URLs
  through the scanner. Zero or one session message keeps the direct path. Two or
  more open the review sheet. Scanning and importing never run on `@MainActor`.
- Persistence reuses the same `beginBatchImport` → `stageWorkout` →
  `commitBatchImport` sequence as archive import. No second staging format or
  batch token type is introduced.
- `WorkoutImportServicing.importWorkout` still returns exactly one `RunWorkout`.
  Multi-session FIT is an additional service rather than a weakening of the
  general import contract.

## DEM elevation correction

DEM correction samples terrain heights from a folder of Terrarium PNG tiles the
user downloaded (see [dem-tiles.md](dem-tiles.md)). It adds two kernel calls
and no network access.

- **The kernels** (`RunPlayCore/Sources/Kernels`) plan and sample, never reading
  files or images. `DemTilePlanning.plan` lists the bounded set of XYZ tiles a
  route's bilinear footprints read (columns wrap across the antimeridian, rows
  clamp at the Web Mercator limit). `DemElevationSampling.sample`
  interpolates Core-supplied decoded
  heights at every route point with a per-point status (sampled, invalid
  coordinate, outside the projection, missing tile, implausible height). Both
  share one pixel-footprint function, so the sampler only ever reads planned
  tiles. A property test over seeded routes, including antimeridian and tile
  corners, pins that.
- **RunPlayCore** decides everything that is policy.
  `DEMElevationCorrector` converts the coordinates once, calls the planner,
  hands the planned keys to a `DEMTileSource` (Core work between the two
  kernel calls; the kernels never call back), packs the heights into one
  array, and calls the sampler. It applies precedence per point
  (barometric recorded altitude kept, DEM replacing any other recorded altitude
  and filling missing points, recorded altitude where no tile covers), writes
  `RoutePoint.demAltitudeMeters`, and reanalyzes elevation through
  `WorkoutAnalyzer.reanalyzeAfterElevationChange` (route quality is not
  rerun). It stores `DEMElevationCorrection`.
  `ElevationProfile.build` reads a point's DEM elevation in place of its recorded altitude and
  starts a new continuity group wherever the source switches, so the offset
  between sources never becomes ascent, descent, or a climb highlight.
  `FileDEMTileSettingsStore` keeps the chosen folder in `dem-tiles.json`. The
  store actor runs the resumable library pass and the per-workout re-correct
  and opt-out. `DEMImportElevationCorrection` corrects new imports without
  ever failing them. `ElevationSourceSummary` words the source for the chart,
  its note, the import summaries, and VoiceOver.
- **RunPlayCore** also reads the folder. `TerrariumTileDirectory` decodes
  8-bit RGB(A) PNGs with ImageIO straight from the stored pixel bytes (never
  drawn, so no colour management). It rejects buffered and malformed tiles as
  unreadable and keeps a 64 MiB least-recently-used cache of decoded tiles.
  `DEMTileFolderAccess` scans a chosen folder, bookmarks it with the
  stale-tolerant `SecurityScopedBookmarkStore`, and reopens it. The
  Strava archive importer takes the same import correction.
- **RunPlayStudio** owns the Settings → Elevation pane, the import hooks and
  their coverage reporting, the Workout menu's Correct Elevation and Use
  Recorded Elevation, the elevation chart's break and dashed fallback at a
  source switch, and `applyElevationChanges`, which refreshes every view that
  shows elevation once per change. The analysis-context, route-map, and Trends
  caches key on elevation too, because a correction changes heights without
  changing any point identifier.
