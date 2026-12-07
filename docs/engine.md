# Engine

`RunPlayEngine` is the pure Swift computational engine. This document is the
inventory of its kernels, the contract every kernel boundary follows, how each
kernel is verified, and what each benchmark and profile runner measures. It is
a durable reference. Executable truth is the engine source, the tests, and
`scripts/validate-swift-engine-boundaries.py`; if this document disagrees with
them, they win. The [engine policy](#engine-policy) below is the one statement
of the rules that `RunPlayEngine` and its Core adapters follow; the
[architecture](architecture.md#module-structure) places the engine in the
module graph.

The engine replaced the C++23 target `RunPlayEngineCpp`. The package now has no
C or C++ target and enables no C++ interoperability. Each kernel is a literal
translation of the C++ kernel it replaced: the constants, the operation order,
and the limitations are the same.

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

`RunPlayEngine` is the pure Swift computational engine. It uses only the
Swift standard library and the platform C math module (no Foundation, I/O,
Apple frameworks, third-party dependencies, retained closures, or
callbacks), builds with strict memory safety, and is a non-product target
that only `RunPlayCore` imports, with `internal import`, through the
adapters in `RunPlayCore/Sources/Engine`. The package contains no C or C++
target and enables no C++ interoperability. The engine provides the route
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
  aggregation, the minimum-workout-count filter, and snapshot finalization;
  it increments the cross-workout dictionary directly from the returned
  cells. The dictionary uses bounded reservation hints, not a product
  limit, and `PersonalHeatmapCellID` equality and `Codable` identity remain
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
  call): a production A/B showed an engine regression above the hard
  gate; that is mode-owned ownership, not an error-driven fallback. Core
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
  `DemElevationSampling`): the planner lists the exact set of XYZ Web
  Mercator tiles that bilinear samples of a route read — neighbours within
  half a pixel of a tile edge and across the antimeridian included,
  coordinates beyond the projection limit needing none — and the sampler
  bilinearly samples Core-decoded tile heights at every coordinate,
  returning a per-point status (sampled, invalid coordinate, outside
  projection, missing tile, implausible height), in one engine call each
  per correction pass. Both calls share one footprint rule, so sampling
  never reads a tile planning did not list. Core and Platform own tile
  discovery, file reading and image decoding, the tile budget, elevation
  precedence, public models, cancellation, and persistence; no engine
  source performs file I/O.

No scalar per-point engine calls are allowed in production: every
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
- Allocation failure is not recoverable in Swift. The C++ kernels reported it
  as a status; the engine has no such case. Core bounds every input before the
  call (`WorkoutImportResourceLimits`, the alignment sample and band-cell
  limits, the DEM tile budget).
- Engine types have `package` access and Core imports the engine with
  `internal import`, so no engine type can appear in a public `RunPlayCore`
  signature. `RunPlayPlatform`, `RunPlayStudio` and external package consumers
  cannot import the engine.

## Engine policy

