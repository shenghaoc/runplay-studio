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
7. **Persist**: `FileWorkoutLibraryStore` atomically stores the normalized route, provenance, diagnostics, warnings, and analysis snapshot
8. **Control**: `ReplayController` drives an elapsed-clock `PlaybackEngine` whose selected elevation comes from the corrected profile
9. **Render and export**: Charts, route projection/colouring, comparison, and exports consume corrected analysis. Raw imported altitude remains source data. Video export uses an independent `WorkoutVideoReplaySampler` (private `PlaybackEngine`), so live replay state is never mutated. Core owns MapKit map preparation, Core Graphics frames, and AVFoundation encoding. Studio owns the sheet and save panel.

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
  filesystem persistence, file import (`RunPlayCore/Sources/Importers`),
  export, video and map rendering, the macOS services that need no UI, the
  [computational kernels](#computational-kernels)
  (`RunPlayCore/Sources/Kernels`), and the adapters that translate between
  Core models and kernel values (`RunPlayCore/Sources/Engine`). Kernel types
  have `package` access and must not appear in public `RunPlayCore` APIs.
  Core uses the Apple frameworks that need no UI: Core Location for route
  distance ([ruling](rulings.md#apple-frameworks-first)), MapKit snapshots,
  AppKit drawing values, Core Graphics and Core Text frames, AVFoundation
  encoding, ImageIO DEM tile decoding and CryptoKit, plus the exact-pinned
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
  (`RunPlayStudioTests`, hosted by the app) as that project's test target.
  The project uses the package at the repository root as a local package and
  links its `RunPlayCore` product (the test target also links the test-only
  `RunPlayFITTestSupport` product). Its build settings live in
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
│   ├── Engine/                # Adapters between Core models and the kernels
│   ├── Importers/             # File format parsers (JSON, GPX, TCX, FIT, Apple Health)
│   ├── Kernels/               # Computational kernels and their value types (`package` access)
│   ├── Localization/          # coreLocalized and platformLocalized helpers
│   └── Services/              # Analysis, comparison, export, map/video rendering, archive import, DEM tiles
├── TestSupport/
│   ├── Engine/                # RunPlayEngineTestSupport: test-only parity primitives
│   └── FIT/                   # RunPlayFITTestSupport: FIT fixture support (Core and Studio tests)
└── Tests/
    └── RunPlayCoreTests/      # The one package test target (kernel tests in Kernels/, Fixtures/ copied as a resource)

RunPlayStudio/                 # macOS app target of RunPlayStudio.xcodeproj (SwiftUI, Swift Charts)
├── Sources/                   # Synchronized folder: the app target's sources
│   ├── Commands/              # CommandRegistry, focused actions, shortcuts help
│   ├── DemoAssets/            # Debug-only --demo-assets renderer for the README media
│   ├── Localization/          # studioLocalized helper (Bundle.main tables)
│   ├── Models/                # Studio presentation models
│   ├── Services/              # UI-adjacent services (library, PNG/video/comparison-video export, announcements)
│   ├── ViewModels/            # View state management (AppState, ReplayController, PNG/video/comparison-video export)
│   └── Views/                 # SwiftUI views
├── Resources/                 # Folder reference: sample data and fixtures, copied to Contents/Resources/Resources
├── Localization/              # Synchronized folder: Studio's String Catalog, compiled into the main bundle
├── Configuration/             # Build settings (Shared, Debug, Release, app and test xcconfigs)
├── Info.plist                 # The app's Info.plist (version and build from build settings)
└── Tests/
    └── RunPlayStudioTests/    # Synchronized folder: unit tests, hosted by the app

RunPlayStudio.xcodeproj/       # Committed Xcode project (no generator), JSON format (Xcode 27+)
├── project.xcproj             # RunPlayStudio app + RunPlayStudioTests; local package at `.`
├── project.xcworkspace/xcshareddata/swiftpm/Package.resolved   # Xcode's ZIPFoundation pin
└── xcshareddata/xcschemes/RunPlayStudio.xcscheme               # Shared scheme; Test runs RunPlayStudioTests only
```

### Computational kernels

The computational kernels live in `RunPlayCore/Sources/Kernels` and are part
of the `RunPlayCore` module. Every kernel is an `enum` namespace with `package`
access. Core calls each one from exactly one adapter in
`RunPlayCore/Sources/Engine`. This section lists the kernels, the contract every
kernel boundary follows, how each kernel is verified, and what each benchmark
and profile runner measures.

| Engine entry point | Core adapter (file) | Production consumer |
|---|---|---|
| `EngineRouteQuality.process` | `RunPlayRouteQualityBridge` (`RunPlayRouteQualityAdapter.swift`) | `RouteQualityProcessor` |
| `EngineElevationProfile.build` | `RunPlayElevationProfileBridge` (`RunPlayElevationProfileAdapter.swift`) | `ElevationProfile.build` |
| `PersonalHeatmapCoverage.compute` | `RunPlayPersonalHeatmapCoverageBridge` (`RunPlayPersonalHeatmapCoverageAdapter.swift`) | `PersonalHeatmapBuilder` |
| `RouteAlignmentDtw.solve` | `RunPlayRouteAlignmentDtwAdapter` | `ConstrainedDynamicTimeWarpingAligner`, `RouteGroupingMatcher` |
| `SegmentDetection.search` | `RunPlaySegmentDetectorBridge`, over `RunPlaySegmentDetectorAdapter` (`RunPlaySegmentDetectorAdapter.swift`) | `SegmentDetector` |
| `RouteMetricScaleBuckets.assign` | `RunPlayRouteMetricScaleBucketBridge` (`RunPlayRouteMetricScaleBucketAdapter.swift`) | `RouteMetricProfileBuilder` |
| `TrainingLoadKernel.compute` | `RunPlayTrainingLoadBridge` (`RunPlayTrainingLoadAdapter.swift`) | `TrainingLoadCalculator` |
| `DemTilePlanning.plan`, `DemElevationSampling.sample` | `RunPlayDemElevationBridge` (`RunPlayDemElevationAdapter.swift`) | `DEMElevationCorrector` |
| `EngineGeodesy` (coordinate validation, local-metre projection) | `GeoDistance` (`GeoDistance.swift`), which adds Core Location distance | route quality, comparison projection, route alignment, route grouping and the importers |

`RunPlayEngineLimits` projects the engine constants that Core reads: the route
input ceiling (`EngineRouteLimits.maxRouteInputSamples`) and the DEM grid
limits. `EngineCallObserver` counts the kernel calls for the cardinality
tests; it does not count geodesy calls.

#### Kernel ownership

Kernels do no I/O, take no third-party dependency, retain no closure, and call
nothing back. They build with strict memory safety as part of `RunPlayCore`,
and Core reaches them only through the adapters in `RunPlayCore/Sources/Engine`
([ruling](rulings.md#kernels-inside-core)). The kernels have no distance
function: route quality takes one as a non-escaping `EngineDistanceMeters`
argument, and Core passes Core Location's
([ruling](rulings.md#apple-frameworks-first)). The kernels provide the route
input value and its sample ceiling, scalar geodesy primitives (coordinate
validation, local-metre projection), and one kernel per production operation:

- combined route-quality geometry (`EngineRouteQuality`): outlier evidence,
  isolated-point rejection, implicit gap inference, final segment
  compaction, the supplied-distance policy, and normalized cumulative
  distances, in one engine call per route. Swift Core owns stage-1
  validation and the source-speed checks.
- per-workout personal heatmap coverage (`PersonalHeatmapCoverage`): Web
  Mercator projection, grid-cell quantization, effective-segment gap
  breaking, supercover interval traversal, per-workout cell de-duplication,
  and deterministic cell ordering, in one engine call per workout per
  adaptive attempt. The engine returns exactly the cells it found. Core
  owns date filtering, the adaptive resolution loop, cross-workout
  aggregation, the minimum-workout-count filter, and snapshot finalization.
  Core increments the cross-workout dictionary directly from the returned
  cells. The dictionary uses bounded reservation hints, not a product
  limit. `PersonalHeatmapCellID` equality and `Codable` identity remain
  the original X/Y pair.
- the constrained-DTW path solve for Route-Aware comparison
  (`RouteAlignmentDtw`): band radius, packed row layout, band-cell budget
  validation, geometry-only point cost, open prefix/suffix seeding,
  constrained transitions with fixed tie priority, consecutive-warp
  capping, endpoint selection, and path reconstruction, in one engine call
  per alignment attempt.
- the segment and personal-record window searches (`SegmentDetection`):
  fastest 400m, fastest/slowest 1km, biggest climb/descent, and the five
  fixed-distance personal-record windows (fastest 1 mile, 5 km, 10 km, half
  marathon, marathon), in one engine call per `SegmentDetector` invocation.
  Core owns policy calculation, public `SegmentHighlight` and
  `PersonalRecordWindow` construction, UUIDs, titles, subtitles, final
  range metadata, HR averages, cancellation, diagnostics, and persistence.
- the multi-pass `ElevationProfile` build (`EngineElevationProfile`):
  source altitude screening, endpoint and isolated spike rejection,
  short-excursion rejection, supported rejected-sample interpolation,
  continuous altitude-run identification, reliable-run classification,
  distance-domain smoothing, cumulative corrected signed change,
  reliable-interval counting, and deadband-confirmed cumulative
  ascent/descent, in one engine call per profile build. Core owns
  route-point UUIDs, each point's source altitude (DEM or recorded) and the
  continuity break at a switch between them, the public
  `ElevationProfile`/`ElevationProfileSample` models, all distance-query
  APIs, policy ownership, cancellation, diagnostics, and persistence.
- pace, heart-rate and power route-metric scale and bucket finalization
  (`RouteMetricScaleBuckets`): deterministic distance-weighted
  lower/median/upper scale construction, numeric normalization, bucket
  assignment, and numeric summary construction, in one engine call per
  profile finalization. Equal sort keys keep source order, so an
  equal-weight `+0`/`-0` metric tie has one result on every platform.
  Corrected-elevation scale/bucket finalization intentionally stays in
  Swift Core (`RouteMetricScaleBucketSwiftFinalizer`, which makes no engine
  call). That is mode-owned ownership, not an error-driven fallback
  ([ruling](rulings.md#kernels-that-stay-in-swift-core)). Core
  owns raw pace, heart-rate, and corrected-elevation extraction,
  distance-domain smoothing, scale direction, localized labels, public
  route-metric models, availability and caching, map line coalescing,
  cancellation, diagnostics, UI state, and persistence.
- heart-rate training load (`TrainingLoadKernel`): interval-weighted
  Banister TRIMP accumulation and five-zone time bucketing, in one engine
  call per training-load pass over a Core-built array of same-segment
  heart-rate intervals. Core owns interval construction from route points
  (active-time weights that never span a recording gap or pause), the
  athlete-profile policy (resting/max heart rate, coefficient set, zone
  bounds), the measured-versus-estimated decision, the pace/duration
  estimator, public models, cancellation, and persistence.
- DEM tile planning and bilinear sampling (`DemTilePlanning`,
  `DemElevationSampling`), in one engine call each per correction pass. The
  planner lists the exact set of XYZ Web Mercator tiles that bilinear
  samples of a route read. That set includes neighbours within half a pixel
  of a tile edge and across the antimeridian. Coordinates beyond the
  projection limit need no tile. The sampler bilinearly samples
  Core-decoded tile heights at every coordinate. It returns a per-point
  status (sampled, invalid coordinate, outside projection, missing tile,
  implausible height). Both calls share one footprint rule, so sampling
  never reads a tile that planning did not list. Core owns tile
  discovery, file reading and image decoding, the tile budget, elevation
  precedence, public models, cancellation, and persistence. No engine
  source performs file I/O.

The scalar geodesy primitives are the only per-point engine calls in
production: `GeoDistance` forwards coordinate validation and projection to
`EngineGeodesy` for each point it is given, and measures distance with Core
Location. Every other
production operation above is one engine call, and
`EngineCallCardinalityTests` enforces that for the kernels listed under
[Call cardinality](#call-cardinality).

#### Kernel boundary contract

- Core owns every input. The engine borrows it as a `Span` for one synchronous
  call, retains nothing, and calls nothing back.
- The engine returns its output by value: an array with exactly the entries it
  produced, or a result struct. A per-sample kernel returns one entry per
  input sample. No kernel takes a caller-owned output buffer, negotiates
  capacity, or asks for a retry.
- A failed call throws the kernel's typed error (`RouteQualityError`,
  `ElevationProfileError`, `PersonalHeatmapCoverageError`,
  `RouteAlignmentDtwError`, `SegmentDetectionError`,
  `RouteMetricScaleBucketError`, `TrainingLoadError`, `DemTilePlanError`,
  `DemSamplingError`) and returns nothing, so no partial output exists.
- One engine call occurs per production operation; none occurs per sample,
  row, cell, window, tile, or interval.
- Cancellation is cooperative Core work, checked before and after the engine
  call and during conversion and output translation, never inside the call.
- Allocation failure is not recoverable in Swift. Core bounds every input
  before the call (`WorkoutImportResourceLimits`, the alignment sample and band-cell
  limits, the DEM tile budget).
- Kernel types have `package` access, so no kernel type can appear in a public
  `RunPlayCore` signature.

#### Kernel policy

These defaults apply to the kernels. Every kernel boundary also follows the
[kernel boundary contract](#kernel-boundary-contract) above.

Allowed and encouraged in the kernels: value semantics, `package` access,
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
  `primary_sample_count + comparison_sample_count + 1` cells.
- Segment detection returns at most ten candidates: the five
  segment-highlight kinds plus one candidate per personal-record window that
  the route actually covers. The eight internal searches (fastest 400m,
  combined one-kilometre pace, five personal-record windows, and combined
  elevation) each keep their per-search evaluation bound.
- Elevation profile: the output array is the route-sized workspace. The build
  makes no other route-sized allocation.
- Training load is summary-only: every product of the pass (Banister TRIMP,
  five-zone seconds, valid and covered time, interval counts) returns in one
  summary value.
- DEM tile planning returns the tiles strictly ascending by (y, x). The tile
  budget that Core passes bounds it. A route that needs more tiles throws
  the budget error. Core treats that error as "keep recorded elevation for this
  workout", not as a retry signal.
- DEM sampling takes the tiles present as a directory, strictly ascending by
  (y, x) and within the tile budget. The input holds exactly
  `tile_count * tile_size^2` single-precision heights in directory order. The
  engine validates that whole contract before it produces any output. A tile
  absent from the directory is not an error. Each affected coordinate reports
  the missing-tile status and falls back on its own. The engine never reads a
  file, decodes an image, or calls back for a tile.

#### Workout size limits

Supported workout size is bounded in Core, never at the kernel boundary.
`WorkoutImportResourceLimits` defines the product limits once: 1,000,000 route
points per resulting workout and a 100 MB source payload. Every importer and
the `RouteQualityProcessor` preflight read them from there. The engine's
`EngineRouteLimits.maxRouteInputSamples` is an internal safety ceiling 25%
above the product limit. The engine therefore can never reject a route that
the app accepts. Raising the product limit requires raising that ceiling to
preserve the margin. A parity test enforces the relationship. Do not add a
second copy of either number to an importer.

#### Literal translation

Engine numerical code is a literal translation of the C++23 kernels it
replaced, and stays one until a change of behaviour is explicitly decided.
Preserve constants, operation order, and existing limitations. Keep each
multiply and add in its own statement where the original did. The one decided
difference is the `+0`/`-0` scale-bucket tie above. Each golden digest
test (`*GoldenTests.swift`, one FNV-1a-64 digest per CI platform) pins the
outputs bit for bit. A change that moves a digest is a behaviour change and
needs an explicit decision. Do not re-pin a digest to make a test pass. The
reasons are in the
[rulings register](rulings.md#literal-translation-and-golden-digests).

#### Call cardinality

- Route quality: 1 engine call per analysis.
- Personal heatmap: 1 engine call per workout per adaptive resolution attempt.
- Route-Aware DTW: 1 engine call per alignment attempt; never per cell or row.
- Segment detection: 1 engine call per `SegmentDetector` invocation.
- Elevation profile: 1 engine call per build.
- Pace, heart-rate and power scale/bucket finalization: 1 engine call per
  finalization. Corrected-elevation finalization and solid mode: 0.
- Training load: 1 engine call per measured pass; an estimated load uses Core
  scalar arithmetic and makes none.
- DEM elevation correction: 1 planning call and 1 sampling call per correction
  pass; 1 planning call and no sampling call when the route needs more tiles
  than the budget; 0 calls for an empty route. Tile decoding between the two
  calls is Core work outside the kernels.

`EngineCallCardinalityTests` and
`RouteMetricScaleBucketParityTests.testNativeCallCountsByMode` assert these
counts. Both use `EngineCallObserver.observing`. It binds a tally to a
task-local for the duration of the measured closure, so each assertion sees
only the calls its own operation made. The observer is `#if DEBUG` only.
Release builds contain no counter, no lock, and no mutable diagnostic state.

#### Kernel verification

| Kernel | Kernel tests (`RunPlayCoreTests/Kernels`) | Golden digest (`RunPlayCoreTests`) | Adapter tests (`RunPlayCoreTests`) | Runner |
|---|---|---|---|---|
| Route quality | `RouteQualityTests` | none | `RunPlayRouteQualityBridgeTests` | `run-route-quality-benchmark.sh` |
| Personal heatmap coverage | `PersonalHeatmapCoverageTests` | none | `RunPlayPersonalHeatmapCoverageBridgeTests` | `run-personal-heatmap-benchmark.sh`, `run-personal-heatmap-profile.sh` |
| Constrained DTW | `RouteAlignmentDtwTests` | `RouteAlignmentDtwGoldenTests` | `RunPlayRouteAlignmentDtwBridgeTests` | `run-route-alignment-dtw-benchmark.sh` |
| Segment detection | `SegmentDetectionTests` | `SegmentDetectionGoldenTests` | `RunPlaySegmentDetectorBridgeTests` | `run-segment-detector-benchmark.sh` |
| Elevation profile | `EngineElevationProfileTests` | none | `RunPlayElevationProfileBridgeTests` | `run-elevation-profile-benchmark.sh` |
| Scale buckets | `RouteMetricScaleBucketTests` | `RouteMetricScaleBucketGoldenTests` | `RunPlayRouteMetricScaleBucketBridgeTests` | `run-route-metric-scale-bucket-benchmark.sh` |
| Training load | `TrainingLoadTests` | none | `RunPlayTrainingLoadBridgeTests` | none |
| DEM planning and sampling | `DemElevationSamplingTests` | none | `RunPlayDemElevationBridgeTests` | `run-route-quality-benchmark.sh` (DEM section) |
| Geodesy and route input | `GeodesyTests`, `RouteInputSampleTests` | none | `GeoDistanceTests` pin the Core Location distances | none |

- **Kernel tests** exercise each kernel directly. They live in
  `RunPlayCore/Tests/RunPlayCoreTests/Kernels` and run in `RunPlayCoreTests`,
  with the test-only parity primitives of `RunPlayEngineTestSupport`
  (`RunPlayCore/TestSupport/Engine`).
- **Golden digests.** Each golden test runs a deterministic corpus through the
  engine, folds every output field into one FNV-1a-64 digest, and compares it
  with a constant pinned for the macOS arm64 CI platform. The
  scale-bucket constant comes from the Swift kernel, because an equal-weight
  `+0`/`-0` tie is a decided difference. The other constants carry forward the
  bit-for-bit C++ parity proof
  ([ruling](rulings.md#literal-translation-and-golden-digests)). A golden test is
  disabled on a platform with no pinned constant. Kernels that call the
  platform C math library have no golden digest
  ([ruling](rulings.md#literal-translation-and-golden-digests)).
- **No Swift oracles.** Where a kernel has a golden digest, it is the only
  output reference. The
  adapter tests assert behaviour directly (empty and degenerate input,
  contract errors, cancellation, determinism, fixed expected values).
- **Unsafe code.** `RunPlayCore` (kernels included) builds with strict
  memory safety, so each `unsafe` expression is visible in source, and the
  [safe-code ruling](rulings.md#safe-code-by-default) asks each to record its
  reason where it is used.
  The kernels have none. The rest are interop with no safe form: the
  C-variadic `String(format:)` behind printf-exact fixed-point text, C and
  framework interop in the importers and services (zlib, CoreVideo pixel
  buffers, CoreGraphics bitmap contexts, `XMLParser.delegate`,
  `NSImage.cgImage`), and the two AVFoundation objects the video exporters'
  task cancellation handlers reach.

#### Benchmark and profile runners

Every runner is opt-in and local. CI never sets its environment variable, so
the underlying tests skip. Each runner uses a release build and reports medians
on deterministic synthetic fixtures. The benchmarks are absolute Swift
baselines. They time only the production Swift path, print no ratio, and have
no ratio gate. Machine-specific results belong in the PR that ran them, not
here.

The route-quality, DEM, personal heatmap coverage, constrained-DTW, segment
detection and scale-bucket benchmarks print one stable line per case
(`BenchmarkBaselineLine` in `RunPlayCoreTests`):

```text
<Benchmark> <case> <count>=<value> ... iterations=<n> swift_ms=<median> [swift_max_ms=<maximum>]
```

`<Benchmark>` is the test class name, so `grep '^<Benchmark> '` selects one
benchmark's cases from a log. Resident-memory lines use the same prefix with
`bytes=<n>` (or `bytes=unavailable`). The elevation profile and heatmap engine
benchmarks keep their own single-line formats
(`ElevationProfileBenchmark <case> count=<n> swift_ms=<median>` and
`HEATMAP_ENGINE <label> swift=<median> ms`).

| Runner | Gate variable | What it measures |
|---|---|---|
| `scripts/run-elevation-profile-benchmark.sh` | `RUNPLAY_BENCHMARK=1` | `ElevationProfileBenchmark`: the complete adapter on 1,000, 100,000 and 1,000,000 points. The 1,000,000-point case runs on every invocation |
| `scripts/run-personal-heatmap-benchmark.sh` | `RUNPLAY_BENCHMARK=1`, `RUNPLAY_HEATMAP_AGGREGATION_BENCHMARK=1` | the complete heatmap builder (with two independent, non-additive diagnostics), the cross-workout aggregation microbenchmark, and the complete engine path per fixture; `RUNPLAY_BENCHMARK_PRODUCT_LIMIT=1` adds the 1,000,000-point probes |
| `scripts/run-personal-heatmap-profile.sh` | `RUNPLAY_HEATMAP_PROFILE=1` | additive phase profile of one production-equivalent heatmap build across every adaptive pass |
| `scripts/run-remaining-core-hotspot-profile.sh` | `RUNPLAY_CORE_HOTSPOT_PROFILE=1` | phase profile of the Core work around the kernels; `RUNPLAY_PROFILE_FAMILY` selects the family and `RUNPLAY_PROFILE_PRODUCT_LIMIT=1` enables the 1,000,000-point probes |
| `scripts/run-route-alignment-dtw-benchmark.sh` | `RUNPLAY_BENCHMARK=1` | the complete adapter per fixture and in total over six fixtures, and the complete aligner; `RUNPLAY_BENCHMARK_MAX_BAND=1` adds the maximum-band probe and `RUNPLAY_BENCHMARK_PRODUCT_LIMIT=1` the 1,000,000-point probe |
| `scripts/run-route-metric-scale-bucket-benchmark.sh` | `RUNPLAY_BENCHMARK=1` | the scale-bucket finalizer across seven input shapes, plus the map-line section; `RUNPLAY_BENCHMARK_PRODUCT_LIMIT=1` adds the 1,000,000-point cases |
| `scripts/run-route-quality-benchmark.sh` | `RUNPLAY_BENCHMARK=1` | route quality on a 100,000-point mixed fixture (complete adapter, complete `RouteQualityProcessor.process`), then DEM planning and sampling on a 100,000-point route over synthetic zoom-12 tiles; `RUNPLAY_BENCHMARK_PRODUCT_LIMIT=1` adds a 1,000,000-point probe for each |
| `scripts/run-segment-detector-benchmark.sh` | `RUNPLAY_BENCHMARK=1` | the complete `SegmentDetector` path and the complete adapter on a 100,000-point fixture, asserting only that repeated runs give identical results; `RUNPLAY_BENCHMARK_PRODUCT_LIMIT=1` adds the 1,000,000-point probe |

The product-limit probe is not gated uniformly. The elevation runner's
1,000,000-point case has no environment gate. The other runners gate
theirs behind `RUNPLAY_BENCHMARK_PRODUCT_LIMIT=1`. Default-mode runtimes are
therefore not comparable across runners.

#### Route quality

```text
Core stage-1 ordered [RoutePoint]
    → [EngineRouteInputSample] (built once by the Core adapter)
    + optional [UInt8] selection
    → EngineRouteQuality.process(...) throws(RouteQualityError)
    → EngineRouteQualityResult (one output sample per input sample)
    → Core retained points / diagnostics / provenance
    → Core source-speed validation and elevation
```

Core enumerates points in source order and uses the array offset as
`sourceIndex`; point UUID ownership stays in Core. Timestamp values are
exactly `Date.timeIntervalSinceReferenceDate` with no rounding. Optional values
use `Double?` and never use numeric sentinels. The engine exposes no batch
inspection, status, or digest call.

Every kernel follows the
[kernel boundary contract](#kernel-boundary-contract).

#### Geodesy primitives

`EngineGeodesy` provides allocation-free coordinate validation and the
local-metre projection. It has no distance function: route quality takes one
as an `EngineDistanceMeters` argument, and Core passes Core Location's
(`GeoDistance`). The heatmap's Web Mercator grid keeps the sphere radius.

```swift
package struct EngineLocalMeters: Equatable, Sendable {
    package let xMeters: Double
    package let zMeters: Double
}

package enum EngineGeodesy {
    package static let earthRadiusMeters = 6_371_000.0

    package static func isValidCoordinate(latitude: Double, longitude: Double) -> Bool
    package static func projectToLocalMeters(
        latitude: Double, longitude: Double, centerLatitude: Double, centerLongitude: Double
    ) -> EngineLocalMeters
}
```

The projection is a literal translation, not an accuracy redesign. Its
coefficients and operation order are unchanged, including `degrees * pi / 180`
evaluated left to right. It does not validate, clamp, or wrap its inputs, and
it propagates non-finite values. Distance is the one exception to literal
translation: it comes from Core Location on the WGS-84 ellipsoid
([ruling](rulings.md#apple-frameworks-first)).

Swift never contracts floating-point expressions, so a multiply and an add are
always two rounded operations. As a literal-translation rule, each multiply and
each add of an accumulation still stays in its own statement where the original
kernel had it so ([ruling](rulings.md#literal-translation-and-golden-digests)).
Results can differ between toolchains only through the platform math library.
For this reason, kernels that call it have no golden digest, and the remaining
digests are recorded for the macOS arm64 CI platform.

#### Production combined route-quality geometry

`EngineRouteQuality` exposes one kernel for stages 2–4:

```swift
package enum EngineRouteQuality {
    package static func process(
        _ samples: borrowing Span<EngineRouteInputSample>,
        policy: EngineRouteQualityPolicy,
        distancePolicy: EngineRouteDistancePolicy,
        selection: consuming Span<UInt8>?
    ) throws(RouteQualityError) -> EngineRouteQualityResult
}
```

Route size is bounded in Core, not at the kernel boundary.
`WorkoutImportResourceLimits.maxRoutePointCount` (1,000,000) is the product
limit, enforced by every importer and by a preflight in
`RouteQualityProcessor.process` before the engine input array is built.
`EngineRouteLimits.maxRouteInputSamples` (1,250,000) is an internal safety
ceiling 25% above it, so `RouteQualityError.resourceLimit` means a Core-side
limit failed to run rather than that a user's workout is too long.

Semantics:

- output index matches input index;
- isolated coordinate outliers are rejected; adjacent candidates are retained;
- implicit gaps and explicit source segments form contiguous final segments;
- supplied-distance validity resets per final segment;
- coordinate-derived steps reuse internal geodesy helpers;
- no distance is added across explicit or inferred boundaries;
- point identity and order are preserved.

**Core performs route-size validation, basic field sanitization, sorting,
initial source-segment compaction, source-speed validation, elevation,
diagnostics translation, public models, and persistence.**

**The engine performs production outlier evidence, isolated-point rejection,
implicit gap inference, final segment compaction, supplied-distance policy, and
normalized cumulative distances through one engine call.**

`RouteQualityProcessor` reaches the route-quality kernel only through its
adapter (`RunPlayCore/Sources/Engine/RunPlayRouteQualityAdapter.swift`). Its
per-point coordinate checks and distances go through `GeoDistance`, which
forwards each to the engine's scalar geodesy; those are the only per-point
engine calls in production.

Timelines, splits and projection services remain in `RunPlayCore`; the
file parsers are in `RunPlayCore/Sources/Importers`. Elevation-profile construction runs in the engine (see
[ElevationProfile and WorkoutAnalysisContext](#elevationprofile-and-workoutanalysiscontext)).
Per-workout personal heatmap
route coverage runs in the engine. Cross-workout heatmap aggregation stays
in Core by decision
([ruling](rulings.md#kernels-that-stay-in-swift-core)). See
[Personal Heatmap](#personal-heatmap). The Route-Aware constrained-DTW path
solve runs in the engine. Alignment sample construction, direction
detection, blocks, diagnostics, quality, and aligned metrics remain in Core.
See [WorkoutComparisonService](#workoutcomparisonservice).

`RunPlayCore` remains the only Swift-facing core API and continues to own
app-facing models, `Codable` models, errors/diagnostics, actors,
filesystem persistence, and translation between Core models and engine values.

Each route operation must cross the kernel boundary in one call, never one
call per point.

Heart-rate training load follows the same contract: one borrowed sample span,
a fixed-size `TrainingLoadSummary` returned by value, and a typed
`TrainingLoadError` on failure. Core retains interval weights (never across
recording gaps or pauses), policy, estimation, cancellation, and persistence.

Kernel boundaries:

- combined route-quality geometry: a borrowed `Span<EngineRouteInputSample>`
  and an optional borrowed `Span<UInt8>` selection. Returns one
  `EngineRouteQualityOutput` per input sample.
- per-workout personal heatmap coverage: a borrowed
  `Span<PersonalHeatmapRouteSample>`. Returns a `PersonalHeatmapCoverageResult`
  whose `cells` array holds exactly the de-duplicated cells the engine found,
  strictly ascending by (y, x). There is no capacity negotiation and no retry.
  Core increments its cross-workout counts dictionary directly from the
  returned cells and creates no per-workout `[PersonalHeatmapCellID]` in
  production.
- constrained-DTW path solving: two borrowed `Span<RouteAlignmentDtwSample>`
  inputs (primary and comparison) in one call. Returns a
  `RouteAlignmentDtwPath` whose `cells` array is the path. A valid path never
  exceeds `primary_sample_count + comparison_sample_count + 1` cells. A failed
  solve throws `RouteAlignmentDtwError` and returns no path.
- segment detection: a borrowed `Span<SegmentDetectionSample>`. Returns a
  `SegmentDetectionResult` with a fixed ten-entry inline candidate array and a
  `candidateCount` (at most ten: the five segment-highlight kinds plus one
  candidate per personal-record window the route covers). Each internal
  distance-window search retains its per-search evaluation bound.
- elevation profile construction: a borrowed
  `Span<EngineElevationProfileInput>`. Returns an
  `EngineElevationProfileResult` with one output sample per input route point.
  The output array is the route-sized workspace; the build makes no other
  route-sized allocation. One engine call occurs per profile build. The engine
  performs source altitude screening, spike and
  short-excursion rejection, supported rejected-sample interpolation, run
  classification, distance-domain smoothing, reliable interval tracking, and
  deadband-confirmed cumulative ascent/descent. Core retains route-point
  UUIDs, public `ElevationProfile`/`ElevationProfileSample` models, all
  distance-query APIs, policy ownership, cancellation, diagnostics, and
  persistence.
- DEM tile planning: a borrowed `Span<DemRouteSample>` of coordinates. Returns
  a `DemTilePlanResult` whose `tiles` array holds exactly the planned
  `DemTileKey` values, strictly ascending by (y, x). It is bounded by the tile
  budget Core passes in the policy. The planner's internal tile set never
  grows past that budget. A route that needs more tiles throws
  `DemTilePlanError.tileBudgetExceeded` (the workout keeps recorded
  elevation). That error is not a retry signal. The listed tiles are exactly
  those holding a bilinear corner with non-zero weight, computed by the same
  internal footprint rule the sampler uses. Pixels hold the height at their
  centre, so a sample within half a pixel of a tile edge also needs the
  neighbouring tile. Columns wrap across the antimeridian. Rows clamp at the
  Web Mercator limit (±85.0511°) and never wrap across a pole. Invalid or
  polar coordinates need no tile.
- DEM bilinear sampling: a borrowed `Span<DemRouteSample>` of coordinates, a
  borrowed `Span<DemTileKey>` directory of the tiles present, and their
  borrowed `Span<Float>` heights (`tile_size^2` per tile, row-major from
  the north-west pixel, directory order). It borrows three inputs in
  one call and returns a `DemSamplingResult` with one
  `DemElevationOutputSample` per coordinate: an elevation
  and a `DemSampleStatus` (`sampled`, `invalidCoordinate`, `outsideProjection`,
  `missingTile`, or `implausibleHeight`, reported in that precedence). The
  directory contract (order, key range, budget, height count) is validated
  before any output is produced. A violation throws
  `DemSamplingError.invalidTileDirectory`. A
  missing tile is never an error, only a per-coordinate fallback.
  Interpolation runs between pixel centres over non-zero-weight corners only,
  with each multiply and add in its own statement. Heights
  outside the policy's plausible range, or non-finite, mark the coordinate
  implausible. The heights are single precision because every Terrarium height
  — a multiple of 1/256 m within ±32,768 m — is exact in a float.

### Commands and accessibility

Menu shortcuts are owned by `CommandRegistry` and `WorkoutViewCommands`, with
focused action bundles (`ReplayActions`, `LibraryActions`, `MapActions`) published
from the active workspace. Pure summary text lives in RunPlayCore so its tests
cover spoken semantics without AppKit. See
[accessibility-audit.md](accessibility-audit.md).


### Swift concurrency

Swift 6 strict concurrency is enforced across the package.

- UI state in `AppState` and `ReplayController` is isolated to `@MainActor` and
  uses Combine's `ObservableObject` / `@Published` model.
- Workout-library persistence and mutations are serialized through
  `WorkoutLibraryStoreActor` (an `actor` in `RunPlayCore`).
- `WorkoutImportService` is an `actor` in `RunPlayCore`. Parsing never runs on
  `@MainActor`.
- Values passed across actor boundaries must conform to `Sendable`. Preserve
  the explicit conformances on these `RunPlayCore` models.

Rules:

- Do not add `@unchecked Sendable` merely to suppress a concurrency error.
  Prefer checked conformance. When unchecked conformance is unavoidable for a
  lock-protected or otherwise externally synchronized type, document and test
  the invariant.
- Never mutate `@MainActor` state from a background task directly. Use `await
  MainActor.run { }` or `@MainActor` method dispatch.
- Do not introduce `DispatchQueue` or `OperationQueue`. Use Swift structured
  concurrency (`async`/`await`, `Task`, `actor`) exclusively.
- `RunPlayCore` does not use Combine; Combine observation belongs to Studio's
  view models.

View models use Combine observation:

```swift
@MainActor
class AppState: ObservableObject {
    @Published var workouts: [WorkoutSummary] = []
    @Published var selectedWorkout: RunWorkout?
    // ...
}
```

Match the live source when changing observation rather than migrating the
architecture incidentally.

`FileAppSessionStore` is an actor that performs the session JSON I/O off the
main actor. For what the snapshot holds and when `AppSessionController` applies
and writes it, see
[Application scene and session restoration](#application-scene-and-session-restoration).

Data crosses the layers in one direction, and every hop is an `await`:

```
WorkoutLibraryStoreActor (actor, RunPlayCore)
    ↓ await
AppState (@MainActor, RunPlayStudio)
    ↓ @Published property
SwiftUI View (implicit MainActor)
```

Never skip a layer or call across this chain without `await`.

### UI layer (RunPlayStudio)

`RunPlayStudio` owns all SwiftUI, Swift Charts, app lifecycle, and `@MainActor`
UI state. `RunPlayCore` does not import it.

| Type | Role |
|------|------|
| `AppState` | Central `@MainActor ObservableObject` coordinator. Owns `workouts`, `selectedWorkout`, `workspaceMode`, `replayController` and library operation state. Holds one model per concern: `comparisonViewModel`, `libraryOrganization`, `imports`, `trainingLoad`, `elevationCorrection`, `navigation`, `libraryLoader`, `deletion`, `personalHeatmap`, `trends`, `personalRecords`, `routeGroupsViewModel` and `workoutLibrary`. |
| `WorkoutDetailLoader` | Reads the full `RunWorkout` of a listed summary from the library. Keeps the runs opened last and the workouts that the library does not hold. |
| `LibraryOrganizationModel` | Favourites, tags, smart collections, and workout name and notes, with their editor errors. |
| `WorkoutImportModel` | Every way a workout enters the library: single files, watch folders, Strava archives, multi-session FIT files and Apple Health exports, with their review sheets. |
| `TrainingLoadModel` | The local athlete profile and the training-load passes: the one-off library backfill and the explicit recompute. |
| `AppWorkspaceMode` | Mutually exclusive top-level destinations; the cases are listed in [Workspace navigation](#workspace-navigation). |
| `WorkoutLibraryViewModel` | All Runs search/filter/sort/tag state, smart-collection query context, multi-select, search documents, cancellable off-main queries, stale-result suppression. |
| `WorkoutLibraryView` | All Runs table UI (Tags column), filters, tag/collection sheets, Modified/Revert/Update chrome, empty states, metadata editor. |
| `WorkoutTagViews.swift` | Tag chips, single/bulk tag editors, Manage Tags, Save/Manage Smart Collections. |
| `PersonalHeatmapViewModel` | Dedicated heatmap filters, background aggregation, stale-request suppression, and in-memory cache. |
| `PersonalHeatmapView` | Heatmap workspace UI: filters, statistics, map areas, legend, empty/loading/error states. |
| `ReplayController` | `@MainActor ObservableObject` wrapper around `PlaybackEngine`. Drives timeline, playback speed, and current route point. |
| `ContentView` | Injected root view. Hosts the sidebar and detail split, owns the `.fileImporter` modifier, and delegates import/session lifecycle to app-owned state. |
| `FITSessionImportSession` | `@MainActor ObservableObject` for one multi-session FIT import: security-scoped URL, scan result, selection, phase, progress, report. Holds descriptors only — never decoded FIT messages. |
| `FITSessionImportView` | Import FIT Sessions review / progress / report sheet. Mirrors `StravaArchiveImportView` so keyboard, modal blocking, and dismissal behave identically. |
| `WorkoutDetailView` | Detail host. Provides shared replay controls, metrics panel, and tab picker (Overview / Charts / Splits / Segments). |
| `OverviewView` | Default landing tab. Embeds `MapReferenceView` / `RouteMapCanvas` and passes the current point index from `ReplayController`. |
| `WorkoutRouteMapViewModel` | Single-workout metric route lines: off-main builds, cache, cancellation; does not rebuild on replay ticks. |
| `RouteMapCanvas` | Shared SwiftUI `Map` surface for single-run, comparison, and heatmap maps. Owns `MapCameraPosition`, optional `RouteMapArea` fills, and the 2D/3D pitch toggle. |
| `RouteMetricLegendView` | Focused numeric/no-data/accessibility legend for workout-relative route coloring. |
| `MetricsChartView` | Pace, elevation, HR, speed charts. Drag-to-seek pauses playback and updates `ReplayController`. |
| `CompareView` | Comparison host. Shows the comparison held in `ComparisonViewModel` (`comparisonWorkout`, `comparisonPair`), which `AppState` holds as `comparisonViewModel`. `WorkoutComparisonService` builds the results. The Route-Aware alignment state is in the same model. |

- `RunPlayStudioApp` holds `AppState` and `AppSessionController` as
  `@StateObject`. `ContentView` and dependent views use `@ObservedObject` for
  app state and replay state. Scene ownership and the session snapshot are
  described in
  [Application scene and session restoration](#application-scene-and-session-restoration).
- Chart drag-to-seek: `WorkoutDetailView` pauses `ReplayController`, then calls
  `seekToDistance(_:)` with the distance emitted by `MetricsChartView`.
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
| `@MainActor` state, Combine publishers | RunPlayStudio |
| PNG summary export | Split across layers; see [PNG Summary Export](#png-summary-export) |
| Distance/pace calculations | RunPlayCore |
| Route projection, segment detection | RunPlayCore |
| Workout library file I/O, manifest, persistence | RunPlayCore |
| Logical application-session file I/O and restoration | RunPlayStudio |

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
| **RunPlayCore** | `PersonalHeatmap*` models, the heatmap coverage adapter (`RunPlayPersonalHeatmapCoverageAdapter.swift`), `PersonalHeatmapRoutes` date filtering and compact route collection, `PersonalHeatmapBuilder` adaptive resolution, cross-workout aggregation, and snapshot finalization. The adapter increments the Core counts dictionary directly from the cell array the engine returns, without a production per-workout `[PersonalHeatmapCellID]`. `PersonalHeatmapProjection` maps each cell back to its geographic bounds for display. Core used to keep a Swift copy of the projection and traversal as a reference while the engine was C++; the engine is Swift now, so that copy had no job and is gone |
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
dictionary with a bounded adaptive hint. For each workout the engine returns
exactly the cells it found, and the adapter increments the dictionary directly
from that array. The engine cell type never leaves the adapter, and the
production path creates no per-workout `[PersonalHeatmapCellID]`. The
array-returning adapter call remains available for parity and adapter tests.

`PersonalHeatmapCellID` mixes both signed X/Y coordinates into one 64-bit input
to Swift `Hasher`. That mixed word is neither persisted nor stable external
identity: equality, ordering, geographic meaning, and keyed `Codable` continue
to use the original coordinates. Reservation hints are capped Swift allocation
advice only. They never truncate aggregation or become a product/library limit.

The reasons for keeping aggregation in Core are in the
[rulings register](rulings.md#kernels-that-stay-in-swift-core).

#### Remaining-core hotspot profile conclusion

`scripts/run-remaining-core-hotspot-profile.sh` profiles the remaining active
production paths with production-equivalent Mode A/B decomposition, exact
output digests, a 5% accounting-residue gate, and statistical release timings.
Machine-specific milliseconds live only in profile output, not here.

No further kernel is selected. MovementProfile remains in Core
([ruling](rulings.md#kernels-that-stay-in-swift-core)).

**Intentional Core ownership:**

- `WorkoutLibraryQueryService` over lightweight library entries;
- `RouteAlignmentSampleBuilder` and Core post-DTW block/diagnostics work
  (the DTW path solve runs in the engine);
- route-metric extraction, smoothing, label formatting, public profile
  materialization, and map-line presentation;
- public elevation models, distance queries, and SegmentDetector snapshot
  materialization;
- cancellation, identity, Codable models, and persistence.

Timings are machine-specific and live in benchmark and profile output, not in
this document.

### Trends workspace

Trends is a **derived, library-level** visualization of whole-workout summaries
over time. Like the personal heatmap, it stores nothing per view open. Unlike
the heatmap, it never walks route points at view time either.

| Layer | Responsibility |
| --- | --- |
| **RunPlayCore** | `WorkoutTrends*` models (period, range, scope, summary row, period key, bucket, aggregation), `WorkoutTrendsSummaryRow.make` (summary-only row derivation), `WorkoutTrendsAggregator` (bucketing, range anchoring, gap semantics), `WorkoutTrendsScopeResolver` (scope → workout ID set through `WorkoutLibraryQueryService`), persisted raw ascent/descent totals in `RunSummary` at analysis time, `TrendsAccessibilitySummary` / `TrendsChartAccessibilitySummary` spoken summaries |
| **RunPlayStudio** | `TrendsViewModel` (filters, cancellable off-main aggregation, in-memory revision-keyed cache), `TrendsView` (Swift Charts panels, inspector, navigation), workspace/session/command wiring |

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
extraction, not an engine kernel
([ruling](rulings.md#kernels-that-stay-in-swift-core)).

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

Trends state (period, range, scope kind + collection) participates in session
restoration. The validator repairs raw values, dangling collections, and
unknown destinations. Restoring a session into Trends starts the training-load
backfill, as opening Trends does.

### Personal Records

Personal Records is a **derived, library-level** table like Trends. Best
fixed-distance windows are computed once per workout in the same analysis
pass as segments (one engine detection call produces both) and stored on the
snapshot as `RunWorkout.personalRecords`. The field is optional: absence
(`nil`) is the backfill marker, and a non-`nil` value with zero windows means
the run attempted no window.

| Layer | Responsibility |
| --- | --- |
| **RunPlayCore** kernels (`RunPlayCore/Sources/Kernels`) | The five extra fixed-window fastest searches (1 mile, 5 km, 10 km, half marathon, marathon) inside the existing single segment-detection engine call; canonical window lengths live in engine constants so Core record identity cannot drift |
| **RunPlayCore** | `PersonalRecordCategory`/`PersonalRecordWindow`/`WorkoutPersonalRecords` models, window finalization (HR averages, point ranges), `PersonalRecordsAggregator` (standing bests, strict-improvement progression capped at 10, longest run, corrected-else-raw biggest ascent), the resumable store-actor backfill, `PersonalRecordsAccessibilitySummary` |
| **RunPlayCore** map services | `RouteMapLineStyle.highlight` and gap-split `highlightedRangeLines` for the map emphasis overlay |
| **RunPlayStudio** | `PersonalRecordsViewModel` (scope, off-main aggregation, revision cache, inline backfill state), `PersonalRecordsView`, record click-through, Overview standing-record chips, session restoration |

Semantics:

- **Pause semantics match segments exactly.** Windows continue in cumulative
  distance and may span a recording gap. Pace uses the active clock, so
  paused time never counts. Windows longer than the run are *not attempted*:
  the row shows no value (em dash / "not attempted"), never zero.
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
  walks the whole manifest and reports progress against that total. It skips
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
  marathon run is one evaluation). Core's `RouteAnalysisBudget.boundedStep` raises each step to
  at least `distanceSpan / (maxEvals − 1)` before the engine call. Thus a
  compliant configuration can never exceed the per-search budget. Exhaustion
  degrades to a coarser step, and a candidate is never silently dropped. The
  engine's `SegmentDetectionError.resourceLimit` pre-check remains a
  contract-violation safety net.
- **Click-through.** Opening a record selects the workout, seeks replay to
  the window start, and sets a transient `highlightedWorkoutRange` rendered
  as a heavier same-hue route overlay (split per route segment, so it never
  bridges a pause geographically) and a translucent chart band. Whole-run
  records open the workout without a range. The highlight clears when
  another workout is selected and is never persisted. Opening a record also
  shows the workout's Overview tab.
- **Segments panel.** The panel still lists the original five segment kinds
  first, then any long record window (1 mile and up) this run actually
  attempted, shortest window first. Windows longer than the run are absent,
  not "not attempted" rows. Each record row takes its own display priority
  and reuses its stored `PersonalRecordWindow` id. Thus the order does not
  depend on sort stability, and the row keeps one identity across view
  updates.

Records state (scope kind + collection) participates in session restoration.
The validator repairs dangling scope collections and unknown destinations.

### Heart-rate training load

Per-workout training load is a stored analysis product. The fitness/fatigue
rollup over the library is derived and never persisted.

| Layer | Responsibility |
| --- | --- |
| **RunPlayCore** kernels (`RunPlayCore/Sources/Kernels`) | One summary-only engine call per measured pass: interval-weighted Banister TRIMP, five-zone seconds, and coverage aggregates |
| **RunPlayCore** | `AthleteProfile` (optional birth year, resting/max HR, custom zone bounds, coefficient set) with `FileAthleteProfileStore` at `<library-root>/athlete-profile.json`; `EffectiveTrainingLoadProfile` derivation (measured max wins, else Tanaka `208 − 0.7 × age`, else population default — always disclosed); `TrainingLoadCalculator` interval construction and measured-vs-estimated policy; `TrainingLoadSnapshot` on `RunWorkout.trainingLoad`; the resumable store-actor backfill; `TrainingLoadRollup` daily aggregation and the CTL/ATL/TSB recursion; `TrainingLoadChartAccessibilitySummary` spoken disclosures |
| **RunPlayStudio** | `TrendsViewModel` training-load compute stage (scope-resolution reuse, range-anchored day slicing, revision-keyed cache with a per-snapshot training-load digest), `TrendsView` training-load panel with daily bars + fitness/fatigue/form lines, model preference controls, inline backfill banner, and `TrainingLoadModel` orchestration (profile ownership, import re-stamp, one-pass backfill trigger on first Trends open) |

Semantics:

- **Interval weights are active-time semantics.** The calculator builds one
  interval per adjacent same-segment point pair. An interval's rate is the
  mean of its endpoints when both are valid (30–230 bpm). Recording gaps
  or pauses that span a segment boundary contribute no weight at all.
- **Measured requires real coverage.** Valid heart-rate time must reach both
  300 seconds and half the covered active time. Otherwise the load is an
  estimate. Zone seconds and mean rate exist only on measured loads.
- **Estimates are labelled, conservative, and never silent.** The estimator
  maps average pace onto an assumed heart-rate reserve banded from 0.30 to a
  0.75 cap (duration-only floor 0.50 when pace is unusable). The assumed
  reserve and basis are stored on the snapshot. The bands deliberately
  understate hard strapless efforts rather than inflating load.
- **`trainingLoad` follows the records pattern.** Absence is the backfill
  marker. A present snapshot whose stored `profile` differs from the current
  `AthleteProfile` is the stale marker. One rule covers both. It drives the
  same resumable `WorkoutLibraryStoreActor.backfillTrainingLoad` pass (yields
  between workouts, cancellation keeps completed snapshots and never counts
  as a failure) and leaves `loadLibrary` untouched. Importers analyze with the
  default profile; those snapshots are stale by exactly this rule whenever the
  user configures a profile.
- **The profile is local-only.** It is the only Core-owned persistence
  besides the library store. A corrupt file falls back to the default
  profile rather than blocking anything.
- **The rollup is daily scalar Swift work.** `TrainingLoadRollup` aggregates
  per-day measured and estimated loads (a day with runs but only estimated
  loads is flagged `noHRData` — zero-contribution, never a rest day). It fills
  the contiguous span with rest days. It runs the standard first-order
  recursion `state_d = state_{d−1} + (load_d − state_{d−1})/τ` for fitness
  (default 42 days) and fatigue (default 7). Form is the same-day
  difference. Estimated loads are excluded from the model unless explicitly
  opted in. HR coverage over the window is disclosed in captions,
  hover, and spoken summaries. The Trends panel charts daily load bars
  (estimated days visually distinct and never merged into the model) plus
  the three lines. Time constants and the opt-in are presentation
  preferences and never touch stored snapshots.
- **Trends invalidation follows the library-level revision discipline.** The
  backfill bumps no revision per workout. The pass-end `refreshTrends`
  recomputes once. The Trends request key carries a per-snapshot
  training-load digest so the cache cannot serve a pre-backfill result.
  Import re-stamping happens before the in-memory library update, so the
  normal revision hash (which includes each workout's training load) covers
  it.

### Route grouping (Routes workspace)

Automatic route grouping clusters runs that follow substantially the same
route and shows progression on each route. It is derived library-level
state. Membership lives in the manifest, while geometry never persists beyond
each group's cached representative summary.

Two-stage matching, both owned by RunPlayCore:

1. **Stage 1 — candidate filter (scalar arithmetic in Core).** Per-workout
   `RouteGroupingRouteFacts` (bounding box, endpoints, distance, valid point
   count, discarded-point count) are computed from stored route points. A
   pair is a candidate when the bounding boxes overlap with margin and one
   route's start is near either endpoint of the other (admitting reversed
   traversals). There is no distance-ratio bound. With mutual coverage as the
   guard, it is redundant for correctness. On the 2,000-workout benchmark
   library, it saves 1 of 1,760 stage-2 solves. The bounding-box and
   endpoint tests do the filtering work.
2. **Stage 2 — shape confirmation over the existing constrained-DTW
   boundary.** The pair goes through `RouteAlignmentSampleBuilder` and the
   same one-kernel-call `RunPlayRouteAlignmentDtwAdapter` solve used by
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
0.050 above (a 2 km identical pair at 0.950, the closest accept; the
engine's 10 %-of-length fraction cap makes short routes the coverage
floor, which is why the grid includes one). Prefixes never fail to solve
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
it merges its route-group result into a re-read manifest snapshot before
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
Display is `name ?? derivedName ?? fallback`. Manifest repair runs
before every save. It fills `derivedName` for any group that has a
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
after the unnamed ones so it collides with nothing. Repair materializes
missing names once, against the whole set, and persists exactly the names its
surfaces were showing. Both fields are optional on the value type until
materialization.

Manual controls: rename, merge two routes, remove a run from a route
(evaluated-nil marker), and pin a representative. A full re-cluster action
replays the greedy rule chronologically with progress and cancellation,
replaces the manifest in one atomic write (cancelled or failed passes leave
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
filter evaluates), and it is never persisted. Routes
state participates in session restoration as of session **v5**
(destination only — the selected route is a transient table selection).

The route detail shows best, median, and latest active pace over the members
with a valid pace. The "Active Pace over Date" chart draws only when at least
two members have an active pace. With no routes, the workspace shows "No
routes yet". While runs wait for assignment, the header reads "%d routes · %d
runs awaiting analysis".

`scripts/run-route-grouping-benchmark.sh` compares stage-1 candidate
filtering against brute-force all-pairs matching on a 2,000-workout
synthetic library, asserting both produce identical groups.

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

### Application scene and session restoration

`RunPlayStudioApp` owns one stable-ID SwiftUI `Window`, one `AppState`, and one
`AppSessionController`. `ContentView` is an injected root view. It does not
construct a second production coordinator. `RunPlayStudioEntryPoint` is the
process entry point and launches `RunPlayStudioApp`. In debug builds only, it
first routes a `--demo-assets` launch to the headless README media generator
([demo-assets.md](demo-assets.md)). That mode never constructs `AppState` or
opens a window. Closing and reopening the main
window in the same process reuses the app-owned state. The scene is left on
native macOS restoration for frame, minimise, zoom, and full-screen behavior.

The logical desktop context is separate from `WorkoutLibraryManifest`. The
Studio-owned `AppSessionSnapshot` is stored as bounded, sorted-key JSON at
`Application Support/RunPlayStudio/session.json` through the actor-backed
`FileAppSessionStore`. It contains only restorable values: destination, workout
tab/map presentation, manual All Runs query, active smart collection and its
optional modified working query, heatmap filters, comparison peer/distance/alignment mode/aligned progress,
paused replay scalars, and sidebar visibility. It never contains route points,
map images, caches, query result IDs, selections, sheets, alerts, operations,
or a playing flag.

Startup is library-first. The manifest and organisation load first. Then the
session is decoded, validated against lightweight loaded IDs/policies, applied
once, and only then made active for writes. Invalid or missing references fall
back to a usable workout/manual-library state without an alert. Structural
changes debounce. Replay callbacks are throttled, and pause/inactive/close/
termination paths flush. A failed library mutation does not publish a session
reference until the committed in-memory state is available.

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
`RouteMetricScaleBuckets.assign` call over a borrowed sample span. The engine
groups the eligible weighted samples by sort key, constructs the deterministic
numeric scale, normalizes values, assigns buckets, and returns the output
samples and coverage/count summaries by value. Equal sort keys keep source
order, so an equal-weight `+0`/`-0` metric tie has one result on every
platform. This is the one decided difference from the C++23 kernel the engine
replaced ([ruling](rulings.md#literal-translation-and-golden-digests)).
Corrected elevation intentionally finalizes scale and buckets
in Core (`RouteMetricScaleBucketSwiftFinalizer`). That is
mode-owned ownership, not an error-driven fallback
([ruling](rulings.md#kernels-that-stay-in-swift-core)). Policy `bucketCount` and
output `bucketIndex` use `Int64` so the public Swift `Int` domain is
preserved. Valid intervals may carry positive-infinite weights (coverage may
be `+infinity`). Only finite positive weights contribute to weighted quantiles.
When a scale is known to be impossible after the read-only validation pass,
the engine returns the output in source order and performs no sort. Core then
creates localized labels and
public intervals in source order. Solid mode makes no engine call. Map-line
hysteresis, adaptive chunking, and line coalescing are unchanged.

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
public protocol WorkoutImporting {
    var supportedExtensions: [String] { get }
    func importWorkout(from url: URL) throws -> RunWorkout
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

`WorkoutLibraryStoreActor.loadLibrary()` decodes every workout file and keeps a
`WorkoutSummary` of each: its metadata, totals, records, training load, and a
few facts about its route. The route points are released with the decoded
`RunWorkout`. Nothing derived from them is written to disk.

A workout's manifest key must equal the embedded `RunWorkout.id`. A file whose
embedded ID names another workout cannot be opened later by the ID its summary
reports, so it is not listed: the file and its manifest entry stay, reported
as unloadable like any other unreadable workout.

`AppState.workouts`, All Runs, the sidebar, Trends, Personal Records and the
duplicate checks of the importers work on summaries. `WorkoutSummary` has no
route, so code that needs one must load the `RunWorkout`.
`AppState.openWorkout(id:)` and `ComparisonViewModel.openComparison(id:)` do
that through `WorkoutDetailLoader`. The previous run stays on screen until the
load ends. A route group loads the runs it draws. A heatmap build streams its
routes: `PersonalHeatmapRoutes` lists the runs that the date filter keeps, the
view model reads them in batches of eight, three batches at a time, and each run
is released once a compact copy of its coordinates is appended. Bundled demo runs are not in the library,
so `WorkoutDetailLoader` holds them.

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

The manifest stores `favoriteWorkoutIDs`, ordered `tags`, `tagAssignments`,
`smartCollections`, `routeGroups`, and `routeGroupAssignments`. Order,
selection, and favourites are preserved. Tags are not written into workout
snapshots. Smart collections store `WorkoutLibrarySavedQuery` (no membership
IDs). Relative date filters resolve when opened. There is no manifest schema
version and no migration; missing required fields fail decoding.
`WorkoutLibraryStoreActor.setFavorite` and `updateWorkoutMetadata` persist
favourites and editable name/notes without rerunning analysis.

`WorkoutLibraryPersisting` (the store protocol, of which `WorkoutLibraryStoring` is an
alias), `WorkoutBatchStaging` (batch-import staging),
`FileWorkoutLibraryStore`, and `WorkoutLibraryManifest` live in `RunPlayCore`. The store writes complete
normalized workout snapshots beneath Application Support using atomic writes.
`RunPlayStudio` supplies the production root URL, and `WorkoutLibraryLoadModel`
applies background load results to `AppState`. Bundled demos are app-bundle resources in
`RunPlayStudio/Resources` (loaded through `Bundle.main`) rather than user
library entries.

When the user library is empty, the two bundled demo runs appear. They are not
persisted, not inserted alongside the persisted library, and cannot be
favourited. An empty persisted library keeps its tags and collections.

Stored workout snapshots are current-format only. Loading decodes them without
renormalizing, reanalyzing, or rewriting them, and missing required fields fail
decoding. Normalization still preserves workout identity, metadata, source,
retained route-point IDs, library order, and selection: deliberately rejected
points are removed and segment indexes are compacted when an importer analyzes
a new workout. To use a pre-release library, choose a new, empty library folder
and import the original files there; remove and re-add any watch folder so its
old ledger does not skip files.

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
- Precompute a reduction that depends only on immutable construction inputs
  (for example `FITDefinitionMessage.totalDataSize`) once in `init`.
- Cache `DateFormatter` and `ISO8601DateFormatter` as `static let`, never one
  per parse, cell or render. `DateFormatter` is `Sendable` under Swift 6.3.
  `ISO8601DateFormatter` still needs `nonisolated(unsafe)`.
  `Date.formatted(date:time:)` is slower than a cached formatter and has no
  `.medium` date style, so it is not a drop-in replacement on model paths.
  Measure before replacing a cached formatter, and test the style against a
  reference `DateFormatter` in a non-English locale.

### GeoDistance

Distance from Core Location's `CLLocation.distance(from:)` on the WGS-84
ellipsoid, and coordinate validation and local projection from the engine's
`EngineGeodesy`:

```swift
public enum GeoDistance {
    static func distanceMeters(fromLat: Double, lon: Double, toLat: Double, lon: Double) -> Double
    static func isValidCoordinate(lat: Double, lon: Double) -> Bool
}
```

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
queries come from `WorkoutTimeline`.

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
| **RunPlayCore** | `RouteAlignmentSampleBuilder` compact alignment samples, route-direction detection, `RunPlayRouteAlignmentDtwAdapter` conversion and path validation, alignment blocks and anchors, diagnostics and quality classification, public alignment models |
| **RunPlayStudio** | `ComparisonViewModel` cache, task lifecycle, request-generation stale-result suppression, Compare/Map/Chart UI |

Bounds and boundary semantics:

- at most **2,000 samples per route** (`RouteAlignmentPolicy.maximumSamplesPerRoute`)
  and at most **4,000,000 band cells** (`maximumBandCells`), the latter checked
  as an estimate before allocation and exactly after the packed layout is built;
- **one kernel call per alignment attempt**. Neither the aligner nor the grouping
  matcher calls a kernel per row or cell;
- input spans are borrowed synchronously and the kernel returns an owned path
  only on success;
- cancellation is checked before and after the kernel call and during conversion
  and output translation, not inside the solve;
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
`Annotation` content, and exposes one 2D/3D camera toggle plus native MapKit
zoom controls. The 2D/3D state changes the same map camera:

- one realistic-elevation map style in both modes
- `MapCamera.pitch` of 0° versus a pitched perspective

`RouteMapContent` filters invalid coordinates, computes fitting bounds, and
interpolates selected-distance markers without introducing another renderer.

## Dependencies

### Apple Frameworks Used (macOS targets only)

- **SwiftUI**: App UI and views
- **ImageIO**: Terrarium DEM tile decoding (Core), and PNG summary export (Studio)
- **MapKit**: Core route/map data and snapshots, and one SwiftUI map (Studio) with top-down and pitched presentations
- **AVFoundation**: File-backed H.264 route-replay encoding and validation
- **Swift Charts**: Pace, elevation, heart rate charts
- **UniformTypeIdentifiers**: File import
- **Foundation**: Parsing and models

### Core (RunPlayCore)

- **Foundation**: Models, analysis and persistence
- **Core Location**: Route distances (`GeoDistance`)
- **MapKit**, **AppKit** drawing values, **Core Graphics**, **Core Text**,
  **Core Video**, **AVFoundation**, **ImageIO**, **CryptoKit**: map snapshots,
  PNG and video frame rendering and encoding, DEM tile decoding, content
  hashing. No SwiftUI.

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

- **RunPlayCore** owns archive-independent candidate models, RFC 4180 CSV parsing,
  path validation, sport policy, `WorkoutImportProvenance`, and staged batch
  library APIs. It also owns ZIP access via the exact-pinned ZIPFoundation
  0.9.20 SwiftPM dependency, GZIP envelope decoding, the `WorkoutImportInput`
  data importers, SHA-256 content hashing (CryptoKit), and
  `StravaArchiveService` (actor).
- **RunPlayStudio** owns the file picker, review/progress/report sheet, and
  `WorkoutImportModel` orchestration. Archive parsing never runs on `@MainActor`.
- Persistence uses a private `.staging/<batch-id>/` directory, then a single
  atomic manifest commit. The personal heatmap refreshes once after commit.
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


## Optional watch-folder import

Watch-folder import is **opt-in**: no folder is scanned until the user adds
one in Settings → Watch Folders (or the File → Watch Folders… menu item). It
reuses the existing single-file import pipeline end-to-end and adds no engine
kernel, and nothing in the
`RunPlayStudio → RunPlayCore` dependency direction is
reversed.

- **RunPlayCore** owns the ledger and settle logic, which test with a
  temporary directory:
  * `WatchFolderConfiguration` (a folder's `UUID` identity, display name,
    **opaque** security-scoped bookmark bytes, optional default tag name, and
    paused flag), `WatchFolderState` (per-folder ledger plus the pending-FIT-review
    queue keyed by content hash), `WatchFolderLedgerEntry`,
    `WatchFolderImportRecord`, `WatchFolderPendingReviewEntry`, and the
    `WatchFolderScanPolicy` tunables.
  * `FileWatchFolderStore` persists the folder configuration and state to
    `watch-folders.json` beside the library manifest and athlete profile, with
    atomic writes. A missing or undecodable file loads empty rather than
    throwing or wedging the library. Bookmark bytes are stored but never
    interpreted in Core. The envelope also stores master pause independently
    of each folder's paused flag.
  * `WatchFolderScanner` is the pure, clock-injectable decision layer. It
    lists non-recursive eligible files (skipping hidden files, directories, and
    unsupported extensions). It classifies them against a folder state and a
    caller-supplied content-hash map (candidates / duplicates / pending review /
    unreadable). It tracks the **two-probe size+mtime settle** through
    `SettleTracker` and performs the bounded content read + SHA-256 hash via
    `ContentDigesting`. `isDirectoryListable(_:)` distinguishes "watched folder
    is gone right now" from "watched folder is empty", which zero files alone
    cannot tell apart. It re-throws the product resource-limit error for an
    oversized file, so the failure is definitive rather than retried. That
    error names the limit actually enforced rather than a second copy of the
    product number.
- **RunPlayCore** also owns the macOS-only filesystem access:
  * `SecurityScopedBookmarkStore` creates and **stale-tolerantly** resolves
    security-scoped bookmarks and hands back a `ScopedAccess` handle that holds
    the folder's security scope for the whole watch lifetime (released on
    deinit). These APIs are functional no-ops in the current unsigned build but
    become load-bearing unchanged when App Sandbox entitlements land. Enabling
    the sandbox is a deliberate follow-up, not part of this feature.
  * `DirectoryWatching` / `DispatchSourceDirectoryWatcher` deliver coalesced
    directory `.write` events as an **advisory early wake**. The coordinator's
    periodic poll stays authoritative, so missed events only add poll latency
    and never lose a file.
- **RunPlayStudio** owns orchestration and every user-facing surface:
  * `WatchFolderCoordinator` (`@MainActor`, `ObservableObject`) is the state
    machine. It resolves bookmarks, holds scoped access, registers watchers,
    runs the authoritative poll plus early-wake scans, drives settle, computes
    content hashes off the main actor in a detached task, applies dedupe,
    records outcomes, and persists state. Scan/settle tracker state is passed
    across the detached-task boundary explicitly so it survives between passes.
    It publishes `recentImports`, `folders`, `isPaused`,
    `pendingReviewBanner`, and `unavailableFolderIDs`.
  * **Unavailability is a first-class state, never silence.** An ejected volume
    or deleted folder is reported once per available ⇄ unavailable edge (never
    per poll) as a readable failure row. The Settings pane marks the folder
    **Unavailable**. Watching resumes automatically when the directory
    returns. The poll loop retries folders that never activated, so a volume
    mounted after launch recovers without a restart. A paused folder is never
    reported unavailable, because pausing stops access on purpose.
  * **Pending-review state is durable and never stranded.** The queued FIT file
    persists per folder, so its banner is restored on relaunch. Resolving or
    removing one folder's review re-surfaces another folder's queued review
    instead of dropping it. Entries whose file vanished are pruned rather than
    surfaced, so the banner always offers a review that can actually be opened.
  * **Recovery is folder state, not a file result.** A folder becoming
    available again clears its badge but adds no Recent Imports row, because a
    row there would falsely imply a workout was imported.
  * `WorkoutImportModel.performWatchFolderImport` bridges into the existing pipeline. It
    re-stamps training load, adds the workout through the store, refreshes the
    library, applies the per-folder default tag through the existing tag APIs,
    and returns a structured outcome with display detail. It deliberately never
    sets `operationState`, `errorMessage`, or `showingError`, so a background
    import cannot raise a modal alert over whatever the user is doing. The
    three parse-level failure messages live in one shared helper
    (`WorkoutImportModel.parseLevelImportErrorMessage`) consumed by both entry points, so
    they cannot drift. Only `.unsupportedFormat` and `.fileNotFound` are worded
    per caller, because "the selected file" and "import a file instead" are
    both wrong for a file that arrived by itself.
  * Files already in a folder when it is added are baselined, not imported.
    **Import Existing Files Now** imports them. A file that arrives after the
    folder was added imports in an ordinary pass. One case differs. A folder
    that cannot be listed when it is added has no baseline yet
    (`baselinePending`). Its first successful scan baselines every file
    present then. A file that arrived before that scan is therefore not
    imported by an ordinary pass. **Import Existing Files Now** imports it.
  * A multi-session `.fit` file is **queued** for the existing FIT review sheet
    behind a non-modal banner and is not ledgered until the user resolves it.
    The review resolves it when its import saves a session, or finds every
    selected session already in the library. A cancelled review, a failed
    commit, or an import that saved nothing keeps it queued. Resolution
    matches the queued entry by path as well as by content hash, so a file
    rewritten while queued leaves the queue too, and ledgers the content the
    sheet reviewed. Single-session files take the direct path.
  * Results surface in a toolbar **Recent Imports** popover (per-file
    success/skip/error with reveal-in-Finder) and a Settings pane. There is no
    alert spam and no window blocking.
    The popover keeps the 50 newest rows (`maxRecentRecords`).
  * **Speech is aggregated once per scan pass**, never per file and never per
    idle poll. Because the results are non-modal, a VoiceOver user has no other
    signal that a background import finished. Thus the coordinator emits at most
    a few concise `AccessibilityAnnouncementEvent`s through `AppState`'s
    retained policy. Failure outranks success (an error must never be masked by
    a sibling import). Unavailability is spoken once per transition. A
    queued FIT review is announced once rather than re-announced on every poll
    while it waits.
- **Dedupe identity is content, not filename.** Every processed outcome
  (imported, skipped-duplicate, and failed) is ledgered. Thus a failed file is
  never retried on every scan, and a renamed or copied file with identical bytes
  is recognized as a duplicate. Steady-state duplicates are silent. A skip row
  appears only when the same content shows up under a new filename.
- **A file too large to read has no hash, so it cannot be ledgered.** It is
  instead suppressed by an in-memory size/mtime/path fingerprint, which is
  sufficient. The purpose is to stop re-reading >100 MB from disk on every poll
  and to stop repeating the row, not to survive relaunch.

## DEM elevation correction

DEM correction samples terrain heights from a folder of Terrarium PNG tiles the
user downloaded (see [dem-tiles.md](dem-tiles.md)). It adds two engine calls
and no network access. Nothing in the dependency direction is reversed.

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
  The DEM elevation adapter (`RunPlayDemElevationAdapter.swift`) converts
  coordinates once, calls the planner,
  hands the planned keys to a `DEMTileSource` (a Core closure between the two
  engine calls; the engine never calls back), packs the heights into one
  array, and calls the sampler. `DEMElevationCorrector` applies precedence per point
  (barometric recorded altitude kept, DEM replacing any other recorded altitude
  and filling missing points, recorded altitude where no tile covers), writes
  `RoutePoint.demAltitudeMeters`, and reanalyzes elevation through
  `WorkoutAnalyzer.reanalyzeAfterElevationChange` (route quality is not rerun;
  training load is kept). It stores `DEMElevationCorrection`. The elevation
  profile adapter reads a point's DEM elevation in place of its recorded altitude and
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
  `DEMTileFolderAccess` scans a chosen folder, bookmarks it with the watch
  folders' stale-tolerant `SecurityScopedBookmarkStore`, and reopens it. The
  Strava archive importer takes the same import correction.
- **RunPlayStudio** owns the Settings → Elevation pane, the import hooks and
  their coverage reporting, the Workout menu's Correct Elevation and Use
  Recorded Elevation, the elevation chart's break and dashed fallback at a
  source switch, and `applyElevationChanges`, which refreshes every view that
  shows elevation once per change. The analysis-context, route-map, and Trends
  caches key on elevation too, because a correction changes heights without
  changing any point identifier.
