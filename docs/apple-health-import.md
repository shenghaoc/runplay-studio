# Apple Health export import

RunPlay Studio supports running workouts from the iPhone Health app's
**Export All Health Data** archive. Use **File → Import Apple Health Export…**
and choose the intact local `export.zip`. Ordinary workout import and watch
folders do not identify Health ZIPs by sniffing their contents.

## Export from your iPhone

1. Open **Health**, select **Summary**, and tap your picture or initials.
2. Tap **Export All Health Data**, then choose a sharing method.
3. Transfer the resulting archive to your Mac, for example with AirDrop or
   Files. Keep it zipped and select it with the Apple Health import command.

These are Apple's [Health data export instructions](https://support.apple.com/guide/iphone/iph5ede58c3d/ios).
The archive includes more health history than RunPlay Studio imports. Keep the
original private, and keep it independently of the app's library.

## Scope and review

The reader streams `apple_health_export/export.xml`, finds running `Workout`
records, follows their `WorkoutRoute/FileReference` GPX references, and joins
**top-level heart-rate records by time overlap** with each workout window.
Running includes indoor and treadmill runs. The reader excludes walking, hiking,
cycling and other activity identifiers before duplicate checking. The review and
final report state how many non-running workouts were skipped.

Review rows show the date, source distance when available, route reference,
heart-rate availability and duplicate status. A route check mark means that the
export names a route file the archive holds. The importer validates that file
when importing. A workout that names a route file the archive cannot supply (see
unmatched route references below) gets its own mark instead. Its row says that it
names a route file the export doesn't contain. It does not count as having a
route, and it imports without a map.
Identical windows are **Duplicate**. Partial overlaps are **Possible duplicate**.
Both flags start unchecked, whether the overlap is in this export or the
existing library. Check a flagged row only after reviewing it. The importer
stages selected runs and saves them in one transaction. If you cancel or the
commit fails, the library stays unchanged. A later import skips exact
library-window matches.

A flagged row shows a warning icon in its Flag column. The line below the table
shows the full reason for the one selected flagged row. Otherwise it shows the
flagged-row count. The line is absent when no row is flagged.

The export provides no workout UUID that this importer uses. The importer
derives the candidate identity locally from the workout window, activity
identifier and source ordinal. A shared route filename is never a workout
identity.

## Routes, summaries and heart rate

Valid routed runs use the ordinary GPX analysis pipeline: distance, pace and
splits are route-derived, even if Health reports a different summary distance.
The summary records `.gpsDerived` provenance.

Each route is checked independently against its workout's absolute time window:

- A route already within the window **±60 seconds**, with actual overlap, is
  retained without changing its analysis.
- An early start or late end **at most five minutes** beyond either endpoint is
  trimmed to the inclusive ±60-second bounds. The importer then analyses the
  route again from the trimmed GPS points. Recording gaps stay disconnected. At
  least two points must survive.
- If there is no overlap, an overrun beyond five minutes, or too few retained
  points, the run imports without that route. The report counts it as
  `routeWindowMismatch`.
- A missing, unreadable or rejected route file also permits a route-less import.
  The report shows it separately from a time mismatch.

A run without a route keeps the source-reported distance when present, the
duration from its workout window, joined HR and the recorded UTC offset. Its summary
records `.sourceReported` provenance. The app invents no route or kilometre
splits. Route-less runs are included in Trends and Training Load, and
longest-run records use summary distance. Heatmap, route grouping,
distance-window records, comparison and replay exclude them.

The app reads heart rate through the workout's single accessor, wherever the
data lives. The summary's average and maximum, the run header and the sidebar
row therefore show it for each run that has readings. They show nothing, not
zero, for a run that has none. The run detail shows it in one of two ways,
depending on whether the run has a route:

- **A route-less run.** The header labels the distance "Distance from Apple
  Health (no GPS route)". Thus nobody reads a figure the app did not measure as
  one it did. A banner above the tabs, and the Overview in place of a map, say
  there is no GPS route. **Charts** opens on Heart Rate and charts the readings
  over elapsed time. There is no distance to plot them against, so the other
  metrics have no data. **Splits** says that splits need a GPS route and shows
  no table, and **Segments** lists none. When you select a route-less run with
  heart rate after a routed run, the chart picker moves to Heart Rate. The
  banner names heart rate only when the run has it, and never mentions cadence.
  The Overview points to the Charts tab only when the run has heart rate.
- **A routed run.** Its route GPX holds no heart rate, so the readings come from
  the Health series. The Heart Rate chart stays on the distance axis. Each route
  point takes the reading that applies at its own timestamp. The chart holds
  that reading until the next one, as replay and the scrub readout do, and draws
  it as steps. The chart does not interpolate or smooth the readings, because an
  average of two readings is a value Health never reported. A GPS-derived
  distance carries no provenance label.

