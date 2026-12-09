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
The archive includes more health history than RunPlay Studio imports; keep the
original private and retain it independently of the app's library.

## Scope and review

The reader streams `apple_health_export/export.xml`, finds running `Workout`
records, follows their `WorkoutRoute/FileReference` GPX references, and joins
**top-level heart-rate records by time overlap** with each workout window.
Running includes indoor and treadmill runs. Walking, hiking, cycling and other
activity identifiers are excluded before duplicate checking; the review and
final report state how many non-running workouts were skipped.

Review rows show the date, source distance when available, route reference,
heart-rate availability and duplicate status. A route check mark means the
export names a route file the archive holds; the importer validates that file
when importing. A workout naming a route file the archive cannot supply (see
unmatched route references below) gets its own mark instead: its row says it
names a route file the export doesn't contain, it does not count as having a
route, and it imports without a map.
Identical windows are **Duplicate**; partial overlaps are **Possible duplicate**.
Both flags start unchecked, whether the overlap is in this export or the
existing library. Check a flagged row only after reviewing it. Selected runs
are staged and saved in one transaction; cancelling or failing the commit
leaves the library unchanged. A later import skips exact library-window matches.

A flagged row shows a warning icon in its Flag column. The line below the table
shows the full reason for the one selected flagged row; otherwise it shows the
flagged-row count, and it is absent when no row is flagged.

The export provides no workout UUID used by this importer. Its candidate
identity is derived locally from the workout window, activity identifier and
source ordinal; a shared route filename is never a workout identity.

## Routes, summaries and heart rate

Valid routed runs use the ordinary GPX analysis pipeline: distance, pace and
splits are route-derived, even if Health reports a different summary distance.
The summary records `.gpsDerived` provenance.

Each route is checked independently against its workout's absolute time window:

- A route already within the window **±60 seconds**, with actual overlap, is
  retained without changing its analysis.
- An early start or late end **at most five minutes** beyond either endpoint is
  trimmed to the inclusive ±60-second bounds, then analysed again from the
  trimmed GPS points. Recording gaps remain disconnected. At least two points
  must survive.
- No overlap, an overrun beyond five minutes, or too few retained points means
  the run imports without that route, counted as `routeWindowMismatch`.
- A missing, unreadable or rejected route file also permits a route-less import;
  it is reported separately from a time mismatch.

A run without a route retains source-reported distance when present, duration
from its workout window, joined HR and the recorded UTC offset. Its summary
records `.sourceReported` provenance. The app invents no route or kilometre
splits. Route-less runs participate in Trends and Training Load, and
longest-run records use summary distance. Heatmap, route grouping,
distance-window records, comparison and replay exclude them.

Heart rate is read through the workout's single accessor, wherever it lives. The
summary's average and maximum, the run header and the sidebar row therefore show
it for any run that has readings, and show nothing, not zero, for a run that has
none. The run detail presents it according to whether the run has a route:

- **A route-less run.** The header labels the distance "Distance from Apple
  Health (no GPS route)", so a figure the app did not measure is not read as one
  it did. A banner above the tabs, and the Overview in place of a map, say there
  is no GPS route. **Charts** opens on Heart Rate and charts the readings over
  elapsed time; there is no distance to plot them against, so the other metrics
  have no data. **Splits** says that splits need a GPS route and shows no table,
  and **Segments** lists none. Selecting a route-less run with heart rate after
  a routed run moves the chart picker to Heart Rate. The banner names heart
  rate only when the run has it and never mentions cadence; the Overview points
  to the Charts tab only when the run has heart rate.
- **A routed run.** Its route GPX holds no heart rate, so the readings come from
  the Health series. The Heart Rate chart stays on the distance axis: each route
  point takes the reading that applies at its own timestamp, held until the next
  as replay and the scrub readout hold it, and drawn as steps. Nothing is
  interpolated or smoothed, because an average of two readings is a value Health
  never reported. A GPS-derived distance carries no provenance label.

PNG export can produce a metrics-only card without a map; MP4 replay requires
a usable route and explains its absence. Library JSON snapshots retain the summary provenance.
HR has one source: route points or the standalone series, never both. Missing
HR is left missing. The recorded start offset is retained separately from the
UTC instant so Trends uses the workout's recorded local date.

## Report counters

The report headline is "The import could not be saved", "Import cancelled",
"Imported N runs", "No runs could be imported", or "Nothing new to add". A
cancelled report begins with the notice that nothing was saved and the library
was left unchanged. The Imported count appears only in the "Imported N runs"
headline and has no report line. Each other nonzero counter adds one report
line; a zero count adds none. The line for skipped non-running workouts has two
sentences. The line for runs with no route counts only the runs whose route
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

Scan diagnostics additionally count ignored nested non-HR `Record` elements
by type identifier (`ignoredNonHeartRateRecords`) and whether the HR ceiling
required a second pass. These are programmatic diagnostics, not extra saved
health metrics. Unsupported nested metrics are ignored; they are not reported
as lost heart rate. Only top-level HR records are joined in this version.

## Limits and refusals

`export.xml` has no individual-source payload cap: it is streamed from a
private extracted file. Extraction needs free space equal to the central
directory's declared uncompressed XML size. Actual bytes written may not exceed
that declaration. An oversized expansion is refused and the partial file is
removed. Individual GPX entries retain the **100 MiB** payload cap and each
resulting workout retains the **1,000,000-point** limit.

The current shared archive policy also limits the ZIP file to **2 GiB**, its
listing to **100,000 entries**, and one review to **50,000** running workouts;
an export with more runs is refused before review. The whole-ZIP limit can
reject a legitimate large Health export; it is a known limitation, not a limit
on streamed XML.
The HR buffer holds at most **2,000,000 samples**. Above that, parsing rereads the
XML and retains only HR overlapping workout windows; it refuses the import if
that filtered index still exceeds the ceiling.

Every entry read is checked against the checksum the archive records. A damaged
`export.xml` refuses the import. A damaged route GPX, or a route path that
matches no entry exactly but several when letter case is ignored, imports that
run without its route rather than guess.

The guarded DTD elider refuses entities, notations, fixed/default attributes or
other value-supplying declarations rather than silently discarding values.
External DTDs are not fetched.

**ZIP64 limitation:** pinned ZIPFoundation 0.9.20 cannot list a valid archive
whose first entry's local-header offset is stored as zero in a ZIP64 extra
field. Such an archive is refused as lacking `export.xml`; it is not imported
as an empty library. This does not affect every ZIP64 archive: generated tests
cover readable ZIP64 archives with data descriptors as well as the offset-zero
refusal. Changing the pin must recheck both cases
([ruling](rulings.md#zipfoundation-exact-pin)).

## Local processing

Processing uses local files only: no HealthKit request, account, upload or
telemetry. The source archive is never changed. The temporary XML is in a
private user-cache directory and removed when the scan finishes, fails or is
cancelled; stale crash leftovers are cleaned on a later scan. Only selected
running workouts reach the library. See [privacy](privacy.md#apple-health-export-import)
and [private-data handling](private-data.md).
Direct HealthKit is outside the project's signing policy; see
[the ruling](rulings.md#apple-health-export-archive-instead-of-direct-healthkit).
