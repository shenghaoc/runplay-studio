# RunPlay Studio - Import Formats

RunPlay Studio imports workout files locally. Imported data stays on the Mac.
The app does not upload files, create accounts, call analytics, or use AI APIs.

## Supported Formats

| Format | Status | Notes |
| --- | --- | --- |
| JSON | Full support | Native fixture format with route points, metadata, biometrics (heart rate, cadence, running power, and running dynamics), optional recorded laps, route normalization, and derived analysis. |
| GPX | Track support | Parses `trk/trkseg/trkpt` GPS trackpoints, time, elevation, heart rate and cadence extensions, and recorded speed. Speed is in m/s. It is read from a `speed` directly inside a `TrackPointExtension` element (Garmin v2, `<gpxtpx:speed>`), or else from a `speed` that is a direct child of `trkpt` (GPX 1.0). When the `gpx` root has `creator="Apple Health Export"`, it is also read from a `speed` directly inside the `extensions` of a `trkpt`. A `speed` anywhere else is ignored, because its unit is unknown. Each track segment remains disconnected; waypoints and routes are ignored. Standard GPX does **not** define device laps — `recordedLaps` stays empty and `<trkseg>` is never treated as a lap. At least one timestamp is required for elapsed/active pace analysis; partial missing timestamps are interpolated. |
| TCX | Track support | Parses one GPS-bearing activity's laps (including summary fields and `TriggerMethod`), tracks, trackpoints, distance, elevation, heart rate, cadence, and recorded speed. Speed is in m/s. It is read from a `Speed` directly inside the `TPX` element of a `Trackpoint` (Garmin ActivityExtension v2, `<ns3:TPX><ns3:Speed>`). Lap speed fields do not set a trackpoint speed. A `<Lap>` boundary alone does **not** create a route gap; multi-`<Track>` continuity is resolved deterministically. Files with multiple GPS activities are rejected as ambiguous. Partial missing timestamps are interpolated. |
| FIT | Common running activities | Decodes CRC-validated file-ID, record, event, lap, session, activity, device-info, field_description (206), and developer_data_id (207) messages in source order. Lap messages from the selected session become `RecordedLap` values with FIT `lap_trigger` mapping. Garmin's FIT SDK reads the file. Enhanced altitude/speed, timer-derived route gaps, native record power and running dynamics, and developer fields (running power and dynamics) are supported; see "FIT developer data" below. Lap messages never create route segments. A container with two or more session messages opens the multi-session review flow described below. Importing real device activity files landed in #143 — earlier releases rejected every genuine file at the header. |
| Apple Health export archive | Supported | Running workouts from `export.zip`, with route-less and HR support; use **Import Apple Health Export…**. See [the import guide](apple-health-import.md). |
| Direct HealthKit | Not planned | A provisioned HealthKit capability is outside this project's signing policy. See [the ruling](rulings.md#apple-health-export-archive-instead-of-direct-healthkit). |

## Workout size limits

Every format shares one set of product limits. `WorkoutImportResourceLimits`
defines them once. Each importer and `RouteQualityProcessor` apply them:

| Limit | Value | Applied to |
| --- | --- | --- |
| Route points per workout | 1,000,000 | Total `<trkpt>` in a GPX file; trackpoints in the selected TCX activity; decoded `routePoints` in a JSON file; route points in each resulting FIT session. Archive entries inherit their format importer's limit. |
| Source payload | 100 MB | Every activity file, read through a bounded reader that stops at one byte past the limit rather than trusting file metadata. Archive entries keep their own smaller ceilings (50 MB compressed, 100 MB uncompressed). |

Apple Health's `export.xml` is the one file exempt from the source-payload
limit, because a real export can exceed a gigabyte. The importer streams it
and does not read it whole. Instead, the importer bounds its memory and disk
use. The heart-rate index retains at most 2,000,000 readings. Extraction from
`export.zip` never writes past the size the archive declares for it. A
free-space check against that size runs before extraction. Each route GPX in
the archive still takes the 100 MB limit.

One million route points is approximately 278 hours of continuous one-second
recording. This is far more than any single run.

Behaviour when a limit is exceeded:

- The whole workout is rejected. RunPlay Studio never truncates or partially
  imports an oversized route. A silently shortened workout is worse than a
  refused one.
- GPX and TCX stop parsing at the first point past the limit, so an oversized
  route is never fully constructed.
- The error names the limit and states that the workout was not imported.
- In batch or archive import, only that candidate fails. The rest of the
  transaction is unaffected.
