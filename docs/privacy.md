# RunPlay Studio — Privacy Policy

## Local Workout Processing

RunPlay Studio processes all workout data locally on your Mac. No workout files,
analysis results, or personal fitness data are transmitted to any external
server, service, or API.

## Data Storage

The app stores imported workouts locally in its
`Application Support/RunPlayStudio/` directory as complete normalized snapshots.
The original imported file is never modified. When you delete a workout in the
app, it removes only RunPlay Studio's stored copy. The original file stays where
you kept it.

The app uses no external database, cloud storage, or sync service. All data
stays on your filesystem under your control.

## Application session state

The app stores a small local JSON session snapshot at
`Application Support/RunPlayStudio/session.json`. The snapshot lets the desktop
workspace continue after relaunch. It contains logical UI context: destination,
query/filter values, smart-collection context, heatmap filters, comparison IDs and alignment mode (never DTW paths),
paused replay scalars, tab/map presentation, and sidebar visibility. It does
not contain route points, map images, generated heatmap cells, query result
IDs, table selections, timer/playing state, sheets, alerts, or editor content.

The snapshot is bounded and versioned. An actor writes it atomically. The app
repairs or discards the snapshot when it is malformed or no longer compatible
with the loaded local library. No session data is uploaded or synchronized.
The operating system owns native macOS window frame restoration.

## MapKit / Apple Maps

The app uses a SwiftUI MapKit view with flat 2D and realistic-elevation 3D
presentations on the same map. MapKit loads map tiles and context from Apple
map services over the network. **Map loading is the one network activity in the
app**. Apple's MapKit framework handles all of it, and Apple's privacy policies
apply to it. Requests cover the map region derived from your route
coordinates, so Apple Maps can see the general area of your route. Map requests
include no workout file data, metrics, heart rate, or account information.

## Video export (MP4)

Route-replay and comparison-replay video export is offline and local-only. The
exporter renders frames with Core Graphics into an AVFoundation H.264 MP4. It
writes the file only to the destination you choose. The exporter does not upload workouts, attach GPS
coordinates as hidden MP4 metadata, or include library UUIDs, device serials, or
absolute paths. One MapKit snapshot may load basemap tiles under the MapKit
policy above. The finished video shows the route region, as map-inclusive PNG
export does, and should be shared deliberately. Every frame and the poster
credit the map imagery to Apple Maps, as the map-inclusive card's footer does.
Comparison videos show two route regions and may reveal more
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
The app does not write the documents to disk as a second full-text database.
Favourites and editable name/notes stay local Application Support data only.

## Personal Heatmap

The Personal Heatmap workspace aggregates route coverage **locally** across the
library loaded in the app. Aggregation never uploads route
data, does not call geocoding or third-party heatmap services, and does not
persist a separate heatmap database. Results stay in an in-memory cache for the
session. The app computes them again when the library or filters change. All
Runs search and filters do not change which workouts the heatmap aggregates.

Apple Maps may still load basemap tiles for the heatmap’s geographic bounds under
the MapKit policy above. The app computes workout-cell counts and intensity only
on device, from distinct-workout cell traversal, not from raw GPS sample density.

## No Cloud

There is no cloud sync, cloud storage, or cloud processing. All workout files
and analysis results remain on your local Mac.

## Release packaging and notarization

Demo and release **application bundles** contain only application code and
approved synthetic demo resources from the SwiftPM resource bundle. User
libraries (`Application Support/RunPlayStudio/`), `session.json`, imported
snapshots, and personal exports are **never** part of packaging inputs or
artifacts. Packaging verification fails if library-like or secret files appear
in the bundle.