PNG export can produce a metrics-only card without a map. MP4 replay requires
a usable route and explains its absence. Library JSON snapshots keep the summary provenance.
HR has one source: route points or the standalone series, never both. Missing
HR stays missing. The recorded start offset is kept separately from the
UTC instant, so that Trends uses the workout's recorded local date.

## Report counters

The report headline is "The import could not be saved", "Import cancelled",
"Imported N runs", "No runs could be imported", or "Nothing new to add". A
cancelled report begins with the notice that nothing was saved and the library
was left unchanged. The Imported count appears only in the "Imported N runs"
headline and has no report line. Each other nonzero counter adds one report
line. A zero count adds no line. The line for skipped non-running workouts has
two sentences. The line for runs with no route counts only the runs whose route
files could not be read: Without a route minus Route-window mismatch.

| Counter | Meaning |
| --- | --- |
| Imported | Successful runs that did not need a referenced-route fallback; includes runs whose export never named a route. |
| Without a route | Successful imports whose referenced route was unavailable or mismatched; not every route-less run. |
| Route-window mismatch | Successful per-workout fallbacks because the named GPX did not fit the workout's time. The report says runs were imported without a map because the route file did not match the run's time. |
| Trimmed routes | Successful runs whose small route overrun was trimmed; separate from mismatches. |
| Already in your library | Exact window matches left unchanged at import time. |
| Could not be read | Selected workouts that could not be constructed. |
| Not saved | Staged workouts discarded after cancellation or commit failure; not successful imports. |
| Non-running workouts skipped | Parsed workouts excluded by activity identifier before candidate building. |
| Workouts the import cannot read | Workout records with missing or unreadable dates, never offered in review. |
| Unmatched route references | Running workouts whose named GPX the archive cannot supply: absent, matching more than one entry when letter case is ignored, or not a regular file. Workouts of excluded activities are not counted. |

Scan diagnostics also count ignored nested non-HR `Record` elements
by type identifier (`ignoredNonHeartRateRecords`). They also record whether the
HR ceiling required a second pass. These are programmatic diagnostics, not extra
saved health metrics. The importer ignores unsupported nested metrics. It does
not report them as lost heart rate. This version joins only top-level HR
records.

## Limits and refusals

`export.xml` has no individual-source payload cap, because the reader streams
it from a private extracted file. Extraction needs free space equal to the
central directory's declared uncompressed XML size. Actual bytes written may not
exceed that declaration. The importer refuses an oversized expansion and removes
the partial file. Individual GPX entries keep the **100 MiB** payload cap, and
each resulting workout keeps the **1,000,000-point** limit.

The shared archive policy also limits the ZIP file to **2 GiB**, its
listing to **100,000 entries**, and one review to **50,000** running workouts.
The importer refuses an export with more runs before review. The whole-ZIP
limit can reject a legitimate large Health export. It is a known limitation,
not a limit on streamed XML.
The HR buffer holds at most **2,000,000 samples**. Above that, parsing reads the
XML again and keeps only HR that overlaps workout windows. It refuses the import
if that filtered index still exceeds the ceiling.

The importer checks each entry it reads against the checksum the archive
records. A damaged `export.xml` refuses the import. Two cases import the run
without its route, so that the importer does not guess: a damaged route GPX,
and a route path that matches no entry exactly but several when letter case is
ignored.

The guarded DTD elider refuses entities, notations, fixed/default attributes or
other value-supplying declarations. It does not silently discard values.
External DTDs are not fetched.

**ZIP64 limitation:** pinned ZIPFoundation 0.9.20 cannot list a valid archive
whose first entry's local-header offset is stored as zero in a ZIP64 extra
field. The importer refuses such an archive as lacking `export.xml`. It does not
import it as an empty library. This limitation does not affect every ZIP64
archive. Generated tests cover readable ZIP64 archives with data descriptors,
and also the offset-zero refusal. Changing the pin must recheck both cases
([ruling](rulings.md#zipfoundation-exact-pin)).

## Local processing

Processing uses local files only: no HealthKit request, account, upload or
telemetry. The source archive is never changed. The temporary XML is in a
private user-cache directory. The app removes it when the scan finishes, fails
or is cancelled. A later scan cleans stale crash leftovers. Only selected
running workouts reach the library. See [privacy](privacy.md#apple-health-export-import)
and [private-data handling](private-data.md).
Direct HealthKit is outside the project's signing policy; see
[the ruling](rulings.md#apple-health-export-archive-instead-of-direct-healthkit).