- Existing persisted workouts above the limit are never deleted or rewritten.
  They stay visible with their stored diagnostics and warnings.

The engine has a separate internal ceiling of 1,250,000 samples
(`RouteLimits.maxRouteInputSamples`). This ceiling is a safety margin
25% above the product limit. It is not a second product limit. The engine
boundary can never reject a route that the app accepts.

## Opening files from Finder

Besides the import commands, the app takes GPX, TCX, FIT, JSON and ZIP files
from **Open With** in Finder, from a drop on the window, and from a drop on the
Dock icon. The app is an alternate viewer for these types, so it never becomes
their default app by itself.

- All opened files share one queue. They are imported one at a time, in order.
  A file waits while the library loads, another operation runs, or a sheet,
  alert or file panel is open.
- A ZIP goes to the review that its contents call for: Apple Health for an
  export document in `apple_health_export/`, Strava for an `activities.csv`.
  Its file name does not matter. Any other ZIP is reported as an error.
- A file whose content is already in the library is skipped and reported.
  Every single-file import records the SHA-256 of the file for this check. A
  run without that hash, or whose stored source details are damaged, is not
  recognized, and its file is imported again. A run whose route cannot be read
  is still recognized. The **Import File…** command does
  not skip a file whose content is in the library.
- Several files that wait together end in one summary: how many were imported,
  and the names of files that were already in the library, closed without
  importing, not supported, or failed. A single file that was not imported ends
  in the same summary, unless its review has shown a report. VoiceOver speaks
  the summary once.

## Multi-session FIT import

A FIT file takes this path from every entry point. A user never has to know in advance
whether a `.fit` file holds one run or many.

### Direct versus review routing

| Session messages in the container | Behaviour |
| --- | --- |
| 0 (legacy sessionless file) | Direct single-workout import; no review sheet |
| 1 | Direct single-workout import; no review sheet |
| 2 or more | **Import FIT Sessions** review sheet |

GPX, TCX, and JSON never reach the FIT scanner. The scan runs off the main
actor and parses the container once. The review sheet holds only lightweight
session descriptors, never decoded FIT messages.

### Candidate statuses

| Status | Meaning | Selectable |
| --- | --- | --- |
| Ready | Attributable running session with GPS | Yes (default) |
| Already imported | A workout with this session identity exists | No |
| Unsupported sport | A known non-running FIT sport | No |
| No GPS route | No attributable record carries usable coordinates | No |
| Missing session boundaries | Start or end could not be resolved | No |
| Ambiguous session data | Time range materially overlaps another session | No |
| Exceeds resource limit | Container exceeds record/event/lap limits | No |
| Could not parse | The session failed during import | No |

Only **Ready** is selected by default. Every other session stays visible for
transparency. Each one shows a text explanation, not colour alone.

### Sport policy

`FITSportPolicy` is the single classifier that both scan and import use.
`FITSport` is the SDK's own `Sport` enum, so it holds every value of the
profile's `sport` enum. Two of them import as runs: `running` and
`wheelchair_push_run`. A push run is Ready with no warning. Its sport reads
"Wheelchair push run", and it is stored as a run. A missing sport, or a value
outside the profile, is treated as running and carries an explicit warning.
Every other profile sport — **including walking, hiking, and
`wheelchair_push_walk`** — is unsupported. This difference from
`StravaActivityTypePolicy` is intentional. Its walk/hike acceptance applies to
Strava bulk-export metadata rows, not to FIT session messages.

### Boundary and overlap policy

- Start prefers a valid `start_time`, then a valid end timestamp minus a valid
  `total_elapsed_time`.
- End uses the first of these that applies:
  1. The session's own `timestamp`, when it is strictly after the start.
  2. `start_time + total_elapsed_time`, when the declared end is missing or
     degenerate. Some real devices write
     `session.timestamp == session.start_time` and carry the duration only in
     `total_elapsed_time`. Taken literally, such a session collapses to a
     single-point window.
  3. The **next session in FIT source order** (not time-sorted), when that
     next session's resolved start is ≥ this session's start. This is a
     bounded exclusive fallback.
- A session with no reliable start is not importable. A session with no
  reliable end and no next boundary is also not importable. In a
  multi-session container, the first or last record of the whole file is never
  used as a silent fallback.
- Session start is inclusive. A session end is inclusive **unless** a later
  session starts on that exact timestamp. In that case the boundary sample
  belongs to the **later** session. Thus one record never contributes to two
  workouts.
