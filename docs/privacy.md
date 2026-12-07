# RunPlay Studio — Privacy Policy

## Local Workout Processing

RunPlay Studio processes all workout data locally on your Mac. No workout files,
analysis results, or personal fitness data are transmitted to any external
server, service, or API.

## Data Storage

Imported workouts are stored locally in the app's
`Application Support/RunPlayStudio/` directory as complete normalized snapshots.
The original imported file is never modified. Deleting a workout in the app
removes only RunPlay Studio's stored copy — the original file remains wherever
you kept it.

No external database, cloud storage, or sync service is used. All data stays on
your filesystem under your control.

## Application session state

The app stores a small local JSON session snapshot at
`Application Support/RunPlayStudio/session.json` to continue the desktop
workspace after relaunch. It contains logical UI context such as destination,
query/filter values, smart-collection context, heatmap filters, comparison IDs and alignment mode (never DTW paths),
paused replay scalars, tab/map presentation, and sidebar visibility. It does
not contain route points, map images, generated heatmap cells, query result
IDs, table selections, timer/playing state, sheets, alerts, or editor content.

The snapshot is bounded, versioned, written atomically by an actor, and repaired
or discarded when malformed or no longer compatible with the loaded local
library. No session data is uploaded or synchronized, and native macOS window
frame restoration remains owned by the operating system.

## MapKit / Apple Maps

The app uses a SwiftUI MapKit view with flat 2D and realistic-elevation 3D
presentations on the same map. MapKit loads map tiles and context from Apple
map services over the network. **Map loading is the one network activity in the
app** — it is handled entirely by Apple's MapKit framework and is subject to
Apple's privacy policies. Requests cover the map region derived from your route
coordinates, so the general area of your route is visible to Apple Maps. No
workout file data, metrics, heart rate, or account information is included in
map requests.

## Video export (MP4)

Route-replay and comparison-replay video export is offline and local-only. Frames
are rendered with Core Graphics into an AVFoundation H.264 MP4 and written only
to the destination you choose. The exporter does not upload workouts, attach GPS
coordinates as hidden MP4 metadata, or include library UUIDs, device serials, or
absolute paths. One MapKit snapshot may load basemap tiles under the MapKit
policy above; the finished video visually shows the route region just as
map-inclusive PNG export does and should be shared deliberately. Like the
map-inclusive card's footer, every frame and the poster credit the map imagery
to Apple Maps. Comparison videos show two route regions and may reveal more
location history than a single-run export.

## Tags and smart collections

Tags, tag assignments, and smart collections are local organisation metadata in
`manifest.json`. They never leave the device, are not uploaded, and are not
included in existing CSV/JSON/PNG/MP4 exports. Smart collections store query
criteria only (not result workout IDs). Bundled demos cannot receive persistent
tags.

## All Runs search index

All Runs search builds an **in-memory** document per workout from lightweight
metadata (display name, notes, activity type, device, source, import provider,
original filename basename, and stable date tokens). Search does not scan route
coordinates, raw FIT messages, export history, or absolute local paths.
Documents are not written as a second full-text database on disk. Favourites and
editable name/notes remain local Application Support data only.

## Personal Heatmap

The Personal Heatmap workspace aggregates route coverage **locally** across the
workout library currently loaded in the app. Aggregation never uploads route
data, does not call geocoding or third-party heatmap services, and does not
persist a separate heatmap database. Results live in an in-memory cache for the
session and are recomputed when the library or filters change. All Runs search
and filters do not change which workouts heatmap aggregates.

Apple Maps may still load basemap tiles for the heatmap’s geographic bounds under
the MapKit policy above. Workout-cell counts and intensity are computed only on
device from distinct-workout cell traversal, not from raw GPS sample density.

## No Cloud

There is no cloud sync, cloud storage, or cloud processing. All workout files
and analysis results remain on your local Mac.

## Release packaging and notarization

Demo and release **application bundles** contain only application code and
approved synthetic demo resources from the SwiftPM resource bundle. User workout
libraries (`Application Support/RunPlayStudio/`), `session.json`, imported
snapshots, and personal exports are **never** part of packaging inputs or
artifacts. Packaging verification fails if library-like or secret files appear
in the bundle.

