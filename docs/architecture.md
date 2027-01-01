# Architecture

RunPlay Studio is two modules: a logic library and the app on top of it. This
page says where things are and how a run gets from a file to the screen. It also
says who owns what, and which rules are easy to break. The code and its comments
give the details. [Rulings](rulings.md) give the reasons for unusual choices.

## Module structure

```text
RunPlayStudio  →  RunPlayCore  →  ZIPFoundation, Garmin FIT SDK
(the app)         (the logic)
```

`RunPlayCore` never depends on `RunPlayStudio`
([ruling](rulings.md#two-modules)).

- **`RunPlayCore`** is the library target of [`Package.swift`](../Package.swift).
  It holds everything that needs no UI, including map snapshots and video
  rendering. It contains no SwiftUI, views, windows, panels or menus. The
  text panels of a video frame are SwiftUI views, so Studio draws them
  (`VideoPanelRenderer`, through `ImageRenderer`) and passes the images to
  Core's video exporter as a `WorkoutVideoPanelRendering`. Core composites
  them over the map and draws the marker and the progress bar.
- **`RunPlayStudio`** is the app target of `RunPlayStudio.xcodeproj`. It holds
  the SwiftUI views, the UI state and the system integration. It is outside the
  package, so a Core member that it uses must be `public`, not `package`.

| Folder | Contents |
| --- | --- |
| `RunPlayCore/Sources/Models` | Runs, summaries, library state, and policies with their limits |
| `RunPlayCore/Sources/Importers` | GPX, TCX, FIT, JSON and Apple Health parsing |
| `RunPlayCore/Sources/Kernels` | The [computational kernels](#computational-kernels) |
| `RunPlayCore/Sources/Services` | Analysis, storage, archives, comparison, grouping, export, map and video rendering |
| `RunPlayCore/Sources/Accessibility` | The text that VoiceOver speaks, without a UI |
| `RunPlayCore/Sources/QuickLook` | The preview and the icon that the two extensions show |
| `RunPlayCore/TestSupport` | FIT fixtures and image snapshots, for tests only |
| `RunPlayStudio/Sources/ViewModels` | `AppState` and one model for each concern |
| `RunPlayStudio/Sources/Views` | SwiftUI views and Swift Charts |
| `RunPlayStudio/Sources/Commands` | Focused action bundles for the menu commands |
| `RunPlayStudio/Sources/Intents` | The Shortcuts actions and the Spotlight entries |
| `RunPlayStudio/QuickLookExtension`, `ThumbnailExtension` | The sandboxed Finder extensions |
| `RunPlayStudio/Configuration` | Build settings; the project file holds none |
| `RunPlayStudioDemoUITests` | UI tests that are run by hand |

The app has its String Catalog in `Bundle.main`, and Core has its own
([localization](localization.md)).

## From a file to the screen

1. **Choose the path.** `WorkoutImportModel` receives every file, from a
   command, a drop or Finder. A Strava ZIP, an Apple Health ZIP or a FIT file
   with several sessions goes to the import screen, and so does a list of runs
   from Garmin Connect. Any other file goes straight to the import.
2. **Parse.** `WorkoutImporterFactory` picks the importer by file extension. An
   importer turns the file into route points and metadata. Parsing never runs on
   the main actor.
3. **Clean the route.** `RouteQualityProcessor` removes isolated GPS jumps, finds
   recording gaps and settles the distance of each point. It keeps the recorded
   altitude and speed apart from what it derives, and it records what it changed.
4. **Analyse.** `WorkoutAnalysisContext` holds the shared inputs: the clocks
   (`WorkoutTimeline`), the corrected elevation (`ElevationProfile`), movement and
   the smoothed speed. `WorkoutAnalyzer` makes the summary, splits, laps,
   highlights and records from them.
5. **Correct the elevation**, if the user chose a folder of
   [DEM tiles](dem-tiles.md). Apple Health imports skip this step.
6. **Save.** `WorkoutLibraryStoreActor` saves the run in one transaction. The
   library then matches the run with the routes that it knows.
7. **List.** `AppState.workouts` holds a `WorkoutSummary` of each run. It has no
   route.
8. **Open.** `WorkoutDetailLoader` reads the full `RunWorkout` when a view needs
   the route.
9. **Show.** The map, charts, replay and comparison read the same
   `WorkoutAnalysisContext`, so they show the same values. Exports use the same
   run and the same analysis.

A batch import stages each run and commits all of them in one save. Until then,
the library does not list them.

## Who owns what

| State or job | Owner |
| --- | --- |
| Library contents and every change to them | `WorkoutLibraryStoreActor` |
| The store file and its `@Model` records | `SwiftDataWorkoutLibraryStore` |
| Open run, workspace, and the models below | `AppState`, one for each process |
| Imports and opened files | `WorkoutImportModel` |
| Full runs in memory | `WorkoutDetailLoader` |
| Analysis contexts in memory | `WorkoutAnalysisContextCache` |
| Replay position and speed | `ReplayController`, over Core's `PlaybackEngine` |
| All Runs search, filters and selection | `WorkoutLibraryViewModel` |
| Name and notes in the inspector | `WorkoutDetailsEditor` |
| Undo of library edits | `LibraryUndoModel` |
| Comparison and its route matching | `ComparisonViewModel` |
| Heatmap, Trends, Records, Routes | One view model each |
| Clocks and distance lookups | `WorkoutTimeline` |
| Corrected altitude, ascent and descent | `ElevationProfile` |
| Pace and speed at a point | `SmoothedSpeedSeries` |
| Averages of heart rate, power, cadence and dynamics | `TimeWeightedMean` |
| Distance between two coordinates | `GeoDistance` |
| Product limits on file size and route length | `WorkoutImportResourceLimits` |

Data goes one way: store actor, then `AppState`, then views. Studio does not
import SwiftData, and no `@Model` object leaves the store
([ruling](rulings.md#swiftdata-for-the-library)).

The selected run, the detail tab and the inspector state are in
`@SceneStorage`. Sidebar visibility and preferences, such as the map style, are
in `@AppStorage`. Everything else about the workspace resets at launch.

## Clocks

- **Elapsed** is the last timestamp minus the first one. If the timestamps do not
  span any time, it comes from the elapsed value of each point.
- **Active** is the elapsed time without pauses. A pause is the time between two
  route segments.
- **Moving** is the active time without the time that the runner stood still. It
  is an estimate, and an uncertain interval counts as moving.

Thus elapsed is active plus paused, and active is moving plus stopped. The time
totals in a FIT or TCX file are only compared with these clocks. The average pace
uses active time.

Do not mix three divisions of a run. **Splits** are kilometres that the app
calculates. **Laps** are what the watch recorded. **Route segments** are what
pauses and gaps leave.

## Rules that are easy to break

### Routes and time

- **Never connect two route segments.** A change of `routeSegmentIndex` is a
  pause or a gap. No distance, smoothing, elevation change, map line or
  interpolated coordinate crosses it. Kilometre splits and best efforts may span
  one, because they follow cumulative distance.
- **Two points can have the same distance**, before and after a pause. A range
  starts at the second and ends at the first. Use the boundary roles of
  `WorkoutTimeline`; do not search the points yourself.
- **Name the clock.** Replay and the fastest efforts use elapsed time, like a
  race clock. Pace, the slowest kilometre, trends and heart-rate zones use
  active time.
- **Do not overwrite source data.** `altitudeMeters` is what the file said. DEM
  height is in `demAltitudeMeters`, and corrected altitude is only in
  `ElevationProfile`.
- **A missing value stays missing.** Do not turn it into zero or a median.
- **A run may have no route.** Its heart rate is then in `heartRateSeries`. Read
  heart rate through `RunWorkout.heartRateSamples`, which covers both cases.

### Library

- **`WorkoutSummary` has no route.** Code that needs one must load the
  `RunWorkout`, and must allow for a damaged run that cannot be read.
- **A write is one `save()`.** Do not split a change that must be complete.
- **Save and record an edit in one `LibraryUndoModel.inOrder` call.** Edits,
  deletions and undo steps then run one after another, and Undo gives back the
  state that the edit really changed.
- **A pass must merge with what changed meanwhile.** The store actor can do other
  work while a pass is suspended. A user's decision wins over the pass.
- **Bump a library revision once for each pass**, not for each run. Views
  recompute the whole library on a bump, so a bump for each run is quadratic.
- **Clear or key a cache on elevation too.** A DEM correction changes heights but
  no point ID.

### Files from outside

- Read an activity file with `validateLocalFile` and `readBoundedSourceData`.
  They accept only `file:` URLs and stop at the size limit.
- Set `shouldResolveExternalEntities = false` on each `XMLParser`.
- Pass text through `CSVRow.escape` before it goes into a CSV file. A spreadsheet
  can run a field that starts with `=`, `+`, `-` or `@`.
- Refuse a file that is over a limit. Never shorten a run silently.

### Concurrency

- Studio is `MainActor` by default. Core is not isolated. Mark Studio code that
  leaves the main actor `@concurrent` or `nonisolated`.
- Use `async`/`await`, tasks and actors, and `Synchronization.Mutex` for shared
  state. Do not add Combine, `ObservableObject`, `DispatchQueue`,
  `OperationQueue` or `NSLock`. The map snapshotter uses a queue because MapKit
  requires one.
- Use `@unchecked Sendable` and `nonisolated(unsafe)` only for an SDK type that
  lacks the annotation, with a comment that says why it is safe.
- Check for cancellation in long loops, and let `CancellationError` pass. It is
  not a parsing error. Assign or save a result only when it is complete.

### Speed

- A route can have a million points. Use one loop over them, not a chain of
  `map` and `filter`, and never scan the route once for each point.
- Replay changes the position 30 times a second. Do not rebuild a route line,
  chart or analysis on a tick.
- Keep a `DateFormatter` in a `static let`. `ISO8601DateFormatter` is not
  `Sendable`, so a shared one needs a `Mutex`.

### Views

- `RouteMapCanvas` is the only map view. On a comparison, blue is the primary run
  and orange is the other one, so route colours apply only to a single run.
- Route-Aware comparison matches the whole routes first. When that fails or is
  only limited, and one run is clearly longer, it matches the whole shorter run to
  the first part of the longer one that fits. Times and deltas count from the start
  of the matched part, and start again after a recording gap. The direction is
  judged on the match, never from the route's two ends. Route grouping uses the
  same kernel but only whole routes ([ruling](rulings.md#route-grouping-thresholds)).
- Exports draw their own card and frames. They never capture the window.
- The import screen owns its progress. Do not block the main window for it.

## Computational kernels

The kernels in `RunPlayCore/Sources/Kernels` do the heavy arithmetic. Each one is
an `internal` `enum` that one or two Core services call.

| Kernel | Called by |
| --- | --- |
| `RouteQuality` | `RouteQualityProcessor` |
| `ElevationProfileKernel` | `ElevationProfile` |
| `RouteAlignmentDtw` | `ConstrainedDynamicTimeWarpingAligner`, `RouteGroupingMatcher` |
| `PersonalHeatmapCoverage` | `PersonalHeatmapBuilder` |
| `DemTilePlanning`, `DemElevationSampling` | `DEMElevationCorrector` |

### Kernel policy

- **One call for each operation.** Never call a kernel for each point, row, cell,
  window or tile ([ruling](rulings.md#kernels-inside-core)).
- **Borrow the input, return the output.** Input is a `Span`. A kernel keeps
  nothing, calls nothing back, and does no I/O.
- **Fail with a typed error and no partial result.** Bad input must not reach a
  `precondition` or `fatalError`.
- **Core checks limits and cancellation**, before and after the call. A kernel
  cannot be cancelled, so its input must be bounded.
- **Keep the ceiling above the product limit.** `RouteLimits.maxRouteInputSamples`
  is above `maxRoutePointCount`, so a kernel never refuses a route that the app
  accepts. Raise both together.
- Justify in the code: `unsafe`, classes, global mutable state, and generics on a
  hot path.

[Some computations are not kernels](rulings.md#computations-that-are-not-kernels)
on purpose. Kernel tests are in `RunPlayCore/Tests/RunPlayCoreTests/Kernels`.