- Materially overlapping ranges mark every affected session ambiguous. Records
  inside an overlap are not assigned by guesswork, and the sessions are not
  selected by default. Lap index metadata never resolves time-range overlap.
- The GPS-bearing-session containment check uses the derived end, never the
  literal `timestamp`. Thus a degenerate session whose first GPS fix arrives
  after its start is still selected. It does not silently fall back to the
  whole-file route.

### Record, event, and lap attribution

- In multi-session mode, records, timer events, and laps without a usable
  timestamp are excluded. They are never guessed into a session.
- Timer events remain authoritative for pause/resume route segmentation and
  are scoped per session. An event in one session never splits the route of
  another session. A session boundary is not treated as a pause.
- Laps are associated by `first_lap_index` + `number_of_laps` using the lower
  12 bits of `message_index`. The fallback is the lap timestamp range. If both
  fail, the lap is not associated. Conflicting index claims are dropped for
  every claimant. A lap array index is claimed at most once across the whole
  container.
- A lap's end prefers its `timestamp` when that is strictly after the lap's
  `start_time`. Otherwise it uses `start_time + total_elapsed_time`. The
  degenerate device shape described for sessions also writes lap end
  timestamps at or before the lap's own start. A missing end still falls back
  to the next lap's start, then to the session/route end.
- If a session declares laps, its malformed laps are retained provisionally
  so `RecordedLapAnalyzer` can diagnose them. One malformed lap does not
  reject an otherwise valid session.
- Source elapsed/timer warnings compare each workout only against its own
  session totals. They never compare against file-wide totals or a sibling
  session.

### Complexity

Session preparation is `O(s log s)`. After preparation, record, event, and lap
attribution are each `O(n + s)`. They rise to `O(n log n)` only when the
container's source order is not chronological. One source-order pass fills
the buckets for every session, so no `records × sessions` scan exists. The
container is parsed at most once per phase. Each selected session is decoded
from that one `FITDecodedFile`, not by re-reading the binary.

### Transaction semantics

Selected sessions are parsed individually and staged. A per-session failure
does not prevent valid siblings from being staged. All staged workouts commit
together in one save. Zero staged workouts roll back. A commit
failure imports none of them, and the report says so. A staged session whose
commit failed is reported as **Not saved**, never as imported. After a
successful commit, the app selects the newest imported session by start date.
FIT source order is the deterministic tie breaker.

### Identity and duplicates

Multi-session imports record `WorkoutImportProvider.fitMultiSessionFile` and an
optional `sourceContainerSHA256`. That value is the lowercase hex SHA-256 of
the whole original container. `providerActivityID` is `fit-session-v1:<digest>`
over these values: the container hash, source ordinal, raw start and end
timestamps, sport, sub-sport, first lap index, and lap count. It contains no
locale-formatted dates, absolute paths, or account identifiers. Session
`message_index` is not part of the identity, because the decoder does not
parse it on session messages. Adding it later requires a `fit-session-v*`
version bump.

An exact duplicate requires provider `.fitMultiSessionFile` **and** a matching
`providerActivityID`. A shared container hash alone never marks siblings
duplicate. `contentSHA256` stays `nil` for these workouts, so sibling sessions
cannot look identical. Renaming the file does not change identity. Editing the
container produces new identities. RunPlay Studio does not silently merge a
modified file with previous imports.

### Resource limits and cancellation

`FITMultiSessionImportPolicy` centralises the limits: the existing 100 MB FIT
container ceiling, at most 256 scanned sessions, at most 100 selected sessions
per transaction, and record/event/lap ceilings. Only local `file:` URLs are
read — never HTTP, remote schemes, string paths, or directories.
Security-scoped access is held for the whole scan → review → import lifetime
and released on dismissal.

Cancellation is checked at these points: before the file read, during parsing,
during attribution, between candidate imports, before staging, and before
commit. Cancellation rolls staging back and returns a structured cancelled
report, not a parse error. If you cancel during the import, the sheet stays
open on that report until dismissed. The report is titled **Import Cancelled**
and says that nothing was saved and the library was left unchanged. The Strava
archive and Apple Health sheets share this lifecycle. The Strava archive
report is also titled **Import Cancelled**, and the Apple Health report is
headed **Import cancelled**. If you cancel the review before an import starts,
nothing is staged, so the sheet closes.

### Accessibility

