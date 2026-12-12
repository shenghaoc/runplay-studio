# Performance measurement

This page tells how to measure replay, chart, export and library-load
performance. Use the same procedure for the "before" and "after" numbers of a
performance PR.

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
| `export` | `waitUntilReady` | interval | per frame: wait for the writer input |
| `export` | `render` | interval | per frame: `provider.renderFrame(at:into:)` |
| `export` | `append` | interval | per frame: `adaptor.append(_:withPresentationTime:)` |
| `library` | `loadLibrary` | interval | each `WorkoutLibraryStoreActor.loadLibrary()` call from Studio |

Studio's names are in `RunPlayStudio/Sources/Services/Signposts.swift`;
Platform's are in `RunPlayPlatform/Sources/Services/Signposts.swift`.

`refreshChartData` measures only the data rebuild. The chart's next body
update and render happen after it on the main thread; measure them with the
main thread's CPU time or with Instruments' SwiftUI template.

## Fixture

Do not measure on real workout data that is committed or shared. Generate the
synthetic fixture:

```bash
./scripts/generate-perf-fixtures.sh --output-dir <dir>
```

`<dir>/gpx/` gets `marathon.gpx` (15,000 points at 1 Hz, about 42 km) and 499
shorter runs (30 to 90 minutes). `<dir>/library/` gets a library of all 500,
made through Core's own importer and store, with the marathon selected. The GPX
bytes are the same on every run; the library's IDs are not. The library is
about 800 MB, so put `<dir>` outside the repository or under `.build/`.

## Procedure

1. Build the app with `./scripts/build-app.sh` (Release).
2. Copy `build/RunPlayStudio.app`, give the copy its own `CFBundleIdentifier`
   and sign it ad hoc (`codesign --force --deep --sign -`), so its preferences
   stay apart from your own copy of the app.
3. Clone the fixture library (`cp -cR`) and launch the copy once on it. Let the
   first-launch work finish, then quit. Measure on that warm library.
4. Start the exact executable, not the bundle:
   `RUNPLAY_LIBRARY_ROOT=<lib> <copy>/Contents/MacOS/RunPlayStudio &`.
   `open -a` and `xctrace record --launch` resolve the bundle through Launch
   Services and can start another registered `RunPlayStudio.app` on your real
   library.
5. Record with `xcrun xctrace record --instrument os_signpost --all-processes`,
   started before the launch, and filter on the subsystem. Export the
   `os-signpost` table with `xcrun xctrace export --xpath`.
6. Keep the app's window frontmost and the screen unlocked while you measure.
7. Take the median of three runs. Name the Mac, macOS and Xcode.

Scenarios:

- **Library load:** the `loadLibrary` interval of each launch.
- **Replay:** 10 s of 1× playback from the start of the marathon, on the
  Overview tab and on the Charts tab. Ticks per second is the `tick` count over
  its time span. Main-thread time per tick is the main thread's CPU time
  (`ps -M`, user plus system) across the 10 s divided by the tick count. It
  includes all main-thread work in that window, such as view updates and map
  drawing.
- **Charts:** on the Charts tab, switch the metric between Active Pace, Heart
  Rate and Elevation three times. Report `refreshChartData` per switch, and the
  main thread's CPU time in the 2.5 s after each switch.
- **Export:** File → Route Replay (MP4)…, 30 s, Export Video…, save. Report the
  `export` interval and the sums of `render`, `waitUntilReady` and `append`.
