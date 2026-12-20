# Rulings

This page is the one register of the project rulings in force. Each entry
states the rule, what it governs, and the reason the sources give. It also
lists the code, CI or configuration that enforces or embodies the rule. Other
documents state a ruling in one line and link here.

## Two modules

**Rule.** The code is two modules. `RunPlayCore` is the logic library: the
one library target of `Package.swift`, compiled from `RunPlayCore/Sources`.
It holds the domain models, persistence, import and export, video and map
rendering, and the [computational kernels](#kernels-inside-core). It may use
any Apple framework that needs no UI (Core Location, MapKit, AppKit drawing
values, Core Graphics, AVFoundation, ImageIO, CryptoKit) plus the approved
third-party dependencies (ZIPFoundation, the FIT SDK), and it holds no SwiftUI
and no views, windows, panels, or menus. `RunPlayStudio` is the app: the app
target of `RunPlayStudio.xcodeproj`, which links the `RunPlayCore` product
(its tests also link the test-only `RunPlayFITTestSupport` product). UI stays in
Studio. `RunPlayCore` never depends on `RunPlayStudio`. All package tests are
one target, `RunPlayCoreTests` (`RunPlayCore/Tests/RunPlayCoreTests`); its
test-only support targets are `RunPlayEngineTestSupport`
(`RunPlayCore/TestSupport/Engine`) and `RunPlayFITTestSupport`
(`RunPlayCore/TestSupport/FIT`).

**Scope.** `Package.swift`, `RunPlayStudio.xcodeproj/project.xcproj`, and every
Swift source.

**Reason.** Owner ruling: the engine and platform modules (formerly
`RunPlayEngine` and `RunPlayPlatform`) merged into Core, leaving one logic
library with the app on top. The adapter types in
`RunPlayCore/Sources/Engine` that converted between Core models and kernel
values across the old module boundary remain; removing that conversion layer,
and revisiting access levels, are follow-ups.

**Evidence.** [`Package.swift`, `RunPlayCore` target](../Package.swift),
[`project.xcproj`, package product members](../RunPlayStudio.xcodeproj/project.xcproj).

## Safe code by default

**Rule.** Safe code by default. `unsafe` needs a reason recorded where it's
used: interop with no safe form, or a measured problem a user would notice.
Performance work starts from a profiled, user-visible problem, not from an
assumption.

**Scope.** Every Swift source in `RunPlayCore` and `RunPlayStudio`.

**Reason.** Owner ruling.

**Evidence.** `RunPlayCore` builds with strict memory safety
([`Package.swift`, `RunPlayCore` target](../Package.swift)), which makes every
`unsafe` expression visible in source.

## Kernels inside Core

**Rule.** The computational kernels are part of `RunPlayCore`. They live in
`RunPlayCore/Sources/Kernels`, have `package` access, and build with Core's
strict memory safety. Core calls each kernel from exactly one adapter in
`RunPlayCore/Sources/Engine`, with one call per production operation and none
per sample, row, cell, window, tile or interval. No kernel type appears in a
public `RunPlayCore` signature. Kernels do no I/O, retain nothing between
calls, and call nothing back. Their tests live in
`RunPlayCore/Tests/RunPlayCoreTests/Kernels` and run in `RunPlayCoreTests`;
the test-only parity primitives are the `RunPlayEngineTestSupport` target
(`RunPlayCore/TestSupport/Engine`), which no product exposes.

**Scope.** `RunPlayCore/Sources/Kernels`, the adapters in
`RunPlayCore/Sources/Engine`, and their tests.

**Reason.** The kernels were a separate `RunPlayEngine` target with its own
import-boundary validator. The project is moving to two modules, a logic
library and the app, and `package` access already keeps kernel types out of
the public `RunPlayCore` API, so the separate module and its validator
guarded no user-visible property. One call
per production operation keeps conversion out of per-sample loops, and the
cardinality tests enforce it.

**Evidence.** [`Package.swift`, `RunPlayCore` target](../Package.swift),
[`Package.swift`, `RunPlayEngineTestSupport` target](../Package.swift),
`EngineCallCardinalityTests` and
`RouteMetricScaleBucketParityTests.testNativeCallCountsByMode` (call counts).
C++ engine removed in
[#314](https://github.com/shenghaoc/runplay-studio/pull/314).

## Kernels that stay in Swift Core

**Rule.** These computations stay in Swift Core and are not engine kernels:

- Corrected-elevation scale/bucket finalization
  (`RouteMetricScaleBucketSwiftFinalizer`, which makes no engine call). This is
  mode-owned ownership, not an error-driven fallback.
- Cross-workout personal heatmap aggregation. For each workout the engine
  returns exactly the cells it found. Core increments the counts
  dictionary directly from that array.
- The raw ascent fallback (`rawElevationGainMeters` /
  `rawElevationLossMeters` in `RunSummary`), an extraction-stage linear sum in
  Core.
- No further kernel is selected. `MovementProfile`,
  `MetricSmoother`, `SplitCalculator`, `RouteAlignmentSampleBuilder` and Core
  post-DTW block/diagnostics work, and `WorkoutLibraryQueryService` stay in
  Core.

**Scope.** Kernel ownership in `RunPlayCore`.

**Reason.**

- Corrected elevation: a production A/B showed an engine regression above the
  hard gate. The finalizer's doc comment names the gate: "same-machine production A/B of the former C++ kernel showed a regression
  above the 1.05× hard gate".
- Heatmap aggregation: these results come from profiling while the kernel
  was C++23. The per-workout coverage kernel dominated every
  production-reachable configuration. Cross-workout counting was the largest
  remaining Core cost. That cost was Swift `Hasher` work plus dictionary
  growth, not algorithmic work. Output allocation was too small to justify a
  new boundary. The rendered-cell budget caps sorting and materialization.
  The contract reasons hold for the Swift engine. A whole-pass engine
  aggregation call would require a new arbitrary whole-library route-point
  limit (`WorkoutImportResourceLimits` bounds a single workout, not a library).
  It would also run uninterruptibly across the whole library and lose
  per-workout cancellation. A per-workout call would require one of two
  things. One is a retained engine accumulator, which contradicts the contract
  that the engine retains nothing between calls. The other is a Core-owned
  open-addressed table plus a rehash boundary.
- Raw ascent fallback: "it runs once per analysis, is never on a per-view
  path, and an engine boundary would add a kernel contract for no user-visible
  gain."
- `MovementProfile`: "the refreshed one-million-point analysis profile measured
  about 17 ms (8.5% of `analyze`); ordinary routes remain sub-millisecond end
  to end"; its analysis share was too small to justify another engine
  boundary.
- Import parsers: "XML/binary decode is Foundation-bound; end-to-end import is
  not dominated by a portable numeric core once normalization/analysis is
  separated"; they "are not portable pure-numeric kernels".
- `MetricSmoother` alone: "sub-ms / small absolute cost".
- `SplitCalculator`: "modest absolute cost; benefits if timeline/movement stay
  shared in Swift".
- `RouteAlignmentSampleBuilder`: "remaining alignment cost outside native DTW
  is small on ordinary pairs; DTW path is already native."
- Combined full-analysis kernel as the first cutover: "SegmentDetector alone
  already holds most of the analysis wall and is more reviewable as one
  phase."
- Geometry stages migrated as one phase because each boundary crossing pays a
  fixed conversion tax. The tax was roughly 0.9 ms of a bridge call on a
  100,000-point fixture, measured against the C++ kernel at the time.
  Migrating the stages together pays it once.

**Evidence.** [`RouteMetricScaleBucketSwiftFinalizer`](../RunPlayCore/Sources/Services/RouteMetricScaleBucketSwiftFinalizer.swift),
[`RouteMetricProfileBuilder`, scale and bucket finalization by mode](../RunPlayCore/Sources/Services/RouteMetricProfileBuilder.swift),
[`RunPlayRouteMetricScaleBucketAdapter`](../RunPlayCore/Sources/Engine/RunPlayRouteMetricScaleBucketAdapter.swift),
[`RunSummary.rawElevationGainMeters`](../RunPlayCore/Sources/Models/RunSummary.swift),
`RouteMetricScaleBucketParityTests.testNativeCallCountsByMode` and
`EngineCallCardinalityTests` (call counts per mode),
[scripts/run-personal-heatmap-profile.sh](../scripts/run-personal-heatmap-profile.sh),
[scripts/run-remaining-core-hotspot-profile.sh](../scripts/run-remaining-core-hotspot-profile.sh).

## Literal translation and golden digests

**Rule.** Engine numerical code is a literal translation of the C++23 kernels
it replaced, and stays one until a change of behaviour is explicitly decided.
Preserve constants, operation order, and existing limitations. Keep each
multiply and add in its own statement where the original did. Two differences
are decided. One is the equal-weight `+0`/`-0` scale-bucket tie: equal sort
keys keep source order, so the tie has one result. The other is route
distance, which Core Location supplies on the WGS-84 ellipsoid in place of the
spherical haversine ([Apple frameworks first](#apple-frameworks-first)). Each
golden digest test (`*GoldenTests.swift`, one FNV-1a-64 digest for the macOS
arm64 CI platform) pins
the outputs bit for bit. A change that moves a digest is a behaviour change and
needs an explicit decision. Do not re-pin a digest to make a test pass. A
kernel whose outputs depend on the platform math library has no golden digest;
its unit tests are its check. In
the kernels a complexity split may only move statements, and every golden
digest stays unchanged.

**Scope.** `RunPlayCore/Sources/Kernels`; the golden tests in
`RunPlayCore/Tests/RunPlayCoreTests/*GoldenTests.swift`.

**Reason.** Keeping each multiply and add in its own statement means "every
intermediate is rounded exactly as before". The digests "were captured while
the C++ kernels still existed and a differential test proved the Swift and C++
outputs equal bit for bit, so the digests carry that proof forward." That
proof has one exception: the scale-bucket digest. Its constant comes from the
Swift kernel because "the C++ result depended on its standard library" (libc++
selected `-0`, libstdc++ `+0`) for equal-weight `+0` and `-0` metrics. The
scale-bucket digest therefore proves parity with C++ for every field except
that signed-zero tie, where it pins the Swift result. The digests of kernels
that call the platform math library were removed once the port was done: on
Ubuntu 26.04 the DEM digest moved with the last bit of libm's `tan` and
`asinh`, a difference no user sees, while each kernel's unit tests cover its
behaviour.

**Evidence.** [`RouteMetricScaleBuckets.swift`, metric sort key](../RunPlayCore/Sources/Kernels/RouteMetricScaleBuckets.swift),
[`RouteMetricScaleBucketGoldenTests`, type documentation](../RunPlayCore/Tests/RunPlayCoreTests/RouteMetricScaleBucketGoldenTests.swift),
[`RouteMetricScaleBucketGoldenTests`, pinned digest](../RunPlayCore/Tests/RunPlayCoreTests/RouteMetricScaleBucketGoldenTests.swift),
[`EngineParitySupport.swift`, `FNV1a64`](../RunPlayCore/TestSupport/Engine/EngineParitySupport.swift),
the three golden tests in `RunPlayCore/Tests/RunPlayCoreTests/`
(`RouteAlignmentDtw`, `RouteMetricScaleBucket`, `SegmentDetection`). The
libm-dependent goldens were removed: `DemElevation` in
[#376](https://github.com/shenghaoc/runplay-studio/pull/376), and
`ElevationProfile`, `Geodesy`, `PersonalHeatmapCoverage`, `RouteQuality` and
`TrainingLoad` in the follow-up to it. Kernels ported in
[#284](https://github.com/shenghaoc/runplay-studio/pull/284)–[#309](https://github.com/shenghaoc/runplay-studio/pull/309),
C++ removed in [#314](https://github.com/shenghaoc/runplay-studio/pull/314).

## Apple frameworks first

**Rule.** When an Apple framework does a job, use it, and remove the
hand-rolled or Linux-only code that did it. The app and its package build for
macOS only: there is no Linux build and no Linux CI. Every target, the kernels
included, may use Apple frameworks. Route distance is the
first case: `GeoDistance` measures it with `CLLocation.distance(from:)` on the
WGS-84 ellipsoid, and `EngineRouteQuality.process` takes it as an
`EngineDistanceMeters` argument. Pre-release libraries are re-imported rather
than migrated; there is no stored format version that re-derives them on load.

**Scope.** Every target; `Package.swift`; `.github/workflows`.

**Reason.** The owner's rule (2026-12-19): "if there's an apple library for it
that is not available on linux. Remove the code from linux." The owner then
approved the ellipsoid switch and chose to drop Linux completely ("Drop Linux
now"), which retired the engine's Swift-and-C-math import allowlist. Core Location's
ellipsoidal distance differs from the 6,371 km sphere by about −5.6 to
+3.6 m/km on 10 km test tracks. The switch was made before any app release, so
stored routes and route groups from pre-release builds are re-imported and
recomputed instead of version-migrated.

**Evidence.** [`GeoDistance.swift`](../RunPlayCore/Sources/Engine/GeoDistance.swift),
[`RouteQuality.swift`, `EngineDistanceMeters`](../RunPlayCore/Sources/Kernels/RouteQuality.swift),
[`ci.yml`, `gate` job](../.github/workflows/ci.yml).

## Third-party dependencies

**Rule.** Use Apple's frameworks first. When no Apple framework does the job
and a reputable, widely used library already does it, propose that library to
the owner and ask. Do not hand-roll the job instead, and never copy a
library's code into the repository. A dependency is added only after the owner
approves it and its license is reviewed. Each one is exact-pinned, acquired by
the resolver, and listed in `THIRD_PARTY_NOTICES.md`.

**Scope.** `Package.swift`, `Package.resolved`, `THIRD_PARTY_NOTICES.md`, every
target.

**Reason.** The owner's rule (2026-12-19): code with a natural Apple API, or
that a widely used library already provides, should not be hand-rolled, and
copied code loses its provenance (see the ZIPFoundation ruling below).

**Evidence.** [constitution: project invariants](constitution.md#project-invariants),
[THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md).

## ZIPFoundation exact pin

**Rule.** ZIPFoundation 0.9.20 is exact-pinned (`.package(url: "https://github.com/weichsel/ZIPFoundation", exact: "0.9.20")`).
The resolver acquires it, and the repository keeps no copied (vendored) source.
Bumps are manual, reviewable edits to the pin in `Package.swift`. A version
bump MUST re-check both ZIP64 cases in `AppleHealthArchiveServiceTests`. One is
the local-header-offset defect pinned by
`testZip64OffsetSentinelArchiveIsRefusedBecauseZIPFoundationListsNoEntries`.
The other is the readable archive with data descriptors pinned by
`testZip64ArchiveWithDataDescriptorsImportsLikeAPlainArchive`
([Apple Health import](apple-health-import.md#limits-and-refusals)).
The root `Package.resolved` and the Xcode project's `Package.resolved` must pin
the same revision. A ZIPFoundation bump updates both in the same PR. ZIP access is confined to
`RunPlayCore`; `RunPlayStudio` never imports ZIPFoundation.

**Scope.** `Package.swift`, `Package.resolved`,
`RunPlayStudio.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`,
`THIRD_PARTY_NOTICES.md`, `RunPlayCore`.

**Reason.** PR #145: the vendored sources under `ThirdParty/ZIPFoundation`
were copied from upstream's development branch, but `THIRD_PARTY_NOTICES.md`
claimed tag 0.9.20. That provenance was unverifiable. The resolver now acquires
the dependency from the exact pin, and `Package.resolved` records the revision.
CI runs `xcodebuild` with
`-disableAutomaticPackageResolution`, "so a stale Xcode lockfile fails the
build instead of re-resolving."

**Evidence.** [`Package.swift`, `dependencies`](../Package.swift),
[`Package.swift`, `RunPlayCore` target](../Package.swift),
[`Package.resolved`, ZIPFoundation `revision`](../Package.resolved),
[the Xcode project's `Package.resolved`, ZIPFoundation `revision`](../RunPlayStudio.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved),
[THIRD_PARTY_NOTICES.md: ZIPFoundation](../THIRD_PARTY_NOTICES.md#zipfoundation),
[`macos-verify.yml`, Studio build with `-disableAutomaticPackageResolution`](../.github/workflows/macos-verify.yml),
[constitution: project invariants](constitution.md#project-invariants),
[#145](https://github.com/shenghaoc/runplay-studio/pull/145).

## Garmin FIT SDK

**Rule.** Garmin's FIT Swift SDK 21.223.0 is exact-pinned
(`.package(url: "https://github.com/garmin/fit-swift-sdk", exact: "21.223.0")`)
and decodes every FIT file. The resolver acquires it, and it is used
unmodified: the repository keeps no copy of its source and no patch to it. Its
product is a dependency of `RunPlayCore` only. It is licensed under
Garmin's FIT Protocol License Agreement, not an open-source license, and the
owner accepted that license for this project (2026-12-19). These terms apply:

- The app ships the SDK compiled in. The repository does not redistribute the
  SDK's source; the resolver fetches it from Garmin's repository.
- Garmin or the licensee may end the license with 30 days' written notice
  (§9), and Garmin may end it at once on a breach. On termination the SDK must
  be removed and FIT import would need another decoder.
- Any modification or feedback is licensed to Garmin (§5). Do not modify the
  SDK; report a defect upstream or work around it in `FITParser`.
- Do not use the SDK to benchmark the SDK itself (§2f). The import benchmarks
  measure the app, not the SDK.

The SDK brings `apple/swift-collections` (Apache 2.0), which `Package.resolved`
pins with it. A version bump is a manual, reviewable edit that updates both
`Package.resolved` files in the same PR, as for ZIPFoundation. The SDK does not
read compressed-timestamp record headers, so such files are refused
([import formats](import-formats.md#current-limitations)).

**Scope.** `Package.swift`, `Package.resolved`,
`RunPlayStudio.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`,
`THIRD_PARTY_NOTICES.md`, `RunPlayCore/Sources/Importers/FIT*`.

**Reason.** The owner approved the dependency for the consolidation pass
(2026-12-19): the hand-rolled FIT decoder was about 1,400 lines of binary
parsing that the official SDK already provides. The license review found the
termination and feedback clauses above, and the owner accepted them.

**Evidence.** [`Package.swift`, `dependencies`](../Package.swift),
[`FITParser.swift`](../RunPlayCore/Sources/Importers/FITParser.swift),
[THIRD_PARTY_NOTICES.md: Garmin FIT Swift SDK](../THIRD_PARTY_NOTICES.md#garmin-fit-swift-sdk).

## Distribution: build from source

**Rule.** No binaries are published. Anyone who wants the app builds it
locally from source. The Xcode project signs the app ad hoc
(`CODE_SIGN_IDENTITY = -`) with no team, no App Sandbox, no hardened runtime
and no entitlements file. A build needs no Apple ID, team or certificate.
`scripts/build-app.sh` is the one-command build.

**Scope.** `RunPlayStudio/Configuration/*.xcconfig`, `scripts/build-app.sh`,
the README's build instructions, and any future packaging or release work.

**Reason.** No Developer ID identity exists: the owner will not pay for the
Apple Developer Program. Gatekeeper blocks a downloaded app that is not
notarised. Homebrew's main cask tap no longer accepts apps that fail
Gatekeeper. An app that a user builds on their own Mac is not quarantined, so
Gatekeeper does not block it.

**Evidence.** [`Shared.xcconfig`, signing settings](../RunPlayStudio/Configuration/Shared.xcconfig),
[`RunPlayStudio.xcconfig`, `CODE_SIGN_ENTITLEMENTS`](../RunPlayStudio/Configuration/RunPlayStudio.xcconfig),
[`build-app.sh`](../scripts/build-app.sh),
[`macos-verify.yml`, step "Build the app as a user does"](../.github/workflows/macos-verify.yml).

## Apple Health export archive instead of direct HealthKit

**Rule.** RunPlay Studio supports the local Health export archive. Direct
HealthKit is not planned (owner decision: direct HealthKit is out). The project
deliberately supplies no HealthKit entitlement or provisioning profile. It does
not pursue the capability-backed direct access path. This holds regardless of
membership eligibility or the unresolved native macOS availability discrepancy.
The supported path is **Import Apple Health Export…**: read a user-selected
archive locally, review running-workout candidates, and persist only selected
runs and their supported route/HR data. The current documentation does not
establish a universal paid-membership requirement for HealthKit, and that
requirement must not be asserted. No HealthKit importer is presented as support. See the
[import guide](apple-health-import.md) and the
[privacy policy](privacy.md#apple-health-export-import).

**Scope.** Import paths, app entitlements and signing configuration,
`RunPlayCore` (`AppleHealthArchiveService`), `RunPlayStudio` import
commands, user-facing documentation.

**Reason.**

- Project policy: no paid signing identity, provisioning profile or
  restricted entitlement.
- Apple's documentation directs apps to enable the HealthKit capability to add
  `com.apple.developer.healthkit`. With automatic signing, that enables
  HealthKit for the app's App ID. Capability setup involves team
  configuration and provisioning assets. Linking the framework from a SwiftPM
  target is not that configuration.
- A restricted entitlement requires authorization by a provisioning profile.
  An entitlement string alone is not that authorization.
- Apple's supported-capabilities table marks HealthKit available to ADP, ADEP
  and free Apple Developer accounts. The decision therefore rests on the
  signing policy, not on a membership claim. The macOS availability contradiction
  between Apple's HealthKit reference and Configuring HealthKit access does
  not change the decision.

**Evidence.** [`RunPlayStudio.xcconfig`, `CODE_SIGN_ENTITLEMENTS`](../RunPlayStudio/Configuration/RunPlayStudio.xcconfig),
[`Shared.xcconfig`, signing settings](../RunPlayStudio/Configuration/Shared.xcconfig),
[`AppleHealthArchiveService`](../RunPlayCore/Sources/Services/AppleHealthArchiveService.swift),
[`CommandRegistry`, "Import Apple Health Export…"](../RunPlayStudio/Sources/Commands/CommandRegistry.swift),
no `import HealthKit` anywhere in the sources, Apple's
[HealthKit Entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.healthkit),
[Configuring HealthKit access](https://developer.apple.com/documentation/xcode/configuring-healthkit-access),
[Adding capabilities to your app](https://developer.apple.com/documentation/xcode/adding-capabilities-to-your-app),
[restricted-entitlement signing guide](https://developer.apple.com/documentation/xcode/signing-a-daemon-with-a-restricted-entitlement),
[developer account overview](https://developer.apple.com/help/account/basics/about-your-developer-account),
[supported iOS capabilities](https://developer.apple.com/help/account/reference/supported-capabilities-ios)
and [HealthKit framework reference](https://developer.apple.com/documentation/healthkit),
[#238](https://github.com/shenghaoc/runplay-studio/pull/238).

## Terrarium PNG DEM tiles only

**Rule.** Only Terrarium PNG tiles are read, in the slippy-map `z/x/y.png`
layout. GeoTIFF tiles are deferred (owner decision). Buffered variants,
GeoTIFF, WebP, and 16-bit or grayscale PNGs are not read.

**Scope.** DEM elevation correction: `RunPlayCore` tile discovery and
decoding (`TerrariumTileDirectory`).

**Reason.** Not recorded.

**Evidence.** [`TerrariumTileDirectory`](../RunPlayCore/Sources/Services/TerrariumTileDirectory.swift),
[`TerrariumTileDirectory.decodeTerrarium`](../RunPlayCore/Sources/Services/TerrariumTileDirectory.swift),
[#222](https://github.com/shenghaoc/runplay-studio/pull/222).

## Complexity limit

**Rule.** Every Swift function, in sources and tests, stays at or below Lizard
cyclomatic complexity (CCN) 15, checked with:

```bash
uv run --locked --only-group complexity --managed-python python -X utf8 -m lizard RunPlayCore RunPlayStudio Tests -l swift -C 15 -w
```

The limit is plain CCN: no `-m` and no nesting limit. Lizard's default limits
of 1,000 lines and 100 parameters per function stay on as a backstop. The one
exception is a `#lizard forgives(cyclomatic_complexity)` comment inside the
function with a one-sentence reason: one ordered operation, an exhaustive
mapping, or mutually exclusive implementations. It waives only CCN for that
function. In the kernels (`RunPlayCore/Sources/Kernels`) a split may only move statements. Lizard is a
tool, not a package dependency.

**Scope.** All Swift functions in `RunPlayCore`, `RunPlayStudio` and
`Tests`; the `lint` job on every pull
request.

**Reason.** CCN counts the linearly independent paths through a function.
That count is the number of test cases that basis-path testing needs, so it
indicates testing effort. A split helps only when each part can be understood
alone. The exception exists because there "a split would increase what a reader must hold
to follow the function". The rejected alternatives are a limit with no exceptions
("some splits would serve the metric, not the reader"); an allowed count of
warnings or a baseline of known violations ("a new violation could replace an
old one without failing").

**Evidence.** [`ci.yml`, `lint` step "Lizard complexity limit"](../.github/workflows/ci.yml),
[`pyproject.toml`, `complexity` dependency group](../pyproject.toml), `uv.lock`, `uv.toml`,
`.python-version`, ten `#lizard forgives` sites (for example
[`RouteAlignmentDtw.swift`](../RunPlayCore/Sources/Kernels/RouteAlignmentDtw.swift)),
[#329](https://github.com/shenghaoc/runplay-studio/pull/329).