The review sheet wires default and cancel key actions, with the same idiom as
the Strava archive sheet. It has VoiceOver labels and values for every row and
control, and a live selected count. It shows status as text, not colour alone.
It participates in the existing modal command-blocking architecture. Thus
background replay, delete, and import commands stay inert while it is visible.

**Verification note:** The packaged app was checked with Return-to-import
and Escape-to-cancel. Its accessibility tree exposes the summary, every row's
name/sport/timing/counts/status, selection state, and every actionable control.

### Known limitation: nested batch review

A Strava bulk-export archive entry that contains several running sessions
stays fail-safe. Archive activity entries continue to use
`WorkoutImporterFactory.importWorkout(from: WorkoutImportInput)`. This call
rejects an ambiguous multi-session container, and the archive report lists
that entry. Nested batch review inside archive import is out of scope.

## Current Limitations

- Import is file-based and local-only.
- FIT support targets common running activity files, not the full FIT profile. Field numbers, scales and the `sport` enum come from Garmin's FIT SDK (21.223.0).
- A FIT file that uses compressed-timestamp record headers is refused. Garmin's Swift SDK does not read them (`Decoder.decodeCompressedTimestampDataMessage` always throws).
- A developer value whose `field_description` comes after the definition message that declares the field is skipped, because the SDK binds the field to the description known when it reads that definition. The import report does not count it, because the SDK drops it first.
- FIT developer fields are decoded (see "FIT developer data"). Developer fields are not accumulated, and course/workout files remain unsupported.
- All formats use route-derived clocks. Elapsed is final timestamp minus initial timestamp. When timestamps do not span, elapsed falls back to a normalized per-point elapsed series. Active sums positive adjacent deltas within a continuous route segment. The fallback treats all elapsed time as active, because it cannot infer pauses. Paused is elapsed minus active. Moving time is not estimated.
- Every format passes through the same local, UI-independent
  `RouteQualityProcessor`. It validates fields and removes only strongly
  supported isolated coordinate teleports. It adds a segment boundary for a
  supported coherent relocation. It normalizes distance, builds one corrected
  elevation profile, and retains non-fatal diagnostics and warnings. It does
  not call a map-matching, routing, elevation, geocoding, cloud, or AI service.
- Explicit source track and timer boundaries remain authoritative. An inferred
  boundary requires a geographic relocation, speed/interval evidence, and a
  coherent following cluster. Long-interval evidence must also be at least
  three times the resumed sampling cadence, so a uniformly sparse route does
  not become a false gap. A long timestamp interval alone never creates a
  segment. No distance, derived speed/pace, smoothing, elevation delta,
  interpolation, or map geometry crosses an explicit or inferred boundary.
- Distance precedence is deliberate. GPX derives distance from retained
  coordinates. TCX and JSON preserve a supplied series that is complete,
  finite, non-negative, and monotonic. Otherwise they use retained coordinate
  geometry. FIT makes that supplied-versus-derived decision per segment.
  Preserved device distance is rebased at compact segment boundaries and never
  decreases. The source and per-segment provenance are stored for deterministic
  re-derivation and diagnostics.
- Source speed is optional evidence, never the sole coordinate-outlier test.
  Speed that is non-finite, negative, implausible, or grossly inconsistent with
  geometry is ignored. Valid normalized distance and time can then derive
  speed and pace. A recorded zero is also treated as missing when normalized
  movement exceeds 1 m/s. Conversely, a positive source speed above 1 m/s is
  treated as stale when normalized geometry is stationary. Legitimate
  stationary and sprint values remain supported.
- `RoutePoint.altitudeMeters` remains finite source altitude. Corrected
  presentation and analysis use an aligned `ElevationProfile`. The profile
  rejects a locally unsupported interior spike or one-sided endpoint spike. It
  also rejects an extreme, tightly bounded two-sample interior excursion.
  Rejection uses travelled normalized distance, so a switchback is not
  mistaken for a short spike. The profile smooths with a 15 m distance radius
  and preserves missing spans and segment boundaries. It calculates gain/loss
  with a 3 m trend-reversal deadband. Missing or sparse altitude is not
  converted to a fake zero-elevation route.
