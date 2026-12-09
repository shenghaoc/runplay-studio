# RunPlay Studio — Phase Plan

This page lists the open work. Git history and the
[release notes](release-notes/) record the completed work.

## Open work

- [ ] GitHub Release publication of v0.1.0 ([releasing](releasing.md))
- [ ] Annotated `v0.1.0` tag
- [ ] Deferred: GeoTIFF tiles ([DEM tiles](dem-tiles.md))

## Engine decisions

**Rejected for engine migration at the time (remain in Swift Core)** — see also `docs/architecture.md`:

- `MetricSmoother` alone: sub-ms / small absolute cost.
- Import parsers (JSON/GPX/TCX/FIT) as C++ kernels: XML/binary decode is Foundation-bound; end-to-end import is not dominated by a portable numeric core once normalization/analysis is separated. TCX XML parse+build is expensive in absolute terms but is not a good C++23 engine candidate.
- `RouteAlignmentSampleBuilder`: remaining alignment cost outside native DTW is small on ordinary pairs; DTW path is already native.
- `MovementProfile`: the refreshed one-million-point analysis profile measured about 17 ms (8.5% of `analyze`); ordinary routes remain sub-millisecond end to end, so a native migration is not justified ahead of route metrics or cleanup.
- `SplitCalculator`: modest absolute cost; benefits if timeline/movement stay shared in Swift.
- Combined full-analysis kernel as the *first* cutover: SegmentDetector alone already holds most of the analysis wall and is more reviewable as one phase.

### Why geometry stages migrated as one phase

Each crossing of the engine boundary pays a fixed conversion tax — building the
`RouteInputSample` batch and converting the result back — that does not scale
with how much work happens after conversion. On a 100,000-point fixture that
tax was roughly 0.9 ms of a bridge call (measured against the C++ kernel at
the time). Migrating each geometric
stage separately would pay it repeatedly; migrating them together pays it once.

The combined kernel reuses internal pairwise step logic directly. Product limit
(1,000,000 points) and engine ceiling (1,250,000 samples) are unchanged.

`scripts/run-route-quality-benchmark.sh` compares complete Swift stages 2–4
against the complete combined bridge (including conversion).

### Why cross-workout heatmap aggregation stays in Swift

> **Note (2026-11-25):** this section records the decision as made against the
> C++ coverage kernel. The Swift engine returns the cell array by value, so the
> caller-owned output buffer, capacity retries, and nonescaping Interop closure
> described below no longer exist. The decision and its contract reasons still
> hold: Core increments the counts dictionary directly from the returned cells.

`scripts/run-personal-heatmap-profile.sh` decomposes one production-equivalent
Personal Heatmap build into additive phases, retaining every adaptive pass and
splitting the coverage boundary into native execution, caller-owned output
allocation with capacity retries, and direct native-buffer cell
consumption/counting. Run it for current numbers; they are machine-specific and
are not recorded here.

The profile's durable conclusions are:

- The already-native per-workout coverage kernel dominates every
  production-reachable configuration.
- Cross-workout counting is the largest remaining Swift cost, and that cost is
  Swift `Hasher` work plus dictionary growth rather than algorithmic work.
- Output allocation, including every capacity retry, is too small to justify a
  new boundary.
- Sorting and cell materialization are bounded by the rendered-cell budget. The
  shipping UI always requests
  `PersonalHeatmapConfiguration.defaultMaximumRenderedCellCount`, so the
  adaptive loop caps both phases; fixtures that lift that budget measure a
  regime the app cannot reach.

Migrating aggregation was rejected on feasibility. There is no library-wide
route-point limit — `WorkoutImportResourceLimits` bounds a single workout — so a
whole-pass native aggregation call would require a new arbitrary whole-library
limit and would run uninterruptibly across the entire library, losing
per-workout cancellation. Keeping the call per-workout would require either a
retained native accumulator, which contradicts the engine contract that C++
retains nothing between calls, or a Swift-owned open-addressed table plus a
rehash boundary — materially more complex than the Swift changes that address
the same measured cost.

The bounded Swift optimization is complete: it mixes both coordinates into one
`Hasher` input, reserves each pass with capped adaptive advice, and updates the
global dictionary from the caller-owned native output through a private
nonescaping Interop closure. Production creates no per-workout cell array;
pointer lifetime, public models, equality, persistence, cancellation, and
native-call count are unchanged.

`scripts/run-personal-heatmap-benchmark.sh` was the merge gate for this
phase: complete production builder against complete Swift builder oracle. The
oracle has since been retired, and the runner now reports an absolute Swift
baseline. The extra subtimings it prints are independent diagnostics and are
not additive components of that total. It also runs the opt-in same-binary aggregation comparison. Profile the
remaining active production hotspots before selecting another C++ migration.