Releases are unsigned or ad-hoc signed; Developer ID signing and notarization
are not planned ([ruling](rulings.md#release-signing)). When a binary is **code-signed**, Apple tooling on the build
machine processes the cryptographic signature metadata. If the unused Developer
ID path of the release scripts **notarizes** a binary, it uploads the app archive
to Apple for automated malware scanning through `notarytool`. That upload is the
application binary and its bundled resources, **not** the user's library.
Notarization is not product telemetry, analytics, or cloud sync of fitness data.

Unsigned demo artifacts are for evaluation only and are not notarized.

## No Analytics

RunPlay Studio does not collect usage analytics, event tracking, or behavioral
data of any kind.

## No Telemetry

RunPlay Studio does not phone home, send crash reports automatically, or
transmit any diagnostic data.

## No Account

There is no sign-up, login, user account, or authentication system. The app
works without an identity.

## No AI API

RunPlay Studio does not connect to OpenAI, Anthropic, Google Gemini, or any
other AI service. The app does all workout analysis locally with Apple
frameworks.

## Exports

The app generates all exports (JSON, CSV, PNG) locally and saves them through
the macOS save panel. No export data is uploaded to a RunPlay Studio service or
cloud backend.

### PNG summary card

- Output is an exact **1200×1600** pixel PNG with deterministic Light or Dark
  appearance (not ambient system appearance at render time).
- Metrics-only cards use only local analysis. No Screen Recording permission.
- Map-inclusive cards request **Apple Maps** basemap imagery through MapKit for
  the planned route region. The card does not embed workout files, provider IDs,
  archive paths, or precise home-address text. The PNG does not include GPS/EXIF
  location metadata. When the card includes a map, the privacy footer states
  that Apple Maps provides the map imagery.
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

Watch folders are **opt-in** and stay fully local. The app never scans a
folder you have not chosen. When you remove a folder, all access stops
immediately.

`Application Support/RunPlayStudio/watch-folders.json` stores these items for
each folder:

- the folder's display name
- an opaque **security-scoped bookmark**: the system's own serialized access
  grant. It can name the folder path. It is never uploaded or included in
  exports.
- an optional default tag name
- the paused flag

It also stores a per-folder ledger of already-processed files: the **SHA-256 content
hash**, the **filename**, the outcome (imported / skipped duplicate / failed /
awaiting review), and the timestamp. The recent-imports list in the app is
in-memory only and is never persisted.

The app reads watched files with the same bounded, on-device import pipeline as
the file picker. Nothing is uploaded, and no network access occurs. The
watched folder's original files are never modified or moved. Deleting a workout
removes the library copy, not the watched source file. Ledger hashes exist only
so that the same content is never imported twice. They are not a copy of your
workout data and cannot reconstruct it.

## DEM elevation tiles

DEM correction is **opt-in**: nothing happens until you choose a tile folder in
Settings → Elevation. RunPlay Studio never downloads tiles. You get them with
your own tools, and the app only reads the folder you chose.

`Application Support/RunPlayStudio/dem-tiles.json` stores the folder's display
name, an opaque **security-scoped bookmark** (it can name the folder path; it is
never uploaded or exported), the zoom levels found, the zoom and tile size in
use, a minted folder identifier, and the "Correct new imports" flag. The app
reads tiles from disk and decodes them in memory. Decoded heights stay in a
bounded in-memory cache and are never written anywhere.

A corrected workout stores the sampled terrain heights beside its recorded
altitude and a correction record: counts of points and tiles, the zoom, the
first few missing or unreadable tile coordinates, and the folder identifier —
never a path. The JSON export includes the counts, zoom, and tile size but not
the folder identifier. When you remove the folder in Settings, all access stops
at once. Existing corrections stay until a run is corrected again or set back to
recorded elevation.

## Strava bulk-export import

Archive import reads a user-selected ZIP fully on-device. The app does not
contact Strava, does not require an account, and does not upload the archive.
Import provenance stores only provider activity IDs and content hashes. It never
stores absolute archive paths, email addresses, or profile identifiers. The
importer ignores photos and social data inside the export.


## Multi-session FIT import

The importer reads a `.fit` container only from a user-selected **local** file.
It rejects HTTP and other remote schemes, arbitrary string paths, and
directories before any read. The app holds security-scoped access for the
scan → review → import lifetime. It releases the access when the sheet is
dismissed. Nothing is uploaded, and no account is required.

Stored provenance for an extracted session is a SHA-256 container digest and a
`fit-session-v1:` identity digest. The identity digest comes from the container
hash, source ordinal, raw FIT timestamps, sport, sub-sport, and lap metadata. It contains no absolute
path, no filename-derived identity, no locale-formatted date, and no account or
device serial. User-visible session names use the file's base name plus a
fixed-locale date or an ordinal. They never use a fingerprint, UUID, or raw FIT
field.

## Apple Health export import

The separate Apple Health command reads a ZIP you choose on this Mac. It does
not contact Apple Health, request HealthKit permissions, use an account, or
upload any content. The original archive is not modified.

The app temporarily extracts the whole `export.xml` to
`~/Library/Caches/RunPlayStudio/AppleHealthExtractions/` (directory mode `0700`,
file mode `0600`) and stream-parses it. It does not load the whole document into
memory. The declared uncompressed size bounds the extraction, and the app checks
it against available space. The app removes the temporary XML on success,
failure or cancellation. A crash may leave a file. A later scan removes owned
extraction files older than one hour. The app does not extract the whole ZIP.

Parsing examines workout activity identifiers, date windows and offsets,
workout statistics, route file references and top-level heart-rate sample
windows/values. The parser sees all workout types, but candidates keep only
running workouts. The importer excludes non-running workouts, counts them by
activity identifier and does not store them in the library. Other record types,
nested non-HR records, profile/device/source metadata, clinical records, sleep,
nutrition, photos and free text are not mapped into imported workouts. The
parser counts unsupported nested non-HR records by type identifier only. The
parser does not consume nested HR. Transient parser metadata is not persisted.

A bounded in-memory HR index may temporarily contain readings outside runs.
Its second pass, if necessary, filters to workout windows. The app releases the
index after the scan. A selected running workout keeps only the HR that overlaps
its window. Import reads the GPX that the selected
run explicitly references, including its coordinates, timestamps, elevation and supported HR/cadence
extensions. Unreferenced GPX entries are not imported. The importer discards a
time-mismatched route from the imported workout. The running summary, joined HR
and recorded offset of that workout stay.

Only selected runs reach the local library, in one transaction. Provenance
stores a locally derived candidate identity. For an accepted route, it also
stores the route's content digest and filename basename. It stores no source ZIP
absolute path, account identifier or source/device name from the Health XML.
Route-less snapshots keep source-reported summary provenance. The library
contains no raw Health XML. Existing MapKit basemap loads stay the only app
network activity. A route-less run has no map region to load.