- FIT timer start/stop events separate route segments and add no geographic distance across a pause. Supplied FIT distance is rebased per complete segment. Segments with missing or invalid distance use their coordinates instead. Route-point elapsed timestamps remain elapsed time.
- FIT selected-session elapsed/timer totals validate the route-derived clocks but never blindly replace them. Material mismatches (more than five seconds or two percent) produce import warnings.
- FIT and TCX **recorded laps** are kept separate from calculated kilometre splits. Canonical lap metrics are always route-derived. Source-reported lap totals are retained for validation. Material aggregated mismatches produce diagnostics or a non-fatal warning, not one banner per minor difference.
- Malformed optional FIT/TCX lap messages or JSON recorded-lap elements do not invalidate an otherwise usable route. They are skipped with aggregated diagnostics. Decoded lap metrics are revalidated as finite, non-negative, and within the shared HR/cadence ranges.
- JSON route points carry `powerWatts`, `groundContactTimeMilliseconds`, `verticalOscillationMillimeters`, `verticalRatioPercent`, `stanceTimeBalancePercent`, and `stepLengthMeters` under the same keys that `RoutePoint` encodes. Thus an exported or persisted workout re-imports with power and dynamics intact. Import drops a value from its point when the value is outside the shared `MetricValidation` range for its metric (for example negative power, or power above 5,000 W). Other fields on the point and other points are unaffected, and no import warning is raised. JSON has no NaN or infinity literal, so a non-representable number rejects the file, as it does for heart rate. Heart rate and cadence are unchanged: they are retained as supplied, and each consumer filters them by range.
- TCX seamless manual/auto laps remain in one route segment. Multiple tracks use `TCXRouteContinuityResolver` (time/distance thresholds). Thus genuine pauses stay gaps, and continuous tracks do not invent a pause.
- TCX `TriggerMethod` values map to documented triggers (`Manual`, `Distance`, `Time`, `Location`). Unknown text is retained as unknown, not guessed. FIT `lap_trigger` maps official profile codes; unknown codes keep the raw value.
- FIT parsing checks cancellation every 1,000 decoded messages. It limits a file to 100 MB, 256 definition messages, 64 developer fields per definition, 256 retained field_description messages, 2,000,000 retained developer field values, and 1,000,000 decoded messages. The 100 MB ceiling and the 1,000,000 route-point limit are the shared values in `WorkoutImportResourceLimits`. The per-session route-point limit is enforced explicitly, not inferred from the decoded-message ceiling.
- FIT signed coordinate decoding uses bit-pattern semantics for western and
  southern hemisphere coordinates.
- Quality diagnostics count invalid coordinates, discarded isolated coordinate
  points, inferred route gaps, discarded altitude samples, and invalid source
  speeds. Importers exclude invalid coordinates before timestamp resolution.
  They pass the counts into the shared processor, so those diagnostics are not
  lost. Retained warnings describe only meaningful recovery events. Ordinary
  elevation smoothing is silent, and successful recovery is not a blocking
  import error.
- Imports normalize a route, analyse it from one shared
  `WorkoutAnalysisContext`, and atomically persist the result. Stored snapshots
  are current-format only; loading does not renormalize, reanalyze, or rewrite
  them. Identity, metadata, source, retained point IDs, library order, and
  selection remain stable.
- Route-quality stages use bounded sorting, linear timestamp-run resolution,
  default-policy bounded neighbourhood checks, linear scans, and rolling
  distance windows. Distance-stepped derived consumers use a fixed evaluation
  budget. Long interactive imports and derived-analysis loops check
  cooperative cancellation. `CancellationError` propagates without becoming a
  parsing error. Analysis is assigned atomically, and persistence does not
  begin after cancellation.
- Malformed or unsupported files should fail with an import error instead of
  partial cloud recovery or background retry.
- Imported workouts are stored locally in the app's `Application Support/RunPlayStudio/` directory and persist across app relaunches. Normalization changes only the local snapshot in RunPlay Studio. The original imported file is not modified.

## Fixtures

- `RunPlayStudio/Resources/sample_run.json`
- `RunPlayStudio/Resources/fixtures/realistic_5k_run.gpx`
- `RunPlayStudio/Resources/fixtures/sample-run.tcx`

Synthetic fixtures must not include private real workout data or personally
identifying routes.


## Strava Bulk Export Archives

RunPlay Studio can import **running activities** from a **local** Strava bulk-export
ZIP. There is **no** Strava login, OAuth, API call, or network access.

### How to get a Strava export

1. In Strava (web): **Settings → My Account → Download or Delete Your Account**.
2. Request a download of your archive and wait for Strava’s email.
3. Save the `.zip` on your Mac.
4. In RunPlay Studio, choose **Import Strava Archive…** and select the ZIP.

