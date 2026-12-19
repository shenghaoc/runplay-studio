# Engine

`RunPlayEngine` is the pure Swift computational engine. This document lists
its kernels and the contract that every kernel boundary follows. It also
describes how each kernel is verified and what each benchmark and profile
runner measures. It is a durable reference. Executable truth is the engine
source, the tests, and `scripts/validate-swift-engine-boundaries.py`. If this
document disagrees with them, they win. The [engine policy](#engine-policy)
below is the one statement of the rules that `RunPlayEngine` and its Core
adapters follow. The [architecture](architecture.md#module-structure) places
the engine in the module graph.

The package has no C or C++ target and enables no C++ interoperability
([ruling](rulings.md#pure-swift-engine)). Each
kernel is a [literal translation](#literal-translation) of a C++23 kernel.

## Kernels

Every kernel is an `enum` namespace in `RunPlayEngine/Sources` with `package`
access. Core calls each one from exactly one adapter in
`RunPlayCore/Sources/Engine`.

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
| `EngineGeodesy` (coordinate validation, Haversine distance, local-metre projection) | none | none: production Core geodesy uses `GeoDistance`; the engine primitives serve the kernels and are pinned against `GeoDistance` by tests |

`RunPlayEngineLimits` projects the engine constants that Core reads: the route
input ceiling (`EngineRouteLimits.maxRouteInputSamples`) and the DEM grid
limits. `EngineCallObserver` counts engine calls for the cardinality tests.

### Kernel ownership

The engine uses only the Swift standard library and the platform C math
module (no Foundation, I/O, Apple frameworks, third-party dependencies,
retained closures, or callbacks). It builds with strict memory safety. It is a
non-product target that only `RunPlayCore` imports, with `internal import`,
through the adapters in `RunPlayCore/Sources/Engine`
([ruling](rulings.md#engine-import-boundary)). The engine provides the route
input value and its sample ceiling, scalar geodesy primitives (coordinate
validation, Haversine distance, local-metre projection), and one kernel per
production operation:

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
  route-metric models, availability and caching, Platform line coalescing,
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
  never reads a tile that planning did not list. Core and Platform own tile
  discovery, file reading and image decoding, the tile budget, elevation
  precedence, public models, cancellation, and persistence. No engine
  source performs file I/O.

No scalar per-point engine calls are allowed in production. Every
production operation above is one engine call, and
`EngineCallCardinalityTests` enforces it.

## Boundary contract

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
- Engine types have `package` access and Core imports the engine with
  `internal import`, so no engine type can appear in a public `RunPlayCore`
  signature. `RunPlayPlatform` and `RunPlayStudio` cannot import the engine.

## Engine policy

These defaults apply to `RunPlayEngine`. Every kernel boundary also follows the
[boundary contract](#boundary-contract) above.

Allowed and encouraged in `RunPlayEngine`: value semantics, `package` access,
borrowed `Span` inputs, `[T]` outputs built with
`Array(unsafeUninitializedCapacity:)` or `InlineArray`, `MutableSpan` over a
caller-visible output as the working buffer, typed `throws` with one error
enum per kernel, `@inline(__always)` on measured hot helpers, and standard
library algorithms.

Requires explicit justification: an `unsafe` expression, classes or reference
semantics, `@unchecked Sendable`, mutable global state, generics on a hot path,
a `fatalError`/`precondition` that input data can reach. Strict memory safety
makes each unsafe expression visible. Keep these expressions to buffer
initialization and measured unchecked span access, each with a `SAFETY:`
comment that says why it is sound.

Forbidden: imports other than the Swift standard library and the platform C
math module, Foundation, I/O, retained closures, callbacks into Core,
per-element engine calls from Core, engine types in a public `RunPlayCore`
signature, engine imports outside `RunPlayCore`, and test-only code in
`RunPlayCore/Sources`.

### Kernel-specific bounds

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

### Workout size limits

Supported workout size is bounded in Core, never at the engine boundary.
`WorkoutImportResourceLimits` defines the product limits once: 1,000,000 route
points per resulting workout and a 100 MB source payload. Every importer and
the `RouteQualityProcessor` preflight read them from there. The engine's
`EngineRouteLimits.maxRouteInputSamples` is an internal safety ceiling 25%
above the product limit. The engine therefore can never reject a route that
the app accepts. Raising the product limit requires raising that ceiling to
preserve the margin. A parity test enforces the relationship. Do not add a
second copy of either number to an importer.

### Literal translation

Engine numerical code is a literal translation of the C++23 kernels it
replaced, and stays one until a change of behaviour is explicitly decided.
Preserve constants, operation order, and existing limitations. Keep each
multiply and add in its own statement where the original did. The one decided
difference is the `+0`/`-0` scale-bucket tie above. Each kernel's golden digest
test (`*GoldenTests.swift`, one FNV-1a-64 digest per CI platform) pins the
outputs bit for bit. A change that moves a digest is a behaviour change and
needs an explicit decision. Do not re-pin a digest to make a test pass. The
reasons are in the
[rulings register](rulings.md#literal-translation-and-golden-digests).

## Call cardinality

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
  calls is Core and Platform work.

`EngineCallCardinalityTests` and
`RouteMetricScaleBucketParityTests.testNativeCallCountsByMode` assert these
counts. Both use `EngineCallObserver.observing`. It binds a tally to a
task-local for the duration of the measured closure, so each assertion sees
only the calls its own operation made. The observer is `#if DEBUG` only.
Release builds contain no counter, no lock, and no mutable diagnostic state.

## Verification

| Kernel | Engine tests (`RunPlayEngine/Tests`) | Golden digest (`RunPlayCoreTests`) | Adapter tests (`RunPlayCoreTests`) | Benchmark (`RunPlayCoreTests`) |
|---|---|---|---|---|
| Route quality | `RouteQualityTests` | `RouteQualityGoldenTests` | `RunPlayRouteQualityBridgeTests` | `RouteQualityPipelineBenchmark` |
| Personal heatmap coverage | `PersonalHeatmapCoverageTests` | `PersonalHeatmapCoverageGoldenTests` | `RunPlayPersonalHeatmapCoverageBridgeTests` | `PersonalHeatmapCoverageBenchmark`, `PersonalHeatmapAggregationBenchmark`, `PersonalHeatmapEngineBenchmark`, `PersonalHeatmapPipelineProfile` |
| Constrained DTW | `RouteAlignmentDtwTests` | `RouteAlignmentDtwGoldenTests` | `RunPlayRouteAlignmentDtwBridgeTests` | `RouteAlignmentDtwBenchmark` |
| Segment detection | `SegmentDetectionTests` | `SegmentDetectionGoldenTests` | `RunPlaySegmentDetectorBridgeTests` | `SegmentDetectorBenchmark` |
| Elevation profile | `ElevationProfileTests` | `ElevationProfileGoldenTests` | `RunPlayElevationProfileBridgeTests` | `ElevationProfileBenchmark` |
| Scale buckets | `RouteMetricScaleBucketTests` | `RouteMetricScaleBucketGoldenTests` | `RunPlayRouteMetricScaleBucketBridgeTests` | `RouteMetricScaleBucketBenchmark` |
| Training load | `TrainingLoadTests` | `TrainingLoadGoldenTests` | `RunPlayTrainingLoadBridgeTests` | none |
| DEM planning and sampling | `DemElevationSamplingTests` | `DemElevationGoldenTests` | `RunPlayDemElevationBridgeTests` | `DemElevationSamplingBenchmark` |
| Geodesy and route input | `GeodesyTests`, `RouteInputSampleTests` | `GeodesyGoldenTests` (also pins the engine against `GeoDistance`) | none | `RunPlayGeodesyBridgeTests.testSwiftEngineGeodesyKernelBenchmark` |

- **Engine tests** exercise each kernel directly, in the `RunPlayEngine` test
  target.
- **Golden digests.** Each golden test runs a deterministic corpus through the
  engine, folds every output field into one FNV-1a-64 digest, and compares it
  with a constant pinned per CI platform (macOS arm64, Linux x86_64). The
  scale-bucket constant comes from the Swift kernel, because an equal-weight
  `+0`/`-0` tie is a decided difference. The other constants carry forward the
  bit-for-bit C++ parity proof
  ([ruling](rulings.md#literal-translation-and-golden-digests)). A golden test is
  disabled on a platform with no pinned constant. Kernels that call the
  platform C math library (geodesy, DTW, DEM) have a different digest per
  platform.
- **No Swift oracles.** The golden digests are the only output reference. The
  adapter tests assert behaviour directly (empty and degenerate input,
  contract errors, cancellation, determinism, fixed expected values).
- **The boundary validator** (`python3 scripts/validate-swift-engine-boundaries.py`)
  scans every Swift source and reads the SwiftPM target graph. It fails in
  these cases:
  - The engine imports anything other than the Swift standard library and the
    platform C module.
  - A file other than Core sources (with `internal import`), the engine's
    tests, or a `*GoldenTests.swift` file in `RunPlayCoreTests` imports the
    engine.
  - A target other than Core and the engine tests depends on the engine.
  - A product exposes the engine.
  - Any target enables C++ interoperability.

  CI runs the validator on Linux. CI also runs its target-graph check
  (`--graph-only`) on every macOS run, because only macOS declares the
  Platform and Studio targets.
- **AddressSanitizer.** The Linux CI sanitizers leg runs
  `swift test --sanitize=address --filter RunPlayEngineTests` with
  LeakSanitizer on. `scripts/lsan-xctest-discovery.supp` suppresses only the
  structures that corelibs XCTest keeps until exit (its test-discovery tables
  and suite setup). A leak from code under test still fails the run. The
  engine holds every `unsafe` expression in the package (buffer
  initialization, and the unchecked span access in the elevation-profile
  stages). Strict memory safety makes each one visible in source.

## Benchmark and profile runners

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

Each benchmark is an environment-gated test: without its gate variable it
skips. Run one in release mode with `swift test`, and keep the report lines
(`<Class> ...` baseline lines, or the block between its `BEGIN RUNPLAY ...` and
`END RUNPLAY ...` markers):

```bash
RUNPLAY_BENCHMARK=1 swift test -c release --filter RouteQualityPipelineBenchmark \
  | grep -E '^RouteQualityPipelineBenchmark '
```

None of them runs in CI. The nightly compiles them in release only. Use the
filter and variables of the row:

| Filter (`swift test -c release --filter`) | Gate variable | What it measures |
|---|---|---|
| `ElevationProfileBenchmark` | `RUNPLAY_BENCHMARK=1` | the complete adapter on 1,000, 100,000 and 1,000,000 points. The 1,000,000-point case runs on every invocation |
| `RunPlayGeodesyBridgeTests.testSwiftEngineGeodesyKernelBenchmark` | `RUNPLAY_BENCHMARK=1` | the scalar engine geodesy primitives on 100,000 and 1,000,000 pairs |
| `PersonalHeatmapCoverageBenchmark\|PersonalHeatmapAggregationBenchmark\|PersonalHeatmapEngineBenchmark` | `RUNPLAY_BENCHMARK=1`, `RUNPLAY_HEATMAP_AGGREGATION_BENCHMARK=1` | the complete heatmap builder (with two independent, non-additive diagnostics), the cross-workout aggregation microbenchmark, and the complete engine path per fixture; `RUNPLAY_BENCHMARK_PRODUCT_LIMIT=1` adds the 1,000,000-point probes |
| `PersonalHeatmapPipelineProfile` | `RUNPLAY_HEATMAP_PROFILE=1` | additive phase profile of one production-equivalent heatmap build across every adaptive pass |
| `RemainingCoreHotspotProfile` (Core), `RemainingPlatformHotspotProfile` (Platform, macOS) | `RUNPLAY_CORE_HOTSPOT_PROFILE=1` | phase profile of the Core work around the kernels; `RUNPLAY_PROFILE_FAMILY` (`all`, `analysis`, `alignment`, `metrics`, `import`, `comparison`) selects the family and `RUNPLAY_PROFILE_PRODUCT_LIMIT=1` enables the 1,000,000-point probes |
| `RouteAlignmentDtwBenchmark` | `RUNPLAY_BENCHMARK=1` | the complete adapter per fixture and in total over six fixtures, and the complete aligner; `RUNPLAY_BENCHMARK_MAX_BAND=1` adds the maximum-band probe and `RUNPLAY_BENCHMARK_PRODUCT_LIMIT=1` the 1,000,000-point probe |
| `RouteMetricScaleBucketBenchmark` | `RUNPLAY_BENCHMARK=1` | the scale-bucket finalizer across seven input shapes; `RUNPLAY_BENCHMARK_PRODUCT_LIMIT=1` adds the 1,000,000-point cases. The Platform map-line section (macOS) is `RemainingPlatformHotspotProfile` with `RUNPLAY_CORE_HOTSPOT_PROFILE=1` and `RUNPLAY_PROFILE_FAMILY=metrics` |
| `RouteQualityPipelineBenchmark\|DemElevationSamplingBenchmark` | `RUNPLAY_BENCHMARK=1` | route quality on a 100,000-point mixed fixture (complete adapter, complete `RouteQualityProcessor.process`), then DEM planning and sampling on a 100,000-point route over synthetic zoom-12 tiles; `RUNPLAY_BENCHMARK_PRODUCT_LIMIT=1` adds a 1,000,000-point probe for each |
| `SegmentDetectorBenchmark` | `RUNPLAY_BENCHMARK=1` | the complete `SegmentDetector` path and the complete adapter on a 100,000-point fixture, asserting only that repeated runs give identical results; `RUNPLAY_BENCHMARK_PRODUCT_LIMIT=1` adds the 1,000,000-point probe |
| `RouteGroupingBenchmark` | `RUNPLAY_ROUTE_GROUPING_BENCHMARK=1` | stage-1 candidate filtering against brute-force all-pairs matching on a 2,000-workout synthetic library, asserting that both give identical groups |

The product-limit probe is not gated uniformly. The elevation benchmark's
1,000,000-point case has no environment gate. The other benchmarks gate
theirs behind `RUNPLAY_BENCHMARK_PRODUCT_LIMIT=1`. Default-mode runtimes are
therefore not comparable across benchmarks.
