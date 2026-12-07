# RunPlay Studio

A native macOS post-run 2D/3D route replay and analysis app for runners.

<p align="center">
  <picture>
    <source media="(prefers-reduced-motion: reduce) and (prefers-color-scheme: dark)" srcset="docs/assets/demo-route-replay-dark-poster.png">
    <source media="(prefers-reduced-motion: reduce)" srcset="docs/assets/demo-route-replay-light-poster.png">
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/demo-route-replay-dark.gif">
    <img src="docs/assets/demo-route-replay-light.gif" width="720" alt="Route Replay export of the synthetic Morning Park Run: a top-down Apple Maps route coloured by relative heart rate, a moving position marker, and a live metrics panel">
  </picture>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/demo-summary-dark.png">
    <img src="docs/assets/demo-summary-light.png" width="420" alt="PNG summary card export of the same run: distance, elapsed, active, and moving time, paces, corrected elevation, heart rate, key segments, and kilometre splits">
  </picture>
</p>

*Generated from the bundled synthetic sample runs — no private workout data,
no screen recording. [`scripts/generate-demo-assets.sh`](scripts/generate-demo-assets.sh)
renders the summary card and the Route Replay video through the app's own
exporters, then makes the looping GIF and still poster with ImageIO. Regenerate
it by running the script or the manual Demo Assets workflow; CI does not
touch it. See
[docs/demo-assets.md](docs/demo-assets.md). Map imagery: Apple Maps.*

## What It Is

RunPlay Studio is a local-first desktop replay studio for GPS running workouts. Import completed runs from GPX, TCX, FIT, or JSON files and explore them with an Apple Maps 2D/3D route view, synchronized charts, calculated kilometre splits, source-recorded laps, and segment highlights.

Time labels are pause-aware: **Elapsed** includes recording gaps, **Active**
excludes gaps between continuous route segments, and **Pace** uses active time.
**Moving** and **Stopped** are conservative GPS-derived estimates within active
time: `active = moving + stopped`. Uncertain active intervals count as moving;
explicit pauses remain paused and are never inferred as stops. **Moving Pace
(est.)** is separate—canonical **Pace** remains active-time based. Sparse or
irregular timing falls back safely to `moving = active`, `stopped = 0`.

---

## Highlights