### What is imported

| Item | Support |
| --- | --- |
| `.fit`, `.gpx`, `.tcx` activity files | Yes |
| `.fit.gz`, `.gpx.gz`, `.tcx.gz` (one GZIP layer) | Yes |
| Running / trail / virtual run (GPS required) | Yes (default selected) |
| Walk / hike with GPS | Yes when the route importer accepts them |
| Cycling, swim, ski, and other sports | Skipped (reported) |
| Photos, media, social, profile data | Ignored |
| Nested ZIP / password-protected entries | Rejected / skipped |
| Indoor treadmill without GPS | Not imported |

### Duplicate and conflict policy

- **Exact duplicate:** same provider activity ID **or** same content SHA-256 → skipped, not selected by default.
- **Provider conflict:** same activity ID, different content hash → not imported. To replace the existing workout, delete it first.
- Re-importing the same archive adds **zero** new workouts when sources are unchanged.

### Security and limits

- The archive is **not** fully extracted to a temporary folder.
- Paths are validated (no traversal, absolute paths, or special file types).
- Finite limits apply to archive size, entry count, compression ratio, and concurrency.
- Processing is local-only. Staged runs are saved in the library store but not listed until the commit. They are deleted on cancel or failure, or at the next launch after an interruption.

### Completion report

After import, the report gives counts for imported workouts, duplicates,
unsupported sports/formats, no-GPS entries, parse failures, unsafe entries,
and provider conflicts.

## FIT reference implementations

To settle a question about the FIT protocol (field layouts, base types,
enums, scale/offset semantics), derive the answer from the official Garmin
SDKs. The bindings in this codebase resemble these SDKs. Use them in this
order of authority, and quote the specific file and line:

1. <https://github.com/garmin/fit-cpp-sdk> — official C++ SDK, the reference
   implementation.
2. <https://github.com/garmin/fit-c-sdk> — official C SDK.
3. <https://github.com/garmin/fit-swift-sdk> — official Swift SDK, which
   `RunPlayCore` uses to decode FIT files.

Their generated `Profile` sources are the authority for message field
layouts and enums. A third-party port is not the authority, and a trimmed
table copied from another binding is not the authority.

Do **not** settle FIT questions from the Python or Java bindings. Whether a
binding applies scale/offset to developer fields is that binding's own
choice, not the protocol's. Those two bindings diverge from the SDKs above on
exactly that point. They may be cited as corroboration, never as authority.

