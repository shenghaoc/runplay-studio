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
values, Core Graphics, AVFoundation, ImageIO, CryptoKit, Accelerate) plus the
approved third-party dependencies (ZIPFoundation, the FIT SDK), and it holds no
SwiftUI and no views, windows, panels, or menus. `RunPlayStudio` is the app: the app
target of `RunPlayStudio.xcodeproj`, which links the `RunPlayCore` product
(its tests also link the test-only `RunPlayFITTestSupport` and
`RunPlayTestSupport` products). UI stays in Studio. `RunPlayCore` never depends
on `RunPlayStudio`. All package tests are one target, `RunPlayCoreTests`
(`RunPlayCore/Tests/RunPlayCoreTests`). The two test-only support targets are in
`RunPlayCore/TestSupport`.

**Scope.** `Package.swift`, `RunPlayStudio.xcodeproj/project.xcproj`, and every
Swift source.

**Reason.** Owner ruling: one logic library with the app on top. Separate
engine and platform modules needed an adapter layer that converted between Core
models and kernel values and gave the user nothing. Core calls the kernels with
its own types ([kernels inside Core](#kernels-inside-core)).

**Evidence.** [`Package.swift`, `RunPlayCore` target](../Package.swift),
[`project.xcproj`, package product members](../RunPlayStudio.xcodeproj/project.xcproj).

## Safe code by default

**Rule.** Safe code by default. `unsafe` needs a reason recorded where it's
used: interop with no safe form, or a measured problem a user would notice.
Performance work starts from a profiled, user-visible problem, not from an
assumption. [Accelerate for array arithmetic](#accelerate-for-array-arithmetic)
needs no profile.

**Scope.** Every Swift source in `RunPlayCore` and `RunPlayStudio`.

**Reason.** Owner ruling.

**Evidence.** `RunPlayCore` builds with strict memory safety
([`Package.swift`, `RunPlayCore` target](../Package.swift)), which makes every
`unsafe` expression visible in source.

## Kernels inside Core

**Rule.** The computational kernels are part of `RunPlayCore`. They live in
`RunPlayCore/Sources/Kernels`, have `internal` access, and build with Core's
strict memory safety. The Core service that owns an operation calls its kernel
directly with Core's own types: it builds the kernel input from its models and
reads the kernel's result type, with no conversion layer or mirror type in
between. A kernel makes one call per production operation and none per
sample, row, cell, window, tile or interval. No kernel type appears in a
public `RunPlayCore` signature. Kernels do no I/O, retain nothing between
calls, and call nothing back. Their tests live in
`RunPlayCore/Tests/RunPlayCoreTests/Kernels` and run in `RunPlayCoreTests`.
The kernels have no golden digests: each kernel's tests assert its observable
behaviour, such as identical routes aligning on the diagonal, or a real hill
staying in the elevation profile.

**Scope.** `RunPlayCore/Sources/Kernels`, the Core services that call them,
and their tests.

**Reason.** `internal` access keeps kernel types out of the public `RunPlayCore`
API, so a separate module with an import-boundary validator would guard no
user-visible property. One call per production operation keeps conversion out of
per-sample loops; each calling service makes its call outside every per-sample
loop.

**Evidence.** [`Package.swift`, `RunPlayCore` target](../Package.swift),
[`ConstrainedDynamicTimeWarpingAligner.swift`, kernel entry points](../RunPlayCore/Sources/Services/RouteAlignment/ConstrainedDynamicTimeWarpingAligner.swift),
[`RouteQualityProcessor.swift`, `processGeometry`](../RunPlayCore/Sources/Services/RouteQualityProcessor.swift).
The C++ code that the kernels come from was removed in
[#314](https://github.com/shenghaoc/runplay-studio/pull/314).

## Computations that are not kernels

**Rule.** These computations stay in Core's services and are not kernels:

- The route colour scale and its buckets (`RouteMetricScaleBuckets`), for
  pace, heart rate, power and corrected elevation. One implementation serves
  the four modes.
- Cross-workout personal heatmap aggregation. For each workout the kernel
  returns exactly the cells it found. Core increments the counts
  dictionary directly from that array.
- The raw ascent fallback (`rawElevationGainMeters` /
  `rawElevationLossMeters` in `RunSummary`), an extraction-stage linear sum in
  Core.
- Segment detection. `SegmentDetector` slides each window along
  `WorkoutTimeline` and reads the climb and descent of a window from
  `ElevationProfile`.
- No further kernel is selected. `MovementProfile`,
  `MetricSmoother`, `SplitCalculator`, `RouteAlignmentSampleBuilder` and Core
  post-DTW block/diagnostics work, and `WorkoutLibraryQueryService` stay
  services.

**Scope.** Kernel ownership in `RunPlayCore`.

**Reason.**

- Route colour scale: a kernel copy of it existed for pace, heart rate and
  power. It gave the same scale and buckets, so the copy was removed. The
  scale sorts its samples once for its three quantiles; with that, a
  one-million-point pace profile is not slower than it was with the kernel.
- Heatmap aggregation: these results come from profiling while the kernel
  was C++23. The per-workout coverage kernel dominated every
  production-reachable configuration. Cross-workout counting was the largest
  remaining Core cost. That cost was Swift `Hasher` work plus dictionary
  growth, not algorithmic work. Output allocation was too small to justify a
  new boundary. The rendered-cell budget caps sorting and materialization.
  The contract reasons also hold for the Swift kernel. A whole-pass aggregation
  kernel would require a new arbitrary whole-library route-point
  limit (`WorkoutImportResourceLimits` bounds a single workout, not a library).
  It would also run uninterruptibly across the whole library and lose
  per-workout cancellation. A per-workout call would require one of two
  things. One is a retained accumulator, which contradicts the contract that a
  kernel retains nothing between calls. The other is a Core-owned
  open-addressed table plus a rehash boundary.
- Segment detection: a kernel made the same searches on a copy of the
  timeline and the elevation profile, and `SegmentDetector` then checked each
  window against the timeline. Both gave the same highlights and records on
  the sample runs. Without the copy, the detection of a 100,000-point route
  took about 12 ms against 14 ms with the kernel (release build, 2026-12-27).
- Raw ascent fallback: it runs once per analysis and is never on a per-view
  path, so a kernel contract would give no user-visible gain.
- `MovementProfile`: "the refreshed one-million-point analysis profile measured
  about 17 ms (8.5% of `analyze`); ordinary routes remain sub-millisecond end
  to end"; its analysis share was too small to justify another
  kernel.
- Import parsers: "XML/binary decode is Foundation-bound; end-to-end import is
  not dominated by a portable numeric core once normalization/analysis is
  separated"; they "are not portable pure-numeric kernels".
- `MetricSmoother` alone: "sub-ms / small absolute cost".
- `SplitCalculator`: "modest absolute cost; benefits if timeline/movement stay
  shared in Swift".
- `RouteAlignmentSampleBuilder`: "remaining alignment cost outside native DTW
  is small on ordinary pairs; DTW path is already native."
- Geometry stages migrated as one phase because each boundary crossing pays a
  fixed conversion tax. The tax was roughly 0.9 ms of a bridge call on a
  100,000-point fixture, measured against the C++ kernel at the time.
  Migrating the stages together pays it once.

**Evidence.** [`RouteMetricScaleBuckets`](../RunPlayCore/Sources/Services/RouteMetricScaleBuckets.swift),
[`DistanceWeightedStatistics.weightedQuantiles`](../RunPlayCore/Sources/Services/DistanceWeightedStatistics.swift),
[`SegmentDetector`](../RunPlayCore/Sources/Services/SegmentDetector.swift),
[`RunSummary.rawElevationGainMeters`](../RunPlayCore/Sources/Models/RunSummary.swift).

## Apple frameworks first

**Rule.** When an Apple framework does a job, use it, and remove the
hand-rolled or Linux-only code that did it. The app and its package build for
macOS only: there is no Linux build and no Linux CI. Every target, the kernels
included, may use Apple frameworks. Route distance is the
first case: `GeoDistance` measures it with `CLLocation.distance(from:)` on the
WGS-84 ellipsoid, and `RouteQuality.process` calls `GeoDistance.distanceMeters`
directly. Kernel tests may inject a spherical haversine through the optional
`RouteDistanceMeasure` seam. `CLLocation.distance(from:)` returns wrong values
when called concurrently at different latitudes, and the archive importer
parses several activities at once. `GeoDistance.distanceMeters` therefore
serializes that call with one static `Mutex` from `Synchronization`;
coordinate validation stays outside the lock. No other production code calls
`CLLocation.distance(from:)` directly. The lock stops that race only. The
result can still depend on the previous call, and the code accepts this: it
does not reset Core Location's state between calls. A test that compares such a
distance with a reference allows a relative difference of 1e-4.

**Scope.** Every target; `Package.swift`; `.github/workflows`.

**Reason.** The owner's rule (2026-12-19): "if there's an apple library for it
that is not available on linux. Remove the code from linux." The owner then
approved the ellipsoid switch and chose to drop Linux completely ("Drop Linux
now"). Core Location's
ellipsoidal distance differs from the 6,371 km sphere by about −5.6 to
+3.6 m/km on 10 km test tracks. The lock exists because concurrent
`CLLocation.distance(from:)` calls at different latitudes can return a wrong
distance: a 2,000,000-call stress through `GeoDistance.distanceMeters` measured
a largest relative error of 1.194 before the lock and 2.49e-6 after it.
The remaining difference is not a race. Core Location reuses a scale from the
previous call when that call was within about 0.005° of latitude, on one
thread too: 0° to 1° of latitude measures 110,574.360 m, and 110,574.614 m
directly after a call at latitude 1°. Measured on macOS 27.3 (2026-12-26), the
largest relative difference was 8.8e-5 on one-degree steps and about 2e-5
(0.19 m) on a simulated 10 km route of 5 m steps; San Francisco to Los Angeles
did not change. This is accepted because it is far below GPS error, and the
one known way to remove it, a fixed call before every real call, depends on
undocumented behaviour and doubles the cost. `MKMapPoint.distance(to:)` is not
a replacement: it measures on a sphere.

**Evidence.** [`GeoDistance.swift`](../RunPlayCore/Sources/Services/GeoDistance.swift),
[`GeoDistanceTests.testConcurrentDistancesMatchSingleThreadedValues` and `testDegreeLengthAfterACallAtTheSameLatitudeStaysWithinTolerance`](../RunPlayCore/Tests/RunPlayCoreTests/GeoDistanceTests.swift),
[`RouteQuality.swift`, `RouteDistanceMeasure`](../RunPlayCore/Sources/Kernels/RouteQuality.swift),
[`ci.yml`, `gate` job](../.github/workflows/ci.yml).

## Accelerate for array arithmetic

**Rule.** Use vDSP for a running sum, sum, mean, minimum, maximum or
element-wise operation over an array of `Double`, in Core and Studio, without
waiting for a profile. Keep a loop when a step depends on a condition or on the
previous result, or when the values are fields read from models in one pass and
an array would exist only for the call.

These stay loops: the elevation gain and loss trend (a state machine of trend,
pivot and extreme with a deadband), heatmap
traversal, DEM sampling, DTW, segment detection and route quality.

**Scope.** `RunPlayCore` and `RunPlayStudio`.

**Reason.** Owner ruling (2026-12-22), which replaces the plan of 2026-12-19 to
adopt Accelerate only where a trace shows the cost. vDSP's running sum, minimum
and maximum equal the loops they replaced. Its sum and mean add in another
order, so their last digits can differ. `vDSP.divide` also rounds differently,
so the weighted quantile, which picks a sample by comparison, divides in
scalar code. vDSP has no defined result for NaN and answers infinity for an
empty minimum, so callers pass finite values and use `vDSP.bounds`.

**Evidence.** [`VectorMath.swift`](../RunPlayCore/Sources/Services/VectorMath.swift),
[`DistanceWeightedStatistics.swift`](../RunPlayCore/Sources/Services/DistanceWeightedStatistics.swift).

## SwiftData for the library

**Rule.** The workout library is stored with SwiftData, in one store file that
`SwiftDataWorkoutLibraryStore` owns. `@Model` classes stay internal to
`RunPlayCore`'s persistence code and never leave the store. `RunPlayStudio` does
not import SwiftData. No third-party database is added. A run's data is in its
own record, linked by UUID and not by `@Relationship`, and the library list never
reads it. Each write is one `save()` on a fresh context without autosave;
`rollback()` is not called. A store that cannot be opened is reported and left as
it is.

**Scope.** Library persistence in `RunPlayCore`. The DEM settings file and
exported session JSON are not part of it.

**Reason.** Apple frameworks come first, and SwiftData covers what the library
needs: atomic saves, records that load without the route data, and writes of only
what changed.
GRDB was considered. It gives a documented table layout and direct SQL, but the
library needs neither, so a third-party dependency is not justified.
`ModelContext.rollback()` can crash after a delete. Core Data traps when a fetch
reads external data that another context's save replaces, so the store does not
let the two run at the same time.

**Evidence.** [`SwiftDataWorkoutLibraryStore`](../RunPlayCore/Sources/Services/SwiftDataWorkoutLibraryStore.swift),
[`WorkoutLibraryRecords`](../RunPlayCore/Sources/Services/WorkoutLibraryRecords.swift),
[`SwiftDataWorkoutLibraryStoreTests`](../RunPlayCore/Tests/RunPlayCoreTests/SwiftDataWorkoutLibraryStoreTests.swift),
Apple Developer Forums threads [761522](https://developer.apple.com/forums/thread/761522)
(large data in a separate entity),
[783694](https://developer.apple.com/forums/thread/783694) (a fetch also queries
to-many relationships) and
[820173](https://developer.apple.com/forums/thread/820173) (`rollback()` crash).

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
The `Package.resolved` files of the root, the workspace and the Xcode project
must pin the same revision. A ZIPFoundation bump updates all three in the same
PR. ZIP access is confined to `RunPlayCore`; `RunPlayStudio` never imports
ZIPFoundation.

**Scope.** `Package.swift`, `Package.resolved`,
`RunPlayStudio.xcworkspace/xcshareddata/swiftpm/Package.resolved`,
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
[the workspace's `Package.resolved`, ZIPFoundation `revision`](../RunPlayStudio.xcworkspace/xcshareddata/swiftpm/Package.resolved),
[the Xcode project's `Package.resolved`, ZIPFoundation `revision`](../RunPlayStudio.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved),
[THIRD_PARTY_NOTICES.md: ZIPFoundation](../THIRD_PARTY_NOTICES.md#zipfoundation),
[`ci.yml`, build with `-disableAutomaticPackageResolution`](../.github/workflows/ci.yml),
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
pins with it. A version bump is a manual, reviewable edit that updates every
`Package.resolved` file in the same PR, as for ZIPFoundation. The SDK does not
read compressed-timestamp record headers, so such files are refused
([import formats](import-formats.md#fit)).

**Scope.** `Package.swift`, `Package.resolved`,
`RunPlayStudio.xcworkspace/xcshareddata/swiftpm/Package.resolved`,
`RunPlayStudio.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`,
`THIRD_PARTY_NOTICES.md`, `RunPlayCore/Sources/Importers/FIT*`.

**Reason.** The owner approved the dependency for the consolidation pass
(2026-12-19): the hand-rolled FIT decoder was about 1,400 lines of binary
parsing that the official SDK already provides. The license review found the
termination and feedback clauses above, and the owner accepted them.

**Evidence.** [`Package.swift`, `dependencies`](../Package.swift),
[`FITParser.swift`](../RunPlayCore/Sources/Importers/FITParser.swift),
[THIRD_PARTY_NOTICES.md: Garmin FIT Swift SDK](../THIRD_PARTY_NOTICES.md#garmin-fit-swift-sdk).

## Garmin Connect import

**Rule.** The app may connect to one outside account: the user's own Garmin
Connect account, through Garmin's Personal API and a key that the user makes
(owner decision, 2026-12-29). The connection is optional and starts only by
hand. It imports runs and nothing else. There is no background sync, no upload
and no other health data. Requests go over HTTPS to
`personal.connectapi.garmin.com` only.

**Scope.** `GarminConnectClient`, `GarminConnectImportService`,
`GarminKeyStore` and the import screen.

**Reason.**

- The key belongs in the login keychain. The app is signed ad hoc without
  entitlements, and the data protection keychain refuses such an app
  (`errSecMissingEntitlement`).
- The key and the token are in no log, error, preference, file or test.
- Garmin can ask for a pause in the middle of an import. The runs that are
  complete are then saved, because a first import could otherwise never finish.
- Another service, or more than runs from Garmin, needs a new owner decision.

## FIT protocol questions

**Rule.** Settle a question about the FIT protocol from Garmin's own SDKs, in this
order: [C++](https://github.com/garmin/fit-cpp-sdk),
[C](https://github.com/garmin/fit-c-sdk),
[Swift](https://github.com/garmin/fit-swift-sdk). Quote the file and line. The
Python and Java SDKs can support an answer but not decide it, and a third-party
port cannot do either. When the C++ and Swift SDKs disagree, say so in the code,
say which one the app follows, and make the case visible in the import report.

**Scope.** `RunPlayCore/Sources/Importers/FIT*`.

**Reason.** The SDKs disagree on scale and offset in developer fields. The C++ SDK
ignores both, the Swift SDK applies them, and the C SDK does not decode these
fields. The app follows the Swift SDK, which reads the file. A wrong choice gives
a plausible number, so it would not be noticed.

**Evidence.** [`FITDeveloperFieldResolver.physicalValue`](../RunPlayCore/Sources/Importers/FITDeveloperData.swift)
and `FITDeveloperDataTests.testDeveloperFieldOffsetIsSubtractedNotAdded`.

## Distribution: disk image on GitHub Releases

**Rule.** GitHub Releases publishes `RunPlayStudio.dmg`, a plain compressed
disk image built with `hdiutil` on a `v*` tag by
`.github/workflows/release.yml`. The release has no zip. The image holds
`RunPlayStudio.app`, a link to `/Applications` and the license text of every
package the app links, so a dependency that ships adds its text there. The
image has no custom background or window layout, and no script or added tool
builds it. The app is ad-hoc
signed by the build (`CODE_SIGN_IDENTITY = -`); it is unsigned for distribution
purposes and is not notarized. The `.dmg` itself is not signed. There is no
Apple Developer ID, no
team and no hardened runtime. The app has no App Sandbox and no entitlements
file. The two Quick Look extensions inside it, for the preview and for the
thumbnail, have only what macOS requires of such an extension: App Sandbox
and read-only access to the file. Nothing re-signs the built app with
`codesign --deep`, which would drop the extensions' entitlements. Users
download the `.dmg`, open it, drag the app to Applications, eject the image
and complete the Gatekeeper step (open once, then System Settings > Privacy &
Security > Open Anyway). The step is needed once for each version, because
each downloaded build is a new ad-hoc-signed app to Gatekeeper. Building from
source remains supported with the `xcodebuild` command in
`CONTRIBUTING.md`.

**Scope.** `RunPlayStudio/Configuration/*.xcconfig`,
`.github/actions/build-release-app`, `.github/workflows/release.yml`, the README install instructions,
`CONTRIBUTING.md` build instructions, and any future packaging or release work.

**Reason.** No Developer ID identity exists: the owner will not pay for the
Apple Developer Program. Without notarization Gatekeeper blocks a downloaded
app; the documented Open Anyway step accepts the ad-hoc-signed app without
notarization or a Homebrew cask. The owner chose a `.dmg` in place of the
earlier zip: it shows the app next to the Applications folder, which is the
usual way to install a Mac app. An app built locally from source is not
quarantined.

**Evidence.** [`Shared.xcconfig`, signing settings](../RunPlayStudio/Configuration/Shared.xcconfig),
[`RunPlayStudio.xcconfig`, `CODE_SIGN_ENTITLEMENTS`](../RunPlayStudio/Configuration/RunPlayStudio.xcconfig),
[`RunPlayStudioQuickLook.xcconfig`](../RunPlayStudio/Configuration/RunPlayStudioQuickLook.xcconfig),
[`RunPlayStudioQuickLook.entitlements`](../RunPlayStudio/QuickLookExtension/RunPlayStudioQuickLook.entitlements),
[`RunPlayStudioThumbnail.xcconfig`](../RunPlayStudio/Configuration/RunPlayStudioThumbnail.xcconfig),
[`RunPlayStudioThumbnail.entitlements`](../RunPlayStudio/ThumbnailExtension/RunPlayStudioThumbnail.entitlements),
[`build-release-app`](../.github/actions/build-release-app/action.yml),
[`release.yml`](../.github/workflows/release.yml),
[`nightly.yml`, step "Build the app as a user does"](../.github/workflows/nightly.yml).

## Apple Health export archive instead of direct HealthKit

**Rule.** RunPlay Studio supports the local Health export archive. Direct
HealthKit is not planned (owner decision: direct HealthKit is out). The project
deliberately supplies no HealthKit entitlement or provisioning profile. It does
not pursue the capability-backed direct access path. This holds regardless of
membership eligibility or the unresolved native macOS availability discrepancy.
The supported path is **Import Apple Health Export…**: read a user-selected
archive locally, count the running workouts it holds, and persist only the new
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
[`WorkoutViewCommands`, "Import Apple Health Export…"](../RunPlayStudio/Sources/Views/WorkoutViewCommands.swift),
no `import HealthKit` anywhere in the sources, Apple's
[HealthKit Entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.healthkit),
[Configuring HealthKit access](https://developer.apple.com/documentation/xcode/configuring-healthkit-access),
[Adding capabilities to your app](https://developer.apple.com/documentation/xcode/adding-capabilities-to-your-app),
[restricted-entitlement signing guide](https://developer.apple.com/documentation/xcode/signing-a-daemon-with-a-restricted-entitlement),
[developer account overview](https://developer.apple.com/help/account/basics/about-your-developer-account),
[supported iOS capabilities](https://developer.apple.com/help/account/reference/supported-capabilities-ios)
and [HealthKit framework reference](https://developer.apple.com/documentation/healthkit),
[#238](https://github.com/shenghaoc/runplay-studio/pull/238).

## Opened files need an app delegate

**Rule.** The window's `onOpenURL` and
`NSApplicationDelegate.application(_:open:)` both receive files that are opened
from Finder or dropped on the Dock icon, and both add them to the one import
queue. Keep both. The app keeps its single `Window` scene.

**Scope.** `RunPlayStudio` app scene and file opening.

**Reason.** Checked with a sample app on macOS 27.3 (2026-12-22). With a single
`Window` scene, `onOpenURL` is called at launch and later, but only for the
first of several files opened together; the rest are lost. With a delegate as
well, `onOpenURL` gets the first file and the delegate gets the rest, in order.
With the delegate alone, it gets every file, but SwiftUI builds the window's
content again on each opening, which would start the app's launch work again.

**Evidence.** [`AppDelegate`](../RunPlayStudio/Sources/AppDelegate.swift),
[`ContentView`, `onOpenURL`](../RunPlayStudio/Sources/Views/ContentView.swift),
`OpenedFilesTests`.

## File drops belong to each column

**Rule.** The sidebar and the detail column each have their own file
`dropDestination`. Do not put one on the split view, or on anything around it.

**Scope.** `ContentView`.

**Reason.** On macOS 27.3 (2026-12-22), a `dropDestination` or `onDrop` around
the split view makes the sidebar's `List` lay out without end: the main thread
stays at 100% and the library never loads. A destination on each column has no
such effect. Launch the app to check a change here; unit tests do not see it.

**Evidence.** [`ContentView`, `opensDroppedFiles`](../RunPlayStudio/Sources/Views/ContentView.swift).

## Route grouping thresholds

**Rule.** Two runs are on the same route when the matched part covers at least
90% of both routes, the median separation is at most 35 m, and the 90th
percentile is at most 100 m. The allowance for an unmatched start or finish is
100 m, or 10% of a shorter route. A route that contains another one is a different route. The user can merge
two routes by hand.

**Scope.** `RouteGroupingPolicy`. Route-Aware comparison has its own, looser
limits in `RouteAlignmentPolicy`.

**Reason.** A wrong merge silently spoils a progress chart, but a wrong split is
visible and the user can merge it. Coverage decides, because GPS quality has a
large effect on separation. The values were measured. With 100 m and 90%, the
closest wrong pair (a loop with a spur) covers 86% and the closest right pair (the
same 2 km twice) covers 95%. A larger unmatched part would also lower the coverage
of two identical short routes. There is no limit on the ratio of the two
distances, because the coverage already gives one.

**Evidence.** [`RouteGroupingPolicy`](../RunPlayCore/Sources/Models/RouteGrouping/RouteGroupingModels.swift),
`RouteGroupingMeasurementTests` (run with `RUNPLAY_ROUTE_GROUPING_MEASURE=1`).

## Trends and the heatmap are not saved

**Rule.** Trends and the personal heatmap are computed from the library when they
are shown, and kept only in memory. Neither has a file or a record in the store.

**Scope.** `TrendsViewModel`, `PersonalHeatmapViewModel` and the Core types that
they use.

**Reason.** The run summaries are already in memory, so a saved copy of a trend
would be a second source of truth that the app must keep correct. The heatmap
depends on filters that the user changes often.

**Evidence.** [`TrendsViewModel`](../RunPlayStudio/Sources/ViewModels/TrendsViewModel.swift),
[`PersonalHeatmapViewModel`](../RunPlayStudio/Sources/ViewModels/PersonalHeatmapViewModel.swift).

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

**Rule.** Every Swift function, in sources and tests, stays at or below
cyclomatic complexity 15, counted by SwiftLint's `cyclomatic_complexity` rule.
The one exception is a `swiftlint:disable:next cyclomatic_complexity` comment on
the line before the function, with a one-sentence reason: one ordered operation,
an exhaustive mapping, or mutually exclusive implementations.
SwiftLint is a tool, not a package dependency.

SwiftLint does not count `&&`, `||` and `?:`. It does not check computed
properties, and so no SwiftUI `body`. Review covers those.

**Scope.** All Swift functions and initializers in `Package.swift`,
`RunPlayCore`, `RunPlayStudio` and `RunPlayStudioDemoUITests`, tests included;
the `lint` job on every pull request.

**Reason.** The number indicates how many test cases a function needs. A split
helps only when each part can be understood alone. The exception exists because
there "a split would increase what a reader must hold to follow the function".
The rejected alternatives are a limit with no exceptions ("some splits would
serve the metric, not the reader"); an allowed count of warnings or a baseline
of known violations ("a new violation could replace an old one without
failing"). At the switch to SwiftLint, a limit of 10 would have needed a split
or an exception for 34 functions. SwiftLint replaced Lizard so that the
repository needs no Python. Lizard also counted `&&`, `||` and `?:` and checked
computed properties.

**Evidence.** [`.swiftlint.yml`](../.swiftlint.yml),
[`ci.yml`, `lint` step "Swift complexity limit"](../.github/workflows/ci.yml),
the `swiftlint:disable:next` sites (for example
[`RouteAlignmentDtw.swift`](../RunPlayCore/Sources/Kernels/RouteAlignmentDtw.swift)),
[#329](https://github.com/shenghaoc/runplay-studio/pull/329).

## One build per pull request

**Rule.** A pull request runs exactly one build on macOS: one Debug
`xcodebuild build-for-testing` of `RunPlayStudio.xcworkspace`, which compiles
the package, the app and both test suites. A new check must read that build. A
check that needs another build, such as a Release build, runs in the nightly.

**Scope.** `.github/workflows/ci.yml` and every action that it calls.

**Reason.** Owner ruling. The macOS job once compiled the same code three times:
the package, the app and a Release app. Those builds took 14 of its 16 minutes,
and both test runs together took less than two. macOS runners are the scarce
part of CI. The price is that a break that only a Release build shows appears in
the nightly, not on the pull request.

**Evidence.** [`ci.yml`, job `macos`](../.github/workflows/ci.yml),
[`nightly.yml`, job `release`](../.github/workflows/nightly.yml),
[`RunPlayStudio.xctestplan`](../RunPlayStudio.xctestplan),
[#373](https://github.com/shenghaoc/runplay-studio/pull/373).

## On-device model for plain-word search

**Rule.** Plain-word search in All Runs is the only AI feature. It uses only
Apple's on-device model (`SystemLanguageModel.default`), never Private Cloud
Compute or another provider. The app reads the fixed words and the user's tag
names. The model reads only the dates, numbers and names that are left. The app
does the unit and date arithmetic, and the normal query finds the runs. The
model gets no run data, picks no runs, and writes no text for the screen. The
search starts only on a user action, and the app shows the applied filters in
words, with an Undo button. There is no cloud AI, no AI summary and no training advice.

**Scope.** `RunPlayStudio`, and every use of the FoundationModels framework.

**Reason.** Owner decision, 2026-12-27. A sentence is faster to write than a set
of filters, and the on-device model keeps it on the Mac. The model can read a
sentence wrongly, so its result must be visible and easy to clear.

**Evidence.** [`PlainWordLexicon.swift`](../RunPlayStudio/Sources/Services/PlainWordLexicon.swift),
[`PlainWordReader.swift`](../RunPlayStudio/Sources/Services/PlainWordReader.swift),
[`PlainWordQuery.swift`](../RunPlayStudio/Sources/Services/PlainWordQuery.swift),
[`PlainWordSearch.swift`](../RunPlayStudio/Sources/ViewModels/PlainWordSearch.swift),
[`PlainWordModelTests.swift`](../RunPlayStudio/Tests/RunPlayStudioTests/PlainWordModelTests.swift).