- Automatic route grouping: cluster runs that follow the same route and watch your pace progress on each one
- **Apple Maps 2D/3D replay** — One route map with a native pitch toggle and synchronized timeline controls
- **Route metric coloring** — Color the single-workout map by solid, relative pace, relative heart rate, relative power, or corrected elevation (not HR zones; comparison and heatmap palettes stay separate)
- **Personal heatmap** — Local density map of places you run most often across the workout library (distinct workouts per cell, not GPS sample density)
- **Trends** — Whole-library trends by week (starting on your first weekday), month, or year: distance, active time, run count, active pace, heart rate, and ascent, with smart-collection scoping and click-through to the runs behind each period
- **Training load** — Per-workout Banister TRIMP from heart rate (one `RunPlayEngine` pass), clearly-labelled conservative estimates for runs without a strap, and a fitness/fatigue/form (CTL/ATL/TSB) chart in Trends. Local-only athlete profile with Tanaka-derived defaults; estimated loads stay out of the model unless you opt in. See [docs/training-load.md](docs/training-load.md)
- **DEM elevation correction** — Correct elevation from Terrarium DEM tiles you download yourself (the app never downloads them): barometric altitude is kept and only its gaps are filled, other recorded altitude is replaced where tiles cover the route, missing tiles fall back per point, and a switch between sources is never counted as climb. Per-run Use Recorded Elevation, a manual library pass, and tile coverage in every import summary. See [docs/dem-tiles.md](docs/dem-tiles.md)
- **Personal records** — Cross-library records for fastest 400 m / 1 km / 1 mile / 5 km / 10 km / half marathon / marathon windows, longest run, and biggest single-run ascent, scoped to the whole library or any All Runs filter, with per-record improvement history and click-through that opens the workout at the record window highlighted on map and charts
- **All Runs library** — Search, filter, sort, favourite, tag, and rename runs; save smart collections as dynamic queries; the sidebar shows bounded Favourites, Recent, and Smart Collections instead of every workout
- **Synchronized views** — Map and charts stay in sync with the timeline
- **Route comparison** — Distance or Route-Aware (constrained DTW) alignment, elapsed/active deltas, active-pace chart, and a shared 2D/3D Apple Maps overlay
- **Segment detection** — Auto-identify active-pace fastest/slowest windows and biggest climb/descent
- **Native session restoration** — One coordinated macOS window restores bounded logical workspace state on relaunch without restoring transient UI; macOS separately owns frame and display placement
- **Chart click/drag to seek** — Click or drag on charts to navigate the run; keyboard Jump to distance and VoiceOver seek actions provide non-pointer equivalents
- **Keyboard and VoiceOver** — Native menus for File, Workout, Replay, Library, View, and Help → Keyboard Shortcuts; chart descriptors, map summaries, and deliberate announcements without 30 fps spam
- **English, 简体中文, 繁體中文** — The whole app, VoiceOver, PNG summary card, and MP4 replay HUD in English, Simplified Chinese, and Traditional Chinese, with units, dates, 12/24-hour time, and week start from your locale. CSV and JSON exports stay a language-neutral schema. See [docs/localization.md](docs/localization.md)
- **Local-only privacy** — No app-operated cloud backend, account, telemetry, analytics, or AI API
- **Strava bulk archive import** — Import running activities from a local Strava export ZIP (no login or network)
- **Apple Health export review** — Keeps running workouts, including indoor and treadmill runs, counts skipped non-running activities, and leaves duplicate or overlapping runs unchecked by default; warning icons expose full flag reasons through tooltips and VoiceOver, with a wrapping detail line for the selected flagged row. Headings and controls have separate accessibility labels.
- **Multi-session FIT import** — Review every session in a multi-session `.fit` file and import the supported runs as separate workouts in one transaction
- **Watch-folder import** — Optionally watch one or more local folders and import new GPX, TCX, FIT, and JSON files automatically: a settle check never imports a file being written, a per-folder SHA-256 ledger never imports the same content twice, and results appear in a non-modal toolbar panel with per-file success/skip/error and Reveal in Finder

---

## Supported Formats

### Import

| Format | Status | Notes |
|--------|--------|-------|
| JSON   | ✅ Full support | Native format, all fields supported |
| GPX    | ✅ Track support | Requires at least one timestamp; partial missing timestamps are interpolated; HR/cadence via extensions |
| TCX    | ✅ Full support | Training Center XML with recorded-lap summaries, HR, cadence, distance; seamless laps stay continuous; partial missing timestamps are interpolated |
| FIT    | ✅ Common running activities | CRC-validated binary activity files with compressed timestamps, session selection, multi-session review and batch import, recorded-lap preservation, pause/resume boundaries, enhanced metrics, and developer data fields (running power and running dynamics with provenance); importing real device files landed in #143 — earlier builds rejected them at the header; see limitations below |
| Apple Health export archive | Supported | Running workouts from `export.zip`, with route-less and HR support; use **Import Apple Health Export…**. See [the import guide](docs/apple-health-import.md). |
| Direct HealthKit | Not planned | A provisioned HealthKit capability is outside this project's signing policy. See [the ruling](docs/rulings.md#apple-health-export-archive-instead-of-direct-healthkit). |

**File picker**: the macOS open panel allows generic file data so `.json`, `.gpx`, `.tcx`, and `.fit` files can be selected in the app. Unsupported extensions are rejected by importer validation with a clear error message. Apple Health archives use **Import Apple Health Export…**; ordinary file import does not sniff ZIP contents.

### Export

| Format | Description |
|--------|-------------|
| JSON   | Explicit elapsed, active, paused, moving/stopped estimates, pace, diagnostics, elevation source and DEM coverage, splits, and segments |
| CSV    | Splits and segments with explicit clock and pace columns; estimated moving/stopped labels |
| PNG    | Configurable summary card (exact 1200×1600 px): optional map, Light/Dark, route colors |