If the C++ and Swift SDKs disagree, report the disagreement and the code that
shows it, instead of silently picking one. Record which one this repo follows
and why, and make the contested case observable at runtime. Worked example:
`FITDeveloperFieldResolver.physicalValue(of:description:)` and the
[FIT developer data](#fit-developer-data) section below.

## FIT developer data

FIT developer data fields let a device or Connect IQ application attach custom
metrics to record messages. RunPlay Studio decodes them as follows.

### Decoding

- `field_description` (206) and `developer_data_id` (207) messages are parsed
  with their official profile field layouts. Garmin's SDK decodes each
  record developer value with the description known when it read the
  record's definition message, and the importer keeps its raw number. The
  FIT protocol requires a description before the definition message that
  uses it, so a field whose description comes after that definition is
  skipped. The SDK drops such a value before the importer
  sees it, so the import report does not count it.
- A field described again (same developer data index and field number)
  follows the SDK: each value is decoded and scaled with the description
  bound when its record definition was read, and the field's name, units
  and statistics come from the latest description.
- Values convert with the FIT protocol formula
  `physical = raw / scale - offset` (defaults scale 1, offset 0). Base-type
  invalid sentinels (0xFF…, 0x7FFF for signed, NaN for floats, 0 for z-types)
  are treated as missing, never as real values.
- **The sign is unanimous** across the official Garmin SDKs: offset is
  subtracted, and no binding adds it. C++ SDK `src/fit_field_base.cpp:440`:
  `return float64Value / GetScale(subFieldIndex) - GetOffset(subFieldIndex);`
  (inverse encode at `:974`: `(value + GetOffset(...)) * GetScale(...)`).
  Swift SDK `Sources/FITSwiftSDK/FieldBase.swift:99`:
  `value = Float64(fitValue: value) / scale - offset`. This matches the
  convention that the importer already applies to profile fields.
  `FITParser.scaledAltitudeToMeters` is `(raw / 5.0) - 500.0` for the
  profile's altitude scale 5 / offset 500. No official binding implements the
  rejected alternative, `raw / scale + offset`. It would decode a
  non-zero-offset field wrong by exactly `2 × offset`.
- **The SDKs disagree on whether developer fields are scaled at all.** This
  document reports that disagreement and does not resolve it:
  - The **C++ SDK declines**. `src/fit_developer_field.cpp:100-110` hard-codes
    `DeveloperField::GetScale()` to `1.0` and `GetOffset()` to `0`. The code
    comment there reads
    "Developer fields do not currently support scale/offset". Developer
    values are returned raw.
  - The **Swift SDK applies**. `Sources/FITSwiftSDK/DeveloperField.swift:54-60`
    returns `fieldDescriptionMesg?.getScale() ?? 1` and `...getOffset() ?? 0`,
    and feeds the description's values into the subtraction above.
  - The **C SDK abstains**: it decodes no developer fields at all.

  This importer applies the conversion. It matches the Swift SDK, the binding
  closest to RunPlayCore's decoding. Because the choice is contested, it is
  not allowed to be silent: see the diagnostic below.
  `testDeveloperFieldOffsetIsSubtractedNotAdded` pins this behaviour.
- A non-default developer scale or offset is rare. Nearly every field ships
  scale 1 / offset 0. Only a non-default value makes the sign or the
  apply/don't-apply choice observable. Thus any developer field that declares
  scale ≠ 1 or offset ≠ 0 is flagged in the workout's developer-field notes.
  The first real file that carries one then makes the assumption visible and
  does not quietly decode wrong.
- The `field_description` (206) and `developer_data_id` (207) field layouts
  and the `fit_base_unit` enum are verified against the official C++ and
  Swift SDK Profile sources (Profile 21.214.0). `fit_base_unit` is
  `other = 0`, `kilogram = 1`, `pound = 2`, `invalid = 0xFFFF`.
- Units come from the description's `units` string when it is populated.
  Otherwise the `fit_base_unit_id` resolves through the verified enum
  (`1` → `kg`, `2` → `lb`). `other = 0` names no unit and resolves to nothing.
  An id outside the enum is retained raw (`fit_base_unit:<id>`), so a future
  profile addition stays visible and is not silently dropped.

### Recognition

Recognition is **name-based**. The application identity is retained as
provenance (tiebreak, not gate). Thus an unrecognized application whose field
names are sane is still recognized. Names are matched case-insensitively
after trimming and collapsing all whitespace. Recognized names cover
Stryd, Garmin Connect IQ running power, and Garmin/COROS-style running
dynamics: `power`, `form power`, `leg spring stiffness`, `ground time` /
`ground contact time` / `stance time`, `vertical oscillation`,
`vertical ratio`, `stance time balance`, and `step length` (common
spellings and `lss`/`gct` abbreviations included). Power, ground contact
time, vertical oscillation, vertical ratio, stance time balance, and
step length map onto route-point fields. Form power and leg spring
stiffness are recognized but have no per-point home. Native record power
(field 7) is also decoded. When a developer field and the native field both
supply power for the same point, the developer field wins, and the conflict
is reported.

The registry remains **unverified against real vendor developer-field
data**. Neither real file available to date carries developer fields, so
every recognized spelling comes from vendor documentation, not from a
decoded device file. Verification needs a real Stryd or Connect IQ file whose
fields land on the correct route-point metrics, with values that match the
vendor's own app. A miss is not silent, because the field is still retained
with its raw identity, name, and statistics.

### Native running dynamics

Garmin watches write running dynamics as **native record fields**, not
developer fields. This is the common case for running dynamics data in the
wild. Record fields 39 (vertical oscillation, scale 10, mm), 41 (stance
time, scale 10, ms), 83 (vertical ratio, scale 100, percent), 84 (stance
time balance, scale 100, percent), and 85 (step length, scale 10, mm)
decode onto the same route-point fields that the developer path populates.
Field 40 (stance time percent) has no route-point home and is not mapped
further. Scales and units are confirmed against the official Garmin SDK
Profile (21.214.0). The Profile agrees across its C++, Swift, and
Objective-C bindings (`src/fit_profile.cpp:1079-1081,1111-1113` in the
C++ SDK, `RecordMesg.swift:1158-1160,1190-1192` in the Swift SDK). The
invalid sentinel `0xFFFF` decodes as absent. Precedence mirrors native
power: a recognized developer value wins per metric. The native field fills
only what the developer path left absent on that point. The persisted summary
distinguishes the origins (`dynamicsSourceIsNativeRecordField`,
`powerSourceIsNativeRecordField`). Thus a native-only file, the most common
hardware, reports the watch itself as its source.

The Power & Running Dynamics panel appears only when the workout has power
data or a developer-field summary. It lists only the metrics present, with no
zeroed row. Its provenance line names the power origin and the dynamics
origin independently, for example "Power from the watch's native power field."
and "Running dynamics from the watch's native record fields." A developer power
origin names the developer data index, and the application id when known. A
developer dynamics origin never names an application id. It names the developer
data index only when the power source has one. Otherwise it reads "Running
dynamics from developer data."

### Retention and diagnostics

- Unrecognised fields are **not** dropped and **not** persisted per point.
  For each field, the snapshot retains the developer application identity,
  field name, unit, base type, scale/offset, sample count, route-point
  coverage, and minimum/maximum/mean. This is enough to answer "what is my
  watch recording that RunPlay Studio does not understand?" The snapshot
  retains at most 16 fields; a truncation note counts further fields. The
  source file remains the record. To get anything richer, reimport it.
- Diagnostics notes report values skipped for missing field descriptions,
  invalid sentinels, multi-source power conflicts, parser retention-limit
  drops, and fields that declare accumulation. Fields that declare
  accumulation are decoded as instantaneous samples. Accumulation math is out
  of scope and stated as such.
- `developerFieldSummary` is absent only when the report has no retained data,
  no diagnostics, and no native power or running-dynamics provenance.
  Native-origin flags alone can make it non-empty; reimporting the original
  file adds retained data when present.

## Elevation correction on import

With a DEM tile folder chosen and **Correct new imports** on (Settings →
Elevation), every import path corrects the workout's elevation. This applies
to the file picker, Strava archive, and multi-session FIT. The
correction runs after parsing and analysis and before the workout is saved.
The correction never fails an import. A missing or unreadable tile keeps the
recorded altitude for the points it would cover. If a correction cannot
finish, the workout is saved as imported for a later library pass. See
[dem-tiles.md](dem-tiles.md).

**Barometric evidence.** When the source declares an onboard barometric
altimeter, recorded altitude is kept, and DEM elevation fills only missing
points. Only FIT carries that evidence: a `device_info` message whose
`source_type` (field 25) is `local` (5) and whose `device_type` (field 1, read
through the `local_device_type` subfield) is `barometer` (4). Garmin's C++ and
Swift SDKs agree on every value; the citations are in
`FITAltitudeSensorEvidence`. Device type 4 from an ANT+, Bluetooth, Wi-Fi, or
absent source is not evidence. GPX, TCX, JSON, and FIT files without that
record read as "sensor unknown". Their recorded altitude is replaced wherever
a tile covers the route, and the workout's elevation note says so plainly.

## Recorded UTC offset

Apple Health export timestamps retain their explicit `±hhmm` start offset,
and Trends uses that recorded local date. Other text formats that carry an
explicit zone designator record it on
`WorkoutMetadata.recordedUTCOffsetSeconds`:

- GPX and TCX capture the literal offset of the first timestamp
  text/attribute that both parses as an instant and carries a designator
  (`Z` is `0`, `+09:00` is `32_400`).
- The JSON importer retains either an explicit metadata value or the first
  route-point timestamp designator.

A designator is read only after the `T` time separator. Thus a date-only or
otherwise unparseable timestamp contributes nothing and does not offer its
date separator as a sign. FIT logs UTC instants only and records no offset.
Calendar features (Trends bucketing) use the recorded local date. Workouts
without a recorded offset fall back to the system zone.

## Workout size and payload limits

`WorkoutImportResourceLimits` defines the product limits once. Every importer
and the `RouteQualityProcessor` preflight read them from there:

| Limit | Constant | Value |
| --- | --- | --- |
| Route points per resulting workout | `maxRoutePointCount` | 1,000,000 |
| Source payload | `maxSourceFileBytes` | 100 MiB (`100 * 1024 * 1024`) |

Raising the product limit requires raising
`RouteLimits.maxRouteInputSamples` to preserve the margin described in
[Workout size limits](#workout-size-limits). A parity test enforces the
relationship. Do not add a second copy of either number to an importer.

Each route GPX linked from an Apple Health export also obeys the per-workout
point limit. [The Apple Health import guide](apple-health-import.md#limits-and-refusals)
describes the archive, memory, and free-space restrictions.
