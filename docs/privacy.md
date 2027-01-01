# RunPlay Studio — Privacy Policy

## Local Workout Processing

RunPlay Studio processes all workout data locally on your Mac. It sends no
workout files, analysis results or health data to any server, service or API.
Two things can leave your Mac:

- **Location, for maps.** Apple's map services receive the area of a route that
  you show on a map, and one point of it when you ask for Look Around or Open in
  Maps. See [MapKit / Apple Maps](#mapkit--apple-maps).
- **Requests to Garmin, only if you use that import.** See
  [Garmin Connect import](#garmin-connect-import).

## Data Storage

The app stores imported workouts locally in its
`Application Support/RunPlayStudio/Library/` directory, in a SwiftData store:
`Library.store`, the `-wal` and `-shm` files beside it, and the hidden
`.Library_SUPPORT` folder for large run data.
The original imported file is never modified. When you delete a workout in the
app, it removes only RunPlay Studio's stored copy. The original file stays where
you kept it.

The app uses no database server, cloud storage, or sync service, and iCloud sync
is off for the store. All data stays on your filesystem under your control.

The app never deletes a store that it cannot open, and never moves it without
asking you. If you choose **Move Aside and Start Fresh**, it moves the `Library`
folder to a dated one beside it, such as `Old Library 2026-12-26`, and starts an
empty one. You can delete that folder yourself.

## Presentation continuity

The app remembers the selected workout ID, the workout-detail tab, and whether
the All Runs inspector is open in macOS scene storage. It remembers sidebar visibility, the map's route color mode, the
map style, and the split-table column choices in its local preferences. The maximum heart rate
and zone limits you enter in Settings, and the open Settings pane, are kept
there too. If the remembered
workout no longer exists in the loaded library, the app opens with no workout
selected. These values stay on your Mac and are never uploaded or synchronized.

The rest of the workspace context is transient and is not saved: destination, search
text and filters, smart-collection context, heatmap and trends selections,
comparison pair and alignment, map mode, replay position, sheet and alert
state, query results, table selections, caches, and generated heatmap cells.
The operating system owns native macOS window frame restoration.

## MapKit / Apple Maps

The app uses a SwiftUI MapKit view with flat 2D and realistic-elevation 3D
presentations on the same map. MapKit loads map tiles and context from Apple
map services over the network. **Unless you import from
[Garmin Connect](#garmin-connect-import), requests to Apple's map services are
the one network activity in the app**: map loading, and Look Around when you ask
for it. Apple's MapKit framework handles all of it, and Apple's privacy policies
apply to it. Map loading requests cover the map region derived from your route
coordinates, so Apple Maps can see the general area of your route. Map requests
include no workout file data, metrics, heart rate, or account information.

The **Map Style** menu shows the map as a standard map, satellite imagery or
both. Satellite imagery comes from the same Apple map services, by the same
map loading requests. **Follow Runner** moves the map with the replay position,
so the map loads the regions along your route as the replay passes them.

### Look Around

The Overview map has a **Look Around** button. When you click it, the app
sends the latitude and longitude of one point to Apple: the replay position at
that moment. Apple answers with its street-level imagery near that point, or
with none. The app sends nothing else with the request: no other route point,
time, metric or workout name.

The app sends a request only when you click **Look Around** or **Try Again**.
Replay does not send requests while it moves the position, and an open panel
keeps its imagery until you click the button again. When you move inside the
imagery, Apple's viewer loads the imagery of the places you move to. The app
stores no Look Around imagery and no record of the points you looked at.

### Open in Maps

**Open in Maps**, on the Overview map and in the View menu, opens the Apple
Maps app at the replay position. It hands Maps the latitude and longitude of
that one point, and a name for the place that holds its distance along the
run, such as "Replay position at 5.20 km". It does not hand over the run's
name, its route, a time or any other metric.

This happens only when you click **Open in Maps**. What Maps then loads from
Apple, and what it keeps, is up to Maps and Apple's privacy policy.

## Video export (MP4)

Route Replay (MP4) export is offline and local-only. The exporter renders
frames with Core Graphics and SwiftUI into an AVFoundation H.264 MP4 in the app's temporary
folder. When the video is finished, you can save it to a destination you
choose, share it, drag it to another app, or do several of these. The app
removes the temporary file at once when the export fails or is cancelled. For a
finished video, it removes the file when you save the video, close the sheet or
change the export options, unless you opened the share menu for that video or
dragged it out. A save that fails keeps the file, so you can save again. A video
that you shared or dragged stays in the temporary folder, because macOS does not report when the receiving app
has finished reading it. The app removes such a video when you next export a
video or start the app, once an hour has passed since you last
shared or dragged it. The exporter does not upload workouts, attach GPS coordinates as hidden
MP4 metadata, or include library UUIDs, device serials, or absolute paths. One
MapKit snapshot may load basemap tiles under the MapKit policy above. The
finished video shows the route region, as map-inclusive PNG export does, and
should be shared deliberately. Every frame credits the map imagery to Apple
Maps, as the map-inclusive card's footer does.

## Tags and smart collections

Tags, tag assignments, and smart collections are local organisation metadata in
the library store. They never leave the device, are not uploaded, and are not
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

## Shortcuts and Spotlight

The app gives macOS two things, both on this Mac only:

- **Actions for Shortcuts.** "Open Run" opens one run of the library in the
  app. "Import Run" imports the GPX, TCX and FIT files that a shortcut gives
  it. "Find Runs" gives a shortcut the runs that match its filters. For each
  run, Shortcuts can read the name, date, distance, active time, average pace,
  average heart rate and tags. It gets no coordinates and no notes. The app
  gives these values only when a shortcut or its editor asks for them. **What
  happens to them then is up to the shortcut:** it can pass them on, for example
  to an AI model or an online service that you choose there.
- **Entries in the system's on-device search index** (Core Spotlight), so a
  run can be found and opened from Spotlight. An entry holds the run's
  identifier, its name, its date, and one line of text with the date and the
  distance. It holds no coordinates, no heart rate, no notes and no tags. A
  run whose file gave no name has the file's name, without the extension, as
  its name until you rename it.

The index follows the library: an import adds an entry, a rename changes it,
and **deleting a run removes its entry**. After launch the app compares the
index with the library and writes it again when they differ. The app makes
the entries off the main actor.

The bundled demo runs are never indexed. A library that `RUNPLAY_LIBRARY_ROOT`
names is never indexed, and no test writes to the index. The app sends none of
this over the network, and it does not register phrases for Siri.

## Notice when a video export ends

At the first video export the app asks macOS for permission to show
notifications. It asks at no other time. A refusal changes nothing else: the
export runs and the sheet shows the result as before.

With permission, the app posts one local notification when a video export
finishes or fails while another app is in front. The notification holds the
run's name and, for a failure, the reason. macOS shows it and keeps it in
Notification Centre on this Mac. The app uses no push service and sends
nothing over the network for it. A cancelled export posts nothing.

During a video export the app also tells macOS that user-started work is in
progress, so App Nap and idle sleep do not stop the export. It withdraws this
when the export finishes, fails or is cancelled. It does the same while it
scans or imports several runs at once.

## Quick Look preview and thumbnails in Finder

The app holds a Quick Look extension. When the user previews a GPX, TCX or FIT
file in Finder (space bar), macOS starts the extension and gives it that one
file. The extension reads the file with the app's importers and shows the
run's name, date, distance, time and average pace, and the route as a line.

- The extension runs in the App Sandbox with read-only access to the previewed
  file. It has no network access, so it loads no map: the route is a line on a
  plain background.
- It does not open the library, and it stores nothing. A previewed file is
  not imported.
- A second extension, with the same sandbox and the same read-only access,
  draws the route line as the icon of a file. macOS decides when to ask for
  an icon, and it keeps finished icons in its own thumbnail cache. On macOS 27
  it asks this extension for FIT files; GPX and TCX files are text, and macOS
  gives them its own text icon. A file without a route keeps its normal icon.
- Text from the file is shown as text only. The preview page can load nothing
  except its own route picture.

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

## Builds and code signing

GitHub Releases publishes the app in a `.dmg`; you can also build it
from source ([ruling](rulings.md#distribution-disk-image-on-github-releases)).
The app bundle contains only application code and approved synthetic demo
resources. User libraries
(`Application Support/RunPlayStudio/`) and imported snapshots are **never**
build inputs and never go into the bundle. One folder in the
repository is a build input: the build copies everything in
`RunPlayStudio/Resources` into the bundle and does not check its contents.
Personal data stays out of the bundle as long as you save no export or other
personal file inside that folder.

The Xcode project signs the app ad hoc for both the release `.dmg` and local
builds. Signing processes the signature metadata locally. Nothing is uploaded
to Apple: the app is not notarized.

## No Analytics

RunPlay Studio does not collect usage analytics, event tracking, or behavioral
data of any kind.

## No Telemetry

RunPlay Studio does not phone home, send crash reports automatically, or
transmit any diagnostic data.

## No Account

RunPlay Studio has no sign-up, login, user account, or authentication system.
The app works without an identity. The optional
[Garmin Connect import](#garmin-connect-import) uses a key of your own Garmin
account, and nothing else in the app needs it.

## No cloud AI

RunPlay Studio does not connect to OpenAI, Anthropic, Google Gemini, Apple's
Private Cloud Compute, or any other AI service. The app does all workout
analysis locally with Apple frameworks. It has no AI summaries and gives no
training advice.

One optional feature, **Search in Plain Words** in All Runs, uses Apple's
on-device model. It starts only when you click its button, or press Return after
a search that found no runs. The app reads fixed words, such as "last month",
and the names of your tags itself. The model receives only the words that are
left, your language and region, and the app's instructions. It returns dates,
numbers and names, and the app makes filters from them. It receives no runs and
no other library data. The words stay on your Mac. The feature is not shown
when the model is not available on your Mac.

## Exports

The app generates all exports (JSON, CSV, PNG, and Route Replay MP4) locally
and saves them through the macOS save panel. No export data is uploaded to a
RunPlay Studio service or cloud backend.

### Sharing

The summary card sheet and the route replay sheet each have a **Share…** button
that opens the macOS share menu. It offers the same file that saving writes,
under the same name. You can also drag the card's preview, or the row with the
video's name, to Finder or another app, which gets the same file. Nothing leaves
the app until you pick a destination in that menu or drop the file. The destination you pick (AirDrop, Mail, Messages or another app or
extension) then receives the file, and its own privacy policy applies. A card
or video that includes a map shows the route region, so share it deliberately.

### Services menu

macOS offers the selected splits, laps or runs of a table to the Services menu,
as the same text that Copy gives. A service gets that text only when you choose
it, and its own privacy policy then applies. For runs the text holds
names, dates, tags and devices, but no route or notes.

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
personal activity files. See [private-data.md](private-data.md) for the full
policy.

## Direct HealthKit

Direct HealthKit is not planned under this project's signing policy. Apple
Health export archives use the local file import path below; see
[the ruling](rulings.md#apple-health-export-archive-instead-of-direct-healthkit).

## DEM elevation tiles

DEM correction is **opt-in**: nothing happens until you choose a tile folder in
Settings → Elevation. RunPlay Studio never downloads tiles. You get them with
your own tools, and the app only reads the folder you chose.

`Application Support/RunPlayStudio/dem-tiles.json` stores the folder's display
name, an opaque **bookmark** (it can name the folder path; it is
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

## Garmin Connect import

This import is optional. Nothing is sent to Garmin until you choose **Import
from Garmin Connect…**, enter an API key that you made on Garmin's website, and
click **Continue**. It never runs in the background, and it uploads no run.

The app talks to `personal.connectapi.garmin.com` over HTTPS and to no other
Garmin server. It does not follow a redirect to another server. It sends:

- your API key, to get an access token that is valid for at most 24 hours, and
  then that token
- the first day that you chose, and that you want runs
- the ID of each run that it downloads

As with any connection, Garmin also sees your network address and the app's
name and version. Garmin's own privacy policy applies to what it records.

**The key** is kept only in the login keychain of your Mac. The access token is
kept in memory until you quit the app or remove the key. The app writes neither
to a log, a preference or a file, and no error message holds them. The import screen can replace
or remove the key. Removing it in the app does not end it at Garmin: delete it
there too if you no longer want it. After an app update, macOS can ask if the
new version may read the key, because the app is not signed with an Apple
developer certificate.

Garmin answers with a list that also holds other values, such as calories and
your profile name. The app uses only the activity ID, the name, the start, the
elapsed time and whether the run was typed in by hand. A downloaded run is
stored like any other import, with its Garmin activity ID, a content hash and
the name of its file. The app keeps no copy of the download or of the list.

## Multi-session FIT import

The importer reads a `.fit` container only from a user-selected **local** file.
It rejects HTTP and other remote schemes, arbitrary string paths, and
directories before any read. Nothing is uploaded, and no account is required.

Stored provenance for an extracted session is a SHA-256 container digest and a
`fit-session-v1:` identity digest. The identity digest comes from the container
hash, source ordinal, raw FIT timestamps, sport, sub-sport, and lap metadata. It
contains no absolute path, no filename-derived identity, no locale-formatted
date, and no account or device serial. User-visible session names use the file's base name plus a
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
index after the scan. An imported running workout keeps only the HR that overlaps
its window. Import reads the GPX that the run explicitly references,
including its coordinates, timestamps, elevation, and supported heart-rate,
cadence and speed extensions. Unreferenced GPX entries are not imported. The importer discards a
time-mismatched route from the imported workout. The running summary, joined HR
and recorded offset of that workout stay.

Only new runs reach the local library, in one transaction. Provenance
stores a locally derived candidate identity. For an accepted route, it also
stores the route's content digest and filename basename. It stores no source ZIP
absolute path, account identifier or source/device name from the Health XML.
Route-less snapshots keep source-reported summary provenance. The library
contains no raw Health XML. A route-less run has no map region to load.