These defaults apply to `RunPlayEngine`. Every kernel boundary also follows the
[boundary contract](#boundary-contract) above.

Allowed and encouraged in `RunPlayEngine`: value semantics, `package` access,
borrowed `Span` inputs, `[T]` outputs built with
`Array(unsafeUninitializedCapacity:)` or `InlineArray`, `MutableSpan` over a
caller-visible output as the working buffer, typed `throws` with one error
enum per kernel, `@inline(__always)` on measured hot helpers, and standard
library algorithms.

Requires explicit justification: an `unsafe` expression (strict memory safety
makes each one visible; keep it to buffer initialization and measured
unchecked span access, each with a `SAFETY:` comment that says why it is
sound), classes or reference semantics, `@unchecked Sendable`, mutable global
state, generics on a hot path, a `fatalError`/`precondition` that input data
can reach.

Forbidden: imports other than the Swift standard library and the platform C
math module, Foundation, I/O, retained closures, callbacks into Core,
per-element engine calls from Core, engine types in a public `RunPlayCore`
signature, engine imports outside `RunPlayCore`, and test-only code in
`RunPlayCore/Sources`.

### Kernel-specific bounds

- Constrained DTW: alignment sample count is bounded in Core
  (`RouteAlignmentPolicy.maximumSamplesPerRoute`, 2,000 per route) and the
  solve is bounded by `maximumBandCells` (4,000,000), checked both as an
  estimate before allocation and exactly after the packed row layout is
  built. A valid path never exceeds
  `primary_sample_count + comparison_sample_count + 1` cells.
- Segment detection returns at most ten candidates: the five
  segment-highlight kinds plus one candidate per personal-record window that
  the route actually covers. The eight internal searches (fastest 400m,
  combined one-kilometre pace, five personal-record windows, and combined
  elevation) each keep their per-search evaluation bound.
- Elevation profile: the output array is the route-sized workspace; the build
  makes no other route-sized allocation.
- Training load is summary-only: every product of the pass (Banister TRIMP,
  five-zone seconds, valid and covered time, interval counts) returns in one
  summary value.
- DEM tile planning returns the tiles strictly ascending by (y, x). It is
  bounded by the tile budget Core passes: a route needing more tiles throws
  the budget error, which Core treats as "keep recorded elevation for this
  workout", not as a retry signal.
- DEM sampling takes the tiles present as a directory, strictly ascending by
  (y, x) and within the tile budget, with exactly `tile_count * tile_size^2`
  single-precision heights in directory order; the engine validates that
  whole contract before it produces any output. A tile absent from the
  directory is not an error: each affected coordinate reports the
  missing-tile status and falls back on its own. The engine never reads a
  file, decodes an image, or calls back for a tile.

### Workout size limits

Supported workout size is bounded in Core, never at the engine boundary.
`WorkoutImportResourceLimits` defines the product limits once — 1,000,000 route
points per resulting workout and a 100 MB source payload — and every importer
plus the `RouteQualityProcessor` preflight reads them from there. The engine's
`EngineRouteLimits.maxRouteInputSamples` is an internal safety ceiling 25%
above the product limit, so a route the app accepts can never be rejected by
the engine. Raising the product limit requires raising that ceiling to
preserve the margin; a parity test enforces the relationship. Do not add a
second copy of either number to an importer.

### Literal translation

Engine numerical code is a literal translation of the C++23 kernels it
replaced, and stays one until a change of behaviour is explicitly decided.
Preserve constants, operation order, and existing limitations, and keep each
multiply and add in its own statement where the original did, so every
intermediate is rounded exactly as before. The one decided difference is the
`+0`/`-0` scale-bucket tie above. Each kernel's golden digest test
(`*GoldenTests.swift`, one FNV-1a-64 digest per CI platform, derived from the
C++ kernel before its removal) pins the outputs bit for bit: a change that
moves a digest is a behaviour change and needs that decision.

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
counts. Both use `EngineCallObserver.observing`, which binds a tally to a
task-local for the duration of the measured closure, so each assertion sees
only the calls its own operation made. The observer is `#if DEBUG` only:
release builds contain no counter, no lock, and no mutable diagnostic state.

## Verification

| Kernel | Engine tests (`RunPlayEngine/Tests`) | Golden digest (`RunPlayCoreTests`) | Adapter tests (`RunPlayCoreTests`) | Runner |
|---|---|---|---|---|
| Route quality | `RouteQualityTests` | `RouteQualityGoldenTests` | `RunPlayRouteQualityBridgeTests` | `run-route-quality-benchmark.sh` |
| Personal heatmap coverage | `PersonalHeatmapCoverageTests` | `PersonalHeatmapCoverageGoldenTests` | `RunPlayPersonalHeatmapCoverageBridgeTests` | `run-personal-heatmap-benchmark.sh`, `run-personal-heatmap-profile.sh` |
| Constrained DTW | `RouteAlignmentDtwTests` | `RouteAlignmentDtwGoldenTests` | `RunPlayRouteAlignmentDtwBridgeTests` | `run-route-alignment-dtw-benchmark.sh` |
| Segment detection | `SegmentDetectionTests` | `SegmentDetectionGoldenTests` | `RunPlaySegmentDetectorBridgeTests` | `run-segment-detector-benchmark.sh` |
| Elevation profile | `ElevationProfileTests` | `ElevationProfileGoldenTests` | `RunPlayElevationProfileBridgeTests` | `run-elevation-profile-benchmark.sh` |
| Scale buckets | `RouteMetricScaleBucketTests` | `RouteMetricScaleBucketGoldenTests` | `RunPlayRouteMetricScaleBucketBridgeTests` | `run-route-metric-scale-bucket-benchmark.sh` |
| Training load | `TrainingLoadTests` | `TrainingLoadGoldenTests` | `RunPlayTrainingLoadBridgeTests` | none |
| DEM planning and sampling | `DemElevationSamplingTests` | `DemElevationGoldenTests` | `RunPlayDemElevationBridgeTests` | `run-route-quality-benchmark.sh` (DEM section) |
| Geodesy and route input | `GeodesyTests`, `RouteInputSampleTests` | `GeodesyGoldenTests` (also pins the engine against `GeoDistance`) | none | `run-geodesy-benchmark.sh` |

- **Engine tests** are the C++ kernel tests, ported with the same case names.
  Cases that only a pointer boundary could express (a null buffer with a
  nonzero count, an output capacity below the result size) have no Swift form
  and were removed with the C++ engine.
- **Golden digests.** Each golden test runs a deterministic corpus through the
  engine, folds every output field into one FNV-1a-64 digest, and compares it
  with a constant pinned per CI platform (macOS arm64, Linux x86_64). The
  constants were captured while the C++ kernels still existed and a
  differential test proved the Swift and C++ outputs equal bit for bit, so the
  digests carry that proof forward. The scale-bucket constant is the one
  exception: it comes from the Swift kernel, because an equal-weight `+0`/`-0`
  tie is a decided difference (Swift's stable order gives one result on every
  platform; the C++ result depended on its standard library). A golden test is
  disabled on a platform with no pinned constant. Kernels that call the
  platform C math library (geodesy, DTW, DEM) have a different digest per
  platform.
- A change that moves a digest is a behaviour change and needs an explicit
  decision. Do not re-pin a digest to make a test pass.
- **No Swift oracles.** During the migration the test target kept the
  pre-migration Swift implementations as parity oracles. They were retired
  once the golden digests pinned every kernel: the digests are now the only
  output reference. The adapter tests assert behaviour directly (empty and
  degenerate input, contract errors, cancellation, determinism, fixed expected
  values).
- **The boundary validator** (`python3 scripts/validate-swift-engine-boundaries.py`)
  scans every Swift source and reads the SwiftPM target graph. It fails when
  the engine imports anything other than the Swift standard library and the
  platform C module; when a file other than Core sources (with
  `internal import`), the engine's tests, or a `*GoldenTests.swift` file in
  `RunPlayCoreTests` imports the engine; when a target other than Core and the
  engine tests depends on it; when a product exposes it; or when any target
  enables C++ interoperability. CI runs it on Linux, and its target-graph check
  (`--graph-only`) on every macOS run, because only macOS declares the
  Platform and Studio targets.
- **AddressSanitizer.** The Linux CI sanitizers leg runs
  `swift test --sanitize=address --filter RunPlayEngineTests` with
  LeakSanitizer on. `scripts/lsan-xctest-discovery.supp` suppresses only the
  structures that corelibs XCTest keeps until exit (its test-discovery tables
  and suite setup); a leak from code under test still fails the run. The
  engine holds every `unsafe` expression in the package (buffer
  initialization, and the unchecked span access in the elevation-profile
  stages), and strict memory safety makes each one visible in source.

## Benchmark and profile runners

Every runner is opt-in and local: CI never sets its environment variable, so
the underlying tests skip. Each runner uses a release build and reports medians
on deterministic synthetic fixtures. The benchmarks are absolute Swift
baselines: they time only the production Swift path, print no ratio, and have
no ratio gate. Machine-specific results belong in the PR that ran them, not
here.

The 1.10 times gate (complete Swift path at most 1.10 times the complete C++
path) was the migration gate. It is historical: the C++ kernels it compared
against no longer exist, and neither do the Swift oracles that the earlier
benchmarks also timed.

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
| `scripts/run-geodesy-benchmark.sh` | `RUNPLAY_BENCHMARK=1` | the scalar engine geodesy primitives on 100,000 and 1,000,000 pairs |
| `scripts/run-personal-heatmap-benchmark.sh` | `RUNPLAY_BENCHMARK=1`, `RUNPLAY_HEATMAP_AGGREGATION_BENCHMARK=1` | the complete heatmap builder (with two independent, non-additive diagnostics), the cross-workout aggregation microbenchmark, and the complete engine path per fixture; `RUNPLAY_BENCHMARK_PRODUCT_LIMIT=1` adds the 1,000,000-point probes |
| `scripts/run-personal-heatmap-profile.sh` | `RUNPLAY_HEATMAP_PROFILE=1` | additive phase profile of one production-equivalent heatmap build across every adaptive pass |
| `scripts/run-remaining-core-hotspot-profile.sh` | `RUNPLAY_CORE_HOTSPOT_PROFILE=1` | phase profile of the Core work around the kernels; `RUNPLAY_PROFILE_FAMILY` selects the family and `RUNPLAY_PROFILE_PRODUCT_LIMIT=1` enables the 1,000,000-point probes |
| `scripts/run-route-alignment-dtw-benchmark.sh` | `RUNPLAY_BENCHMARK=1` | the complete adapter per fixture and in total over six fixtures, and the complete aligner; `RUNPLAY_BENCHMARK_MAX_BAND=1` adds the maximum-band probe and `RUNPLAY_BENCHMARK_PRODUCT_LIMIT=1` the 1,000,000-point probe |
| `scripts/run-route-metric-scale-bucket-benchmark.sh` | `RUNPLAY_BENCHMARK=1` | the scale-bucket finalizer across seven input shapes, plus the Platform map-line section on macOS; `RUNPLAY_BENCHMARK_PRODUCT_LIMIT=1` adds the 1,000,000-point cases |
| `scripts/run-route-quality-benchmark.sh` | `RUNPLAY_BENCHMARK=1` | route quality on a 100,000-point mixed fixture (complete adapter, complete `RouteQualityProcessor.process`), then DEM planning and sampling on a 100,000-point route over synthetic zoom-12 tiles; `RUNPLAY_BENCHMARK_PRODUCT_LIMIT=1` adds a 1,000,000-point probe for each |
| `scripts/run-segment-detector-benchmark.sh` | `RUNPLAY_BENCHMARK=1` | the complete `SegmentDetector` path and the complete adapter on a 100,000-point fixture, asserting only that repeated runs give identical results; `RUNPLAY_BENCHMARK_PRODUCT_LIMIT=1` adds the 1,000,000-point probe |

The product-limit probe is not gated uniformly: the elevation runner's
1,000,000-point case has no environment gate, and the other runners gate
theirs behind `RUNPLAY_BENCHMARK_PRODUCT_LIMIT=1`. Default-mode runtimes are
therefore not comparable across runners.