Releases are unsigned or ad-hoc signed; Developer ID signing and notarization
are not planned ([ruling](rulings.md#release-signing)). When a binary is **code-signed**, cryptographic signature
metadata is processed by Apple tooling on the build machine. If the release
scripts' unused Developer ID path **notarizes** a binary, the app archive is uploaded to Apple for automated malware
scanning via `notarytool`. That upload is the application binary and its bundled
resources — **not** the user's workout library. Notarization is not product
telemetry, analytics, or cloud sync of fitness data.

Unsigned demo artifacts are for evaluation only and are not notarized.

## No Analytics

RunPlay Studio does not collect usage analytics, event tracking, or behavioral
data of any kind.

## No Telemetry

RunPlay Studio does not phone home, send crash reports automatically, or
transmit any diagnostic data.

## No Account

There is no sign-up, login, user account, or authentication system. The app
works entirely without identity.

## No AI API

RunPlay Studio does not connect to OpenAI, Anthropic, Google Gemini, or any
other AI service. All workout analysis is performed locally using Apple
frameworks.

## Exports

All exports (JSON, CSV, PNG) are generated and saved locally via the macOS save
panel. No export data is uploaded to a RunPlay Studio service or cloud backend.

### PNG summary card

- Output is an exact **1200×1600** pixel PNG with deterministic Light or Dark
  appearance (not ambient system appearance at render time).
- Metrics-only cards use only local analysis. No Screen Recording permission.
- Map-inclusive cards request **Apple Maps** basemap imagery through MapKit for
  the planned route region. Workout files, provider IDs, archive paths, and
  precise home-address text are not embedded; the PNG does not include GPS/EXIF
  location metadata. The privacy footer states that map imagery is provided
  through Apple Maps when a map was included.
- Do not claim that no network operation occurred when map imagery was requested.

## Private Workout Files

For manual testing or dogfooding with real workout data, keep private files in
gitignored local paths (`local-workouts/` or `private-workouts/`). Never commit
real workout data, screenshots of private routes, or exports derived from
personal activity files. See `docs/private-data.md` for the full policy.

## Direct HealthKit

Direct HealthKit is not planned under this project's signing policy. Apple
Health export archives use the local file import path below; see
[the ruling](rulings.md#apple-health-export-archive-instead-of-direct-healthkit).


## Watch-folder import

Watch folders are **opt-in** and stay entirely local. The app never scans a
folder you have not chosen, and removing a folder stops all access immediately.

`Application Support/RunPlayStudio/watch-folders.json` stores, per folder: the
folder's display name, an opaque **security-scoped bookmark** (the system's own
serialized access grant — it can name the folder path and is never uploaded or
included in exports), an optional default tag name, and the paused flag. It also
stores a per-folder ledger of already-processed files: the **SHA-256 content
hash**, the **filename**, the outcome (imported / skipped duplicate / failed /
awaiting review), and the timestamp. The recent-imports list shown in the app is
in-memory only and is never persisted.

Watched files are read with the same bounded, on-device import pipeline as the
file picker — nothing is uploaded, no network access is involved, and the
watched folder's original files are never modified or moved. Deleting a workout
removes the library copy, not the watched source file. Ledger hashes exist only
so the same content is never imported twice; they are not a copy of your workout
data and cannot reconstruct it.

## DEM elevation tiles

DEM correction is **opt-in**: nothing happens until you choose a tile folder in
Settings → Elevation. RunPlay Studio never downloads tiles; you fetch them with
your own tools, and the app only reads the folder you chose.

`Application Support/RunPlayStudio/dem-tiles.json` stores the folder's display
name, an opaque **security-scoped bookmark** (it can name the folder path; it is
never uploaded or exported), the zoom levels found, the zoom and tile size in
use, a minted folder identifier, and the "Correct new imports" flag. Tiles are
read from disk and decoded in memory; decoded heights live in a bounded
in-memory cache and are never written anywhere.

A corrected workout stores the sampled terrain heights beside its recorded
altitude and a correction record: counts of points and tiles, the zoom, the
first few missing or unreadable tile coordinates, and the folder identifier —
never a path. The JSON export includes the counts, zoom, and tile size but not
the folder identifier. Removing the folder in Settings stops all access at once;
corrections already made stay until a run is corrected again or set back to
recorded elevation.

## Strava bulk-export import

Archive import reads a user-selected ZIP entirely on-device. The app does not
contact Strava, does not require an account, and does not upload the archive.
Import provenance stores provider activity IDs and content hashes only — never
absolute archive paths, email addresses, or profile identifiers. Photos and
social data inside the export are ignored.


## Multi-session FIT import

A `.fit` container is read from a user-selected **local** file only; HTTP and
other remote schemes, arbitrary string paths, and directories are rejected
before any read. Security-scoped access is held for the scan → review → import
lifetime and released when the sheet is dismissed. Nothing is uploaded and no
account is required.

Stored provenance for an extracted session is a SHA-256 container digest and a
`fit-session-v1:` identity digest derived from container hash, source ordinal,
raw FIT timestamps, sport, sub-sport, and lap metadata. It contains no absolute
path, no filename-derived identity, no locale-formatted date, and no account or
device serial. User-visible session names use the file's base name plus a
fixed-locale date or an ordinal — never a fingerprint, UUID, or raw FIT field.

## Apple Health export import

The separate Apple Health command reads a ZIP you choose on this Mac. It does
not contact Apple Health, request HealthKit permissions, use an account, or
upload any content. The original archive is not modified.

The whole `export.xml` is temporarily extracted to
`~/Library/Caches/RunPlayStudio/AppleHealthExtractions/` (directory mode `0700`,
file mode `0600`) and stream-parsed. The document is not loaded wholesale into
memory. Extraction is bounded by its declared uncompressed size and checked
against available space. The temporary XML is removed on success, failure or
cancellation. A crash may leave a file; a later scan removes owned extraction
files older than one hour. The app does not extract the whole ZIP.

Parsing examines workout activity identifiers, date windows and offsets,
workout statistics, route file references and top-level heart-rate sample
windows/values. The parser sees all workout types, but candidates retain only
running workouts. Non-running workouts are excluded, counted by activity
identifier and not stored in the library. Other record types, nested non-HR
records, profile/device/source metadata, clinical records, sleep, nutrition,
photos and free text are not mapped into imported workouts. Unsupported nested
non-HR records are counted by type identifier only. Nested HR is not consumed
by the current parser. Transient parser metadata is not persisted.

A bounded in-memory HR index may temporarily contain readings outside runs;
its second pass, if needed, filters to workout windows. It is released after
the scan. Only HR overlapping a selected running workout's window is retained
in that workout. Import reads the GPX explicitly referenced by that selected
run, including its coordinates, timestamps, elevation and supported HR/cadence
extensions. Unreferenced GPX entries are not imported. A time-mismatched route
is discarded from the imported workout while its running summary, joined HR
and recorded offset survive.

Only selected runs reach the local library in one transaction. Provenance
stores a locally derived candidate identity and, for an accepted route, its
content digest and filename basename; it stores no source ZIP absolute path,
account identifier or source/device name from the Health XML. Route-less
snapshots retain source-reported summary provenance. No raw Health XML is
saved in the workout library. Existing MapKit basemap loads remain the only
app network activity; a route-less run has no map region to load.