---

## Privacy

RunPlay Studio is a **local-only** application:

- **Local workout processing** — Workout data is processed on your Mac. Imported workouts are stored locally in the app's `Application Support/RunPlayStudio/` directory. The original imported file is not modified; the normalized workout snapshot remains available even if the original file is moved or deleted.
- **No app-operated cloud, accounts, or telemetry** — The app has no backend service, sign-up/login, usage tracking, or phone-home behavior.
- **No AI APIs** — No external AI services are used.
- **MapKit map content** — Apple MapKit loads map content from Apple services over the network. Requests cover the map region derived from your route coordinates, so the general area of your route is visible to Apple Maps. No workout file data or metrics are sent by the app.
- **DEM elevation tiles** — Elevation tiles are read from a folder you choose on your Mac. The app downloads nothing and remembers the folder only as a local bookmark.
- **Deleting a workout** removes the stored library copy, not the original imported file.

For manual dogfooding with real workouts, keep private files in ignored local
paths and follow [docs/private-data.md](docs/private-data.md). Public fixtures
and demo assets must be synthetic or anonymized.

## Application session restoration

RunPlay Studio uses one app-owned main window and one app-owned `AppState` for
the coordinated workspace. macOS owns native window frame restoration; the
app supplies a display-aware default near 1200×800 only when no restorable
frame exists.

The separate Studio session file restores the visible workout, All Runs or
smart-collection query context, Personal Heatmap filters, Trends period/range/scope,
comparison pair, alignment mode,
distance, workout tab/map presentation, replay position and speed, and sidebar
visibility. The library manifest remains authoritative for workout order,
selected workout, favourites, tags, assignments, and smart collections.
Replay always returns paused. Import/export sheets, alerts, editors, map/cache
data, table selections, query results, and in-progress operations are never
restored. Missing or corrupt session data falls back to the manifest-selected
workout and safe defaults. Secondary-display placement requires matching
hardware.

---

## Demo

See [docs/demo-script.md](docs/demo-script.md) for a 3–5 minute walkthrough using bundled synthetic data.

The README media at the top are generated, not recorded:
`./scripts/generate-demo-assets.sh` renders the PNG summary card, a Route
Replay MP4, and a Comparison Replay MP4 in Light and Dark from the bundled
synthetic sample runs, and makes a GIF and reduced-motion poster from each
Route Replay with ImageIO. The manually triggered **Demo Assets** workflow does the same on CI's
runner image and uploads the files as an artifact. Only the summary cards,
GIFs, and posters are committed; [docs/demo-assets.md](docs/demo-assets.md) covers the
fixed settings, the size budget, and how to refresh `docs/assets/`.

See [docs/release-notes/v0.1.0-demo.md](docs/release-notes/v0.1.0-demo.md) for the historical v0.1 demo notes, and
[docs/release-notes/v0.1.0.md](docs/release-notes/v0.1.0.md) for product v0.1.0 release notes.

---

## Distribution

