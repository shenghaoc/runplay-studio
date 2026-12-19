# Performance measurement

This page tells how to measure replay, chart, export, library-load and
batch-import performance. Use the same procedure for the "before" and "after"
numbers of a performance PR. The [Phase 0 baseline](#phase-0-baseline) is at the
end.

## Signposts

Studio and Platform emit `OSSignposter` signposts. Core and the engine emit
none: Core builds on Linux, where `os` does not exist, so Studio wraps its
calls into Core.

All signposts use the subsystem `com.shenghaoc.runplay-studio` (the app's
bundle identifier), also in a re-signed copy with another bundle identifier.

| Category | Name | Kind | Where |
|---|---|---|---|
| `replay` | `tick` | event | each `ReplayController.advancePlayback(by:)` |
| `replay` | `syncFromEngine` | interval | `ReplayController.syncFromEngine` |
| `charts` | `refreshChartData` | interval | `MetricsChartView.refreshChartData()` |
| `export` | `export` | interval | one `OfflineH264VideoAssetEncoder.export` call, message `<n> frames` |
| `export` | `render` | interval | per frame: `provider.renderFrame(at:into:)` |
| `export` | `append` | interval | per frame: `PixelBufferReceiver.append(_:with:)`, including the wait for the writer input |
| `library` | `loadLibrary` | interval | each `WorkoutLibraryStoreActor.loadLibrary()` call from Studio |
| `library` | `openWorkout` | interval | `AppState.openWorkout(id:)`, from the request until the run is selected, message `read` or `in memory` |
| `library` | `buildHeatmap` | interval | one Personal Heatmap build: reading the routes and building, message `<n> runs` |
| `library` | `batchImport` | interval | each Strava archive, Apple Health or multi-session FIT import from its review sheet, message `<n> items` |

Studio's names are in `RunPlayStudio/Sources/Services/Signposts.swift`;
Platform's are in `RunPlayPlatform/Sources/Services/Signposts.swift`.

`refreshChartData` measures only the data rebuild. The chart's next body
update and render happen after it on the main thread; measure them with the
main thread's CPU time or with Instruments' SwiftUI template.

## Task names

The long-lived tasks have names (`Task(name:)`, `addTask(name:)`). Instruments'
Swift Concurrency instruments show a task by its name. A name has no other
effect. The names are literals at the call sites.

| Area | Task names | Where |
|---|---|---|
| Library load | `decodeLibraryWorkout` | each concurrent decode of `WorkoutLibraryStoreActor.loadLibrary()` |
| Library reads | `readWorkout` | each read of `WorkoutLibraryStoreActor.loadWorkouts(ids:)` |
| Archive import | `scanArchive`, `importArchive`, `parseArchiveActivity` | `WorkoutImportModel`; one `parseArchiveActivity` per activity in the parse window of `WorkoutArchiveService` |
| Other batch imports | `importFITSessions`, `scanAppleHealthExport`, `importAppleHealthRuns` | `WorkoutImportModel` |
| Video export | `exportVideo`, `previewVideo`, `prepareVideoMap`, `prepareVideoRoute`, `renderVideoPoster`, `buildVideoAnalysisContext`, `probeVideoRouteProfile` | `WorkoutVideoExportViewModel`, `WorkoutVideoExporter` |
| Comparison video export | `exportComparisonVideo`, `previewComparisonVideo`, `alignComparisonVideo`, `resolveComparisonAlignment` | `ComparisonVideoExportViewModel` |
| Heatmap | `computeHeatmap`, `readHeatmapRoutes`, `buildHeatmapSnapshot` | `PersonalHeatmapViewModel` |
| Route grouping | `assignRouteGroups`, `backfillRouteGroups`, `reclusterRouteGroups`, `loadRepresentativeRoute`, `detectRouteReversals` | `RouteGroupsViewModel` |

The library load itself runs in the root view's `.task`, which has no name.
The `loadLibrary` signpost interval marks the load. The `decodeLibraryWorkout`
child tasks mark only its concurrent decode of the workout files: a load of one
workout, or with one decode at a time, starts none.

## Fixture

Do not measure on real workout data that is committed or shared. Generate the
synthetic fixture:

```bash
./scripts/generate-perf-fixtures.sh --output-dir <dir>
```

`<dir>/gpx/` gets `marathon.gpx` (15,000 points at 1 Hz, about 42 km) and 499
shorter runs (30 to 90 minutes). `<dir>/library/` gets a library of all 500,
made through Core's own importer and store, with the marathon selected.
`<dir>/batch-import.zip` is a Strava-style export of `run-001` to `run-100`. The
GPX bytes are the same on every run; the library's IDs are not. The script
deletes the GPX files and the archive of an earlier run in `<dir>` first, so the
archive holds only files of this run. It stops if `<dir>/library/` exists. The
library is about 800 MB, so put `<dir>` outside the repository or under `.build/`.

## No Accessibility requests

Do not let anything query the app through Accessibility from launch to quit: no
UI scripting, Accessibility Inspector or VoiceOver. The app answers these
requests on its main thread. After one client has asked, SwiftUI also keeps the
accessibility tree current for the life of the process, so later chart updates
cost more, also when no request arrives during the sample. On the Phase 0
baseline this raised the Charts-tab replay from about 250 ms to about 360 ms of
main-thread time per tick, and a metric switch from about 500 ms to 710 ms.

Drive the app with input events instead: find its window with
`CGWindowListCopyWindowInfo` and post clicks and keys with `CGEvent`. The
program that posts them needs the Accessibility permission, but it sends the
app no Accessibility request.

## With an Accessibility client attached

Some rows ask for the figure with a client attached, because that is what a
VoiceOver user pays. Run the same scenario with a second process that walks the
app's Accessibility tree once after launch, then stays attached until the sample
ends: it registers an `AXObserver` for the application's value, title, layout,
creation, destruction and focus notifications, and reads each element that one
names. Say in the report that the client was attached. This is a stand-in, not
VoiceOver, which sends other requests.

## Procedure

1. Build the app with `./scripts/build-app.sh` (Release).
2. Copy `build/RunPlayStudio.app`, give the copy its own `CFBundleIdentifier`
   and sign it ad hoc with the `com.apple.security.get-task-allow` entitlement,
   so its preferences stay apart from your own copy of the app and Instruments
   can attach to it.
   Debug builds have their own bundle ID and library by default; a Release copy
   does not.
3. Clone the fixture library (`cp -cR`) and launch the copy once on it. Let the
   first-launch work finish, then quit. Measure on that warm library.
4. Start the exact executable, not the bundle:
   `RUNPLAY_LIBRARY_ROOT=<lib> <copy>/Contents/MacOS/RunPlayStudio &`.
   Keep the process ID (`$!`) with the run's results.
   `open -a` and `xctrace record --launch` resolve a bundle through Launch
   Services and can start another registered `RunPlayStudio.app` on your real
   library.
5. Keep the screen unlocked (`caffeinate -d -i`) and the app's window frontmost.
   Check both after the sample, and repeat the run if either changed.
6. Run each scenario three times. Report the minimum, median and maximum. Name
   the Mac, macOS, Xcode, appearance and commit.

## Signpost times and CPU

Start the recording before the app, and stop it after the app quits:

```bash
xcrun xctrace record --instrument os_signpost --all-processes --output <trace>
```

Export the `os-signpost` table with `xcrun xctrace export --xpath`. Keep only the
rows whose `process` has the process ID of the app you started, and whose
subsystem is the one above. The subsystem alone is not enough: every copy of the
app uses it, and `--all-processes` records them all. Read main-thread CPU time
with `ps -M` (user plus system).

## SwiftUI body counts, hitches and hangs

1. Start the executable suspended (`posix_spawn` with
   `POSIX_SPAWN_START_SUSPENDED`), so the recording knows every view.
2. `xcrun xctrace record --template SwiftUI --instrument os_signpost --attach <pid> --output <trace>`,
   wait until it records, then `kill -CONT <pid>`.
3. Run the scenario. **Stop the recording before you quit the app.** If the app
   quits first, the trace has no SwiftUI data.
4. Export the `swiftui-updates`, `hitches`, `potential-hangs` and `os-signpost`
   tables. Cut them to the scenario's time span with the signposts; for a metric
   switch, start 0.6 s before `refreshChartData`, because the first body update
   comes before it. Count the `View Body Updates` rows by module and view name.
   Keep the `Skipped Update` rows apart: Instruments can label the same body
   `Update` in one run and `Skipped Update` in another. The `swiftui-updates`
   export is large (more than 1 GB for a 10 s replay at 4 ticks a second).

A replay that keeps 30 ticks a second makes about eight times as many updates,
and its 10 s export does not finish in useful time. Sample 3 s instead: press
Play again to pause after 3 s, then stop the recording. Report body updates per
second and per tick, and name the sample length. Check hangs over the full 10 s
in a signpost run: a gap of more than 250 ms between two `tick` events is a
hang.

## Allocations

**Library load.** Record from the start of the process:

1. Start the executable suspended, as in step 1 of the SwiftUI section.
2. `xcrun xctrace record --template Allocations --instrument os_signpost --attach <pid> --time-limit <limit> --output <trace>`,
   wait until it records, then `kill -CONT <pid>`.
3. Wait until the library has loaded, stop the recording, then quit the app.
   Check that the trace holds the `loadLibrary` interval.

The recording covers the launch and the load, and it slows both, so do not read
the load time from it. With the 500-workout library the trace is large and can
take many minutes to save. Set a time limit and watch the free disk space.

**Any later scenario, such as an export.** Attach after the library has loaded,
so the recording does not include the load:

1. Start the app as in step 4 of the procedure and wait until the library has
   loaded.
2. `xcrun xctrace record --template Allocations --attach <pid> --output <trace>`.
3. Run the scenario, stop the recording, then quit the app.

For both, export
`tracks/track[@name="Allocations"]/details/detail[@name="Statistics"]`. Read the
`All Heap & Anonymous VM` row for the total, and the other rows for each type.

## Memory footprint

Allocations gives no peak. Measure the footprint in runs without Allocations,
which adds memory itself.

Sample the footprint during the scenario:

```bash
footprint --sample 0.25 -f bytes -j <samples.json> -p <pid>
```

Start it just before the scenario and stop it with Ctrl-C just after. The
scenario's peak is the highest `phys_footprint` of the samples. Report it with
the first sample (before) and the last (after). A peak shorter than the sampling
interval can be missed.

Do not use `phys_footprint_peak` for a scenario. It is the highest value since
the process started, so an earlier and higher peak, such as that of the library
load, hides the scenario's own. A fresh launch does not help, because each launch loads the
library. Use `phys_footprint_peak` only for the library load itself: read it
when the load ends, before any other scenario.

## Scenarios

- **Library load:** the `loadLibrary` interval of each launch. The call decodes
  workout files concurrently, up to eight at a time and no more than the active
  processor count, so name the Mac's core count with the figure. Upgrading and
  re-saving stay serial, in manifest order.
- **Open a run:** select runs in the sidebar, one at a time. The figure is the
  `openWorkout` interval, which holds the file read and the selection. Report
  the marathon apart from the shorter runs.
- **Heatmap:** open Personal Heatmap from a run's Overview, with the default
  filters. Report the `buildHeatmap` interval and the peak footprint while it
  runs, sampled every 0.1 s with `footprint --sample`.
- **Replay:** 10 s of 1× playback from the start of the marathon, on the
  Overview tab and on the Charts tab. Press Play, then leave the app alone until
  the sample ends. Ticks per second is the `tick` count over its time span.
  Main-thread time per tick is the main thread's CPU time across the 10 s
  divided by the tick count. It includes all main-thread work in that window,
  such as view updates and map drawing.
- **Metric switch:** on the Charts tab with replay stopped, switch the metric
  between Active Pace, Heart Rate and Elevation three times, and move the
  pointer out of the window after each click. The figure is how long the app
  stops responding: record with `xctrace record --instrument Hitches
  --instrument os_signpost --attach <pid>` and take the longest hitch in the
  `hitches` table around each `refreshChartData`. The hang table lists only
  delays from about 250 ms. Beside it, report `refreshChartData` per switch and
  the main thread's CPU time in the 2.5 s after each switch.
- **Export:** File → Route Replay (MP4)…, 30 s, Export Video…, save. Report the
  `export` interval and the sums of `render` and `append`.
  For memory, report the footprint before, at the peak and after.
- **Batch import:** start on an empty library root (the fixture library already
  holds these runs). File → Import Strava Archive…, choose `batch-import.zip`,
  import all 100 runs. Report the `batchImport` interval.

## Phase 0 baseline

Measured in December 2026, before the first performance change. Apple M5 (4
performance and 6 efficiency cores), 16 GB, macOS 27.2.1, Xcode 27.2, Release
build, light appearance, no Accessibility requests. The synthetic fixture had
500 workouts with the 15,000-point marathon open, and the window was frontmost.
Each cell is the minimum, median and maximum of three runs. PR #355 names the
measured commit.

These figures come from before two corrections to the procedure. The signposts
were filtered by subsystem only, and the memory peaks are
`phys_footprint_peak`, the peak since launch. Compare a later change with its own
parent commit, not with these tables.

### Signposts and CPU

| Scenario | Metric | min / median / max |
|---|---|---|
| Library launch, 500 workouts (warm cache) | `loadLibrary`, s | 6.35 / 6.43 / 7.14 |
| Batch import, 100 runs into an empty library | `batchImport`, s | 19.42 / 19.73 / 19.90 |
| 10 s of 1× replay, Overview | ticks per second | 30.03 / 30.07 / 30.09 |
| | main-thread ms per tick | 21.7 / 22.2 / 23.2 |
| | `syncFromEngine`, ms | 0.04 / 0.06 / 0.06 |
| 10 s of 1× replay, Charts | ticks per second | 3.90 / 3.91 / 4.01 |
| | main-thread ms per tick | 244 / 251 / 251 |
| | median tick gap, ms | 254 / 257 / 257 |
| Metric switch (×9 per run, median) | `refreshChartData`, ms | 0.59 / 0.60 / 0.74 |
| | main-thread ms in 2.5 s | 480 / 490 / 510 |
| Export Route Replay, 30 s (900 frames, 1920×1080) | `export`, s | 3.78 / 3.82 / 4.17 |
| | `render` sum, s | 1.09 / 1.18 / 1.34 |
| | `render` per frame, ms | 1.11 / 1.19 / 1.47 |
| | `waitUntilReady` sum, s | 2.12 / 2.37 / 2.53 |
| | `append` sum, s | 0.014 / 0.015 / 0.017 |

### SwiftUI instrument

| Scenario | Metric | min / median / max |
|---|---|---|
| Charts replay, 10 s | `MetricsChartView.body` per second | 3.7 / 3.8 / 3.8 (once per tick) |
| | Swift Charts view bodies per second | 8.1 / 8.2 / 8.2 |
| | all view bodies per second | 1279 / 1304 / 1377 |
| | hitches in the 10 s | 27 / 30 / 31 |
| | total hitch time, s | 10.1 / 10.2 / 10.3 |
| | longest hitch, ms | 792 / 792 / 817 |
| | hangs (250 ms or more) in the 10 s | 38 / 38 / 38 |
| | median hang, ms | 265 / 267 / 267 |
| | longest hang, ms | 282 / 293 / 297 |
| Metric switch | Swift Charts view bodies per switch | 4 / 4 / 4 |
| | hangs per switch | 1 / 1 / 1 |
| | median hang, ms | 488 / 498 / 501 |
| | hitches in 9 switches | 9 / 9 / 10 |
| | median hitch, ms | 492 / 500 / 500 |

Instruments labelled `MetricsChartView.body` `Update` in one replay run and
`Skipped Update` in two. The count includes both.

### Memory, 30 s export

| Metric | min / median / max |
|---|---|
| Footprint before export, MB (signpost runs) | 804 / 852 / 854 |
| Footprint after export, MB | 888 / 889 / 903 |
| `phys_footprint_peak`, MB | 1108 / 1114 / 1118 |
| `phys_footprint_peak` minus before, MB | 256 / 264 / 310 |
| After minus before, MB | 37 / 49 / 84 |
| Allocations, persistent heap and anonymous VM at the end, MiB | 838 / 839 / 841 |
| Allocations, total bytes allocated, MiB | 2458 / 2462 / 2477 |
| Footprint under Allocations, peak, MB | 1138 / 1149 / 1155 |
| Footprint under Allocations, after minus before, MB | 7 / 13 / 35 |

### Effect of an Accessibility client

The same build, measured three ways:

| Metric | Old driver (AX calls in the sample) | AX tree walked once before, none in the sample | No AX request from launch to quit |
|---|---|---|---|
| Overview replay, main-thread ms per tick | 24.2 / 24.3 / 24.4 | 23.0 / 23.8 / 27.4 | 21.7 / 22.2 / 23.2 |
| Charts replay, main-thread ms per tick | 348 / 358 / 373 | 346 / 359 / 373 | 244 / 251 / 251 |
| Charts replay, ticks per second | 2.65 / 2.76 / 2.85 | 2.63 / 2.73 / 2.82 | 3.90 / 3.91 / 4.01 |
| Metric switch, main-thread ms in 2.5 s | 710 / 710 / 750 | 720 / 720 / 720 | 480 / 490 / 510 |

The calls inside the sample were not the cost. After one client has asked, later
chart updates cost about 40% more for the life of the process.

### Export wait

These measurements predate the encoder's move to the receiver API. It then waited in
`OfflineH264VideoAssetEncoder.waitUntilReady`, which polled with a 2 ms sleep,
and the tables above show that wait as its own `waitUntilReady` interval. The
encoder now appends through `AVAssetWriterInput.PixelBufferReceiver`, whose
async `append` suspends until the input is ready, so the wait is inside the
`append` interval and there is no poll. The export has not been measured since.

A scratch build tried two other waits, three exports each, interleaved. Times
are in seconds:

| Wait | `export` | `render` sum | `waitUntilReady` sum | `append` sum |
|---|---|---|---|---|
| 2 ms sleep-poll (today) | 3.76 / 3.76 / 3.85 | 1.33 / 1.33 / 1.36 | 2.12 / 2.15 / 2.15 | 0.015 / 0.015 / 0.016 |
| KVO on `isReadyForMoreMediaData` | 3.78 / 3.78 / 3.84 | 1.54 / 1.55 / 1.55 | 1.95 / 1.96 / 1.97 | 0.015 / 0.015 / 0.015 |
| 0.2 ms sleep-poll | 3.77 / 3.77 / 3.77 | 1.35 / 1.35 / 1.36 | 2.12 / 2.14 / 2.14 | 0.015 / 0.016 / 0.016 |

- With the 2 ms poll, 642 of 900 frames waited, in 708 polls.
- About 1.96 s of the 2.15 s is real waiting. A shorter poll does not shorten the
  export, so the encoder sets the time on this Mac.

### Not measured

SwiftUI data for the Overview replay, a cold page cache, batch import from Apple
Health or multi-session FIT, export presets other than 30 s, comparison video,
hitches during an export, dark appearance, and other hardware.