The **release pipeline is prepared**, but **no official release has been
published yet**. Releases are unsigned or ad-hoc signed; Developer ID signing
and notarization are not planned ([ruling](docs/rulings.md#release-signing)). See [docs/releasing.md](docs/releasing.md).

| Channel | Signing | Notarized | Gatekeeper | Use |
|---------|---------|-----------|------------|-----|
| **Demo artifact** (`scripts/package-demo.sh`) | Unsigned (demo/testing only; linker ad-hoc may appear on arm64) | No | May block | Evaluation only |
| **Release artifact** (`scripts/package-release.sh --signing-mode adhoc`) | Ad hoc | No | May block | Release builds |

Do **not** treat an unsigned demo zip as an official binary.

Authoritative marketing version: root [`VERSION`](VERSION) file (`0.1.0`).
Architecture: **Apple Silicon (arm64) only** — not universal.

---

## Current Status

The package (SwiftPM) and the app (Xcode project) build, and both test suites
pass.

| Check | Status |
|-------|--------|
| `swift build` (package) | ✅ Pass |
| `swift test` (package tests) | ✅ Pass |
| `xcodebuild build-for-testing` / `test-without-building` (app and Studio tests) | ✅ Pass |
| Core tests (`swift test --filter RunPlayCoreTests`) | ✅ Pass (platform-neutral) |
| CI | ✅ GitHub Actions macOS + Linux (Core) |
| Release packaging dry-run tooling | ✅ In-repo (`scripts/package-release.sh`) |
| Official release | ⏳ Not yet published (unsigned or ad-hoc signed; Developer ID not planned) |

### Core Testability

The `RunPlayCore` target is a platform-neutral Swift library with no Apple UI
framework dependencies. It depends on `RunPlayEngine`, a pure Swift
computational engine that uses only the Swift standard library and the platform
C math module. The package has no C or C++ target
([ruling](docs/rulings.md#pure-swift-engine)). The engine provides route input
values, geodesy primitives, and one kernel per production operation: combined
route-quality geometry, per-workout personal heatmap coverage, the
constrained-DTW path solve for Route-Aware comparison, the SegmentDetector
window searches, the multi-pass ElevationProfile build, pace, heart-rate and
power route-metric scale and bucket finalization, heart-rate training load, and
DEM tile planning and bilinear sampling. Corrected-elevation scale/bucket
finalization intentionally stays in Swift Core
([ruling](docs/rulings.md#kernels-that-stay-in-swift-core)).

```text
Core stage-1 ordered [RoutePoint]
    → Core-owned contiguous engine sample array (+ optional selection bytes)
    → one EngineRouteQuality.process call (inputs borrowed as Span)
    → Core retained points / provenance / diagnostics
    → Core source-speed validation
    → one engine sample array
    → one EngineElevationProfile.build call
    → Core ElevationProfile + public distance queries
```

The engine receives each point's original array offset as its source index; the
Core `UUID` remains authoritative. Timestamps are copied exactly from
`Date.timeIntervalSinceReferenceDate` without rounding. The engine borrows its
inputs for one synchronous call, retains nothing, and returns its output by
value. Route operations must use one engine call rather than per-point calls,
and only `RunPlayCore` imports the engine: Platform and Studio never see an
engine type ([ruling](docs/rulings.md#engine-import-boundary)).

Route-metric extraction and distance-domain smoothing remain in Core. Core sends
one optional numeric value and interval weight per finalized interval, then
materializes localized labels and public `RouteMetricProfile` values from the
numeric result. Platform map-line coalescing, profile availability/caching,
cancellation, UI, diagnostics, and persistence are outside the engine.

The engine's numerical code is a literal translation of the C++23 kernels it
replaced: the 6,371,000 m Earth radius, the Haversine formula, projection
coefficients, operation order, and existing limitations are all unchanged. A
golden digest test per kernel pins the outputs bit for bit on each CI platform
([ruling](docs/rulings.md#literal-translation-and-golden-digests)).

**Core performs route-size validation, basic field sanitization, sorting,
initial source-segment compaction, source-speed validation, public elevation
models and distance queries, diagnostics translation, public models, and
persistence.**

**The engine performs production outlier evidence, isolated-point rejection,
implicit gap inference, final segment compaction, supplied-distance policy, and
normalized cumulative distances through one call.** No scalar per-point
production engine calls are allowed.

**For Route-Aware comparison, the engine performs the bounded band-packed
constrained-DTW path solve through one call.** Core builds the compact
alignment samples, detects route direction, constructs alignment blocks,
calculates diagnostics and quality, maintains the in-memory cache and task
lifecycle, and publishes the public alignment models. Alignment is bounded
in Core at 2,000 samples per route and in the policy at 4,000,000 band cells.
One engine call occurs per alignment attempt; none occurs per
dynamic-programming row or cell. A failed solve throws a typed error and
returns no path. Cancellation is checked before and after the engine call and
during conversion and output translation, never inside it.

Supported workout size is bounded in Core by `WorkoutImportResourceLimits`
(1,000,000 route points per workout, 100 MiB source payload). The engine's
`EngineRouteLimits.maxRouteInputSamples` sits 25% above that as an internal
safety ceiling.

The release benchmark and profile runners (`scripts/run-*-benchmark.sh`,
`scripts/run-*-profile.sh`) are local tools that never run in CI.
[docs/engine.md](docs/engine.md) lists each runner and what it measures.

The package checks this boundary with:

```bash
# Engine import boundaries, the SwiftPM target graph and the Xcode
# project's package links
python3 scripts/validate-swift-engine-boundaries.py

# Build the pure Swift engine and run its tests
swift build --target RunPlayEngine
swift test --filter RunPlayEngineTests

# The engine tests under AddressSanitizer (Linux; LeakSanitizer suppressions
# cover only corelibs XCTest's own test-discovery and suite setup)
LSAN_OPTIONS=suppressions=$PWD/scripts/lsan-xctest-discovery.supp \
  swift test --sanitize=address --filter RunPlayEngineTests

# Verify RunPlayCore can be consumed by an external Swift package
swift build --package-path Tests/PackageConsumerSmoke

# Build core library (includes the engine adapters)
swift build --target RunPlayCore

# Run core tests only (includes the adapter and golden digest tests)
swift test --filter RunPlayCoreTests
```

See [CONTRIBUTING.md](CONTRIBUTING.md) and the
[constitution](docs/constitution.md) for repository rules,
[docs/architecture.md](docs/architecture.md) for detailed architecture, and
[docs/verification.md](docs/verification.md) for testing and verification.

---

## Build Requirements

- macOS 26.0+
- Xcode 26.6+ (for the Swift 6.3.3 toolchain)
- Swift 6.3.3+

---

## How to Build

The repository holds two things that build together:

- a **Swift package** (`Package.swift`) with `RunPlayEngine`, `RunPlayCore` and
  `RunPlayPlatform` and their tests;
- an **Xcode project** (`RunPlayStudio.xcodeproj`) whose `RunPlayStudio` app
  target and `RunPlayStudioTests` unit tests use that package as a local
  package.

The app is built only through the Xcode project. Use the Xcode that CI selects
(Xcode 26.6) or a newer one; select it with `xcode-select` or
`DEVELOPER_DIR`. The command lines below pass `SWIFT_SUPPRESS_WARNINGS=NO`,
which Xcode 26.6 needs to build the local package (see
[verification](docs/verification.md#validation)). Building in the Xcode 26.6 IDE is not supported; use a newer
Xcode for ⌘R, or the command line.

### Xcode

```bash
git clone https://github.com/shenghaoc/runplay-studio.git
cd runplay-studio
open RunPlayStudio.xcodeproj
```

Xcode opens the project and resolves the local package and its pinned
dependency. To run:
1. Select the **RunPlayStudio** scheme in the toolbar
2. Choose **My Mac** as the destination
3. Press **⌘R** to build and run

The app will launch with two bundled sample runs pre-loaded so comparison mode can be tried immediately. Import additional runs via the sidebar import button (supports JSON, GPX, TCX, and FIT files).

### Command Line

```bash
# The package: build it and run its tests
swift build
swift test

# The app: build it, then open it
xcodebuild build -project RunPlayStudio.xcodeproj -scheme RunPlayStudio -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/xcode SWIFT_SUPPRESS_WARNINGS=NO && open .build/xcode/Build/Products/Debug/RunPlayStudio.app

# The app's tests (Studio)
xcodebuild test -project RunPlayStudio.xcodeproj -scheme RunPlayStudio -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/xcode SWIFT_SUPPRESS_WARNINGS=NO
```

### Package vs Xcode project

| Entry point | What it builds |
|-------------|----------------|
| `open RunPlayStudio.xcodeproj` / `xcodebuild` | The app, its unit tests, and the package products it links |
| `swift build` / `swift test` | The package only: engine, Core and Platform, and their tests (also on Linux for Core) |

The Xcode project is committed and is the source of truth for the app target;
no project generator is used. Its source, localization and test folders are
synchronized folders and `Resources` is a folder reference, so adding or
removing a file there does not change `project.pbxproj`.

---

## CI and Demo Packaging

### GitHub Actions CI

Every pull request runs lint and the lane selector, then only the lanes its
changed paths can reach (the table is in
[verification](docs/verification.md#lane-selection)):

- **macOS** — engine build + engine target-graph and Xcode-project link check + `swift test` for the package (narrowed to the Platform tests when only Platform changed, and skipped when only Studio changed) + `xcodebuild build-for-testing` and `test-without-building` for the app and the Studio tests
- **Linux** — engine boundary validator (whenever a change can reach Linux or macOS) + engine build and tests + `swift test --filter RunPlayCoreTests` through the gate script (these when a change can reach Core)
- **Linux sanitizers** — the engine tests under AddressSanitizer

Test counts are reported in the GitHub Actions step summary.

A nightly workflow (`.github/workflows/nightly.yml`) runs the whole
pull-request lane, with every lane selected, on `main` when `main` has moved,
plus the release-mode test compile. Release packaging is verified by the
Release workflow: run a dry run (`dry_run=true`) on the tag commit before
tagging. The README demo media tool is not part of CI.

### README Demo Assets Artifact

A manually-triggered **Demo Assets** workflow (`.github/workflows/demo-assets.yml`)
renders the README demo media from the bundled synthetic sample runs and
uploads them as the `runplay-demo-assets` artifact. It never commits; see
[docs/demo-assets.md](docs/demo-assets.md) for refreshing `docs/assets/`.

To trigger it: go to **Actions → Demo Assets → Run workflow**.

### Demo App Artifact

A manually-triggered **Package Demo** workflow (`.github/workflows/package-demo.yml`) builds an unsigned `.app` bundle and uploads it as a GitHub Actions artifact.

To trigger it: go to **Actions → Package Demo → Run workflow**.

GitHub downloads the artifact as an outer archive containing
`RunPlayStudio.app.zip`. Unzip the downloaded archive, then unzip
`RunPlayStudio.app.zip` and double-click the app to run it.

#### Packaging Limitations

| Limitation | Detail |
|------------|--------|
| **Unsigned** | The app has no distribution signature; only the linker's ad-hoc signature is on its executable. macOS Gatekeeper will block it by default. Right-click → Open to bypass. |
| **Not notarized** | The app has not been submitted to Apple for notarization. |
| **Bundled sample runs** | The bundle includes the synthetic sample runs from `RunPlayStudio/Resources/` for demo purposes. |
| **arm64 only** | Built for Apple Silicon. Intel Macs are not supported. |
| **For demo/testing only** | This artifact is intended for evaluation, not production use. |

To build a local `.app` bundle:

```bash
./scripts/package-demo.sh
# Output: .build/artifacts/RunPlayStudio.app
```

## Supported Import Formats

| Format | Status | Notes |
|--------|--------|-------|
| JSON   | ✅ Full support | Native format, all fields supported |
| GPX    | ✅ Track support | Requires at least one timestamp for elapsed/active pace analysis; partial missing timestamps are interpolated; normalized elapsed values are used when timestamps do not span; HR/cadence via extensions |
| TCX    | ✅ Full support | Training Center XML with recorded-lap summaries, HR, cadence, distance; seamless laps stay continuous; partial missing timestamps are interpolated |
| FIT    | ✅ Common running activities | CRC-validated binary activity files with compressed timestamps, session selection, multi-session review and batch import, recorded-lap preservation, pause/resume boundaries, enhanced metrics, and developer data fields (running power and running dynamics with provenance); importing real device files landed in #143 — earlier builds rejected them at the header; see limitations below |
| Apple Health export archive | Supported | Running workouts from `export.zip`, with route-less and HR support; use **Import Apple Health Export…**. See [the import guide](docs/apple-health-import.md). |
| Direct HealthKit | Not planned | A provisioned HealthKit capability is outside this project's signing policy. See [the ruling](docs/rulings.md#apple-health-export-archive-instead-of-direct-healthkit). |

**File picker**: the macOS open panel allows generic file data so `.json`, `.gpx`, `.tcx`, and `.fit` files can be selected in the app. Unsupported extensions are rejected by importer validation with a clear error message. Apple Health archives use **Import Apple Health Export…**; ordinary file import does not sniff ZIP contents.

**FIT scope**: Common running activity files validate header and file CRCs, decode compressed timestamps, and retain standard file-ID, record, event, lap, session, activity, and device-info messages in source order. A file with zero or one session message imports directly; a file with several session messages opens the **Import FIT Sessions** review sheet, where supported running sessions become separate workouts committed in one transaction. Timer boundaries preserve route gaps, and supplied distance is used per valid segment. Developer data fields (running power and running dynamics) and native record running dynamics are decoded with provenance; component accumulation, subfield expansion, and course/workout files remain unsupported. Real-device-file import landed in #143: before it, the parser required the wrong header data-type magic and rejected every genuine FIT file at the header, and a device writing `session.timestamp == start_time` collapsed a whole run to a single route point.

## App Features

### Apple Maps 2D/3D Route Replay (MapKit for SwiftUI)

RunPlay Studio uses one SwiftUI `Map` for both presentations. One in-map
2D/3D control changes the same route map between a flat overhead view and a
pitched 3D perspective; it does not switch to a separate 3D renderer.

**What you see:**
- Apple Maps roads, labels, points of interest, terrain, and buildings
- Blue route polyline with start, finish, and replay-position annotations
- Top-down 2D and realistic-elevation pitched 3D on the same map
- The same route overlays and replay state in both modes

**Controls:**
- **2D/3D** — One in-map toggle bound to the MapKit camera pitch
- **Pan/rotate/zoom** — Standard Apple Maps interactions
- **Fit Route** — Reframes the route without changing to another view
- **Zoom stepper** — Native MapKit zoom control

### Overview (Default)
- Map with route overlay as the default landing view
- Run summary metrics for Distance, Elapsed, Active, and active Pace
- Replay controls whose total duration is elapsed time
- Real map context via Apple MapKit (loads map tiles from Apple services)

### Charts (Swift Charts)
- Pace, elevation, heart rate, power, and speed over distance
- Interactive scrubbing synced to replay
- Heart-rate chart shows an explicit no-data state when usable HR samples are unavailable
- Power chart shows "No power data available" when the workout carries no power

### Split and Recorded-Lap Analysis
- Automatic global kilometre **calculated splits** that continue through pauses
- **Recorded laps** preserved from FIT lap messages and TCX `<Lap>` summaries (triggers, source totals, route-derived clocks)
- Splits workspace mode selector: Distance Splits vs Recorded Laps when source laps exist
- Per-split/lap elapsed, active, moving/stopped estimates, pace, elevation, and heart rate
- Distance Splits Power column only when a split carries `averagePowerWatts` (the only conditional column); hidden and reordered columns persist across workouts and relaunch
- Current calculated split and recorded lap highlighted during replay; seek to lap start
- Fastest/slowest segment highlighting

### Synchronized Replay
All views stay in sync with the replay position:
- Map route marker updates with the timeline in both 2D and 3D
- Charts show selection indicator at current distance
- **Chart click/drag to seek** — drag on charts to navigate the run
- Current metrics panel shows real-time data
- Timeline slider drives all views

Replay runs on elapsed time. During a recording gap its clock advances while
the marker, distance, and active time hold at the pre-pause endpoint; the marker
jumps to the real resume point only at the resume timestamp.

Chart drag behavior: dragging on any chart pauses playback and seeks to the selected position. Visual feedback shows an orange indicator during drag.

### Segment Detection
Automatically identifies key run segments:
- Fastest 400m
- Fastest 1km
- Slowest 1km
- Biggest climb
- Biggest descent

Segments are detected using distance-based sliding windows and active time for
pace. Windows may continue across a pause in cumulative distance, while
elevation and geographic interpolation never bridge the gap. Selecting a
segment highlights it on the map and seeks the replay to its start.

### Export
Export workout data as local files:
- **JSON Summary** — Elapsed, active, paused, active/elapsed pace, calculated splits, recorded laps, and segments
- **Distance Splits CSV** — Explicit elapsed/active duration and pace columns, elevation, heart rate, and an `Avg_Power_W` column that is always present
- **Recorded Laps CSV** — Source triggers, route-derived clocks, and source-reported totals (distinct from splits); filename suffix `recorded-laps`
- **Segments CSV** — Active duration/pace with elapsed endpoints and metrics
- **Combined CSV** — `# Distance Splits`, `# Recorded Laps` (only when present), `# Segment Highlights`, then `# Running Dynamics` (only with power or dynamics) in one file
- **PNG Summary Card** — Exact 1200×1600 pixel summary image with optional static Apple Maps region, Light/Dark appearance, and Solid/Pace/HR/Power/Elevation route coloring (reuses live-map builders)
- **Route Replay (MP4)** — Offline deterministic H.264 video at 1920×1080 / 30 fps (15, 30, or 60 second presets). Compresses the full source elapsed timeline (including pauses and recording gaps) into the selected length with a static top-down map, start/finish markers, moving position marker, and metric HUD. Does not record the screen or live replay.
- **Comparison Replay (MP4)** — Same media contract for two-workout Distance or Route-Aware comparison. One combined top-down map with primary blue `P` and comparison orange `C` markers, dual metric panels, deltas, and matched clocks in Route-Aware mode. Opened from Compare when a valid pair exists; never records the live Compare view.

All exports are local-only. No data is uploaded to a RunPlay Studio service.
PNG export opens a configuration sheet, generates a deterministic card with
`ImageRenderer` at scale 1.0 (GUI context required), and optionally composites
MapKit basemap imagery with custom route overlays. Map failure offers Retry or
Export Without Map. No Screen Recording permission is required.
Video export streams frames through AVFoundation into a temporary file, validates
the asset, then replaces the user-chosen destination. Map failure offers Retry
and Cancel (basemap-free video is out of scope). The completed MP4 is never
loaded into memory as `Data`.
The README demo media are generated from bundled synthetic data through these
same exporters ([docs/demo-assets.md](docs/demo-assets.md)).

### Route Comparison

Compare two completed runs side by side:

- Alignment modes: **Distance** (equal cumulative distance) and **Route-Aware**
  (constrained dynamic time warping over GPS route shape)
- Summary deltas for distance, Active Time, Elapsed Time, paused time, active pace, elevation, and heart rate (whole-workout; independent of alignment mode)
- Per-split and recorded-lap tables remain distance/ordinal, not DTW-aligned
- Active pace chart over distance or matched route progress
- One comparison map whose native pitch toggle switches both route overlays
  between 2D and 3D
- Distance or matched-route slider with elapsed/active/pace deltas
- Route-Aware quality panel, opposite-direction / low-coverage fallbacks
- Warnings for different pause durations, distances, route shapes, and missing data

---

## Limitations

- Route-Aware alignment is GPS shape matching, not road-level map matching or survey-grade geometry
- Opposite-direction runs and large cyclic start rotations are unavailable or limited in Route-Aware mode
- Moving-time estimation remains an estimate; Active is recorded time inside continuous route segments
- FIT support targets common running activities rather than the full FIT profile; developer data fields (running power, running dynamics) are decoded, while component accumulation, subfield expansion, and course/workout files remain unsupported
- A Strava archive entry that itself contains several running sessions is reported as unsupported rather than opening a nested review sheet
- Direct HealthKit access is not planned; Apple Health export archives are supported through a separate review/import command
- No cloud sync, accounts, or web interface
- macOS only (requires SwiftUI and MapKit)
- PNG export requires GUI context (`ImageRenderer`); map-inclusive export needs MapKit network access for basemap tiles
- Video export needs a usable GPS route and playable elapsed timeline; MapKit network access for one basemap snapshot per preparation; encoding is offline and does not depend on live replay

## Roadmap

See [docs/phase-plan.md](docs/phase-plan.md) for detailed development phases.

---

## License

MIT License — see [LICENSE](LICENSE)
