# Import formats

RunPlay Studio imports files that are on the Mac. That needs no account and no
network, and it never changes the original file. The optional
[Garmin Connect](#garmin-connect) import is the one exception. This page says what each format
supports, what the limits are and what the app refuses.

| Source | Command | Imports |
| --- | --- | --- |
| [GPX](#gpx), [TCX](#tcx), [FIT](#fit), [JSON](#json) file | **Import File…** | One run, or several from a FIT file |
| [Strava bulk export](#strava-bulk-export) ZIP | **Import Strava Archive…** | All new runs |
| Apple Health export ZIP | **Import Apple Health Export…** | All new runs; see the [guide](apple-health-import.md) |
| [Garmin Connect](#garmin-connect), with your own API key | **Import from Garmin Connect…** | All new runs since a day that you choose |

The app does not read HealthKit directly
([ruling](rulings.md#apple-health-export-archive-instead-of-direct-healthkit)).
It can correct the elevation of a new import with your own
[DEM tiles](dem-tiles.md).

## What each format supports

| | GPX | TCX | FIT | JSON |
| --- | --- | --- | --- | --- |
| Route, time, elevation | Yes | Yes | Yes | Yes |
| Heart rate, cadence, speed | Yes | Yes | Yes | Yes |
| Power, running dynamics | No | No | Yes | Yes |
| Recorded laps | No | Yes | Yes | Yes |
| Pauses come from | Track segments | Gaps between tracks | Timer events | Segment index |
| Distance comes from | Coordinates | File, if valid | File, if valid | File, if valid |
| Recorded time zone | Yes | Yes | No | Yes |

- A distance in the file is valid when it is complete and never decreases.
  Otherwise the app measures the route.
- The app removes isolated GPS jumps and finds recording gaps in every format.
  The run shows a warning when this changed something important.
- In GPX and TCX, a missing time between two known times is interpolated. A file
  with no times is refused.
- An unusable optional value, such as a lap or a power reading out of range, is
  left out. The rest of the run is imported.
- Without a recorded time zone, Trends uses the time zone of the Mac.

## GPX

The app reads tracks (`trk`, `trkseg`, `trkpt`). It ignores waypoints and routes.
GPX has no laps, and a track segment is not a lap.

GPX does not state the unit of a `speed`, so the app reads it only where the unit
is known to be m/s: directly inside a `TrackPointExtension`, directly inside
`trkpt` (GPX 1.0), or in the `extensions` of a point in an Apple Health export.

## TCX

The app reads the laps and tracks of one activity. A file with several GPS
activities is refused, because the app cannot know which one you want. A lap
boundary is not a pause. Two tracks are joined when the time and the distance
between them are small.

## FIT

Garmin's own SDK reads the file ([ruling](rulings.md#garmin-fit-sdk)). The app
refuses a file with a wrong checksum or with extra bytes at the end. It also
refuses a file that uses compressed-timestamp headers, because the SDK cannot
read them. Course and workout files have no recorded run and are not supported.

**Sports.** `running` and `wheelchair_push_run` are imported as runs. A missing
or unknown sport is imported as a run, with a warning. All other sports are
refused, walking and hiking included.

**Several sessions.** A file with two or more sessions opens the
[import screen](#the-import-screen). The import adds each session that is a new
run. A session is not a new run if it:

- has another sport, or no GPS route
- is already in the library
- has no usable start or end
- overlaps another session in time, because its records could belong to either

A session keeps only its own records, pauses and laps. When a session starts at
the second at which another ends, the shared record belongs to the later one.

**Power and running dynamics.** The app reads the watch's own fields and the
developer fields that apps such as Stryd add. If both give a value for the same
point, the developer field wins and the report says so. Developer fields are
recognized by name. The known names come from vendor documentation and have not
been checked against a file from a real device. Vertical oscillation, ground
contact time and step length are converted from the unit that the file names. If
the app does not know that unit, it uses the watch's own value. For a field that is not
recognized, the run keeps the name and statistics, for at most 16 fields.

A field that is described after the message that uses it is lost, because the SDK
drops it. A field with its own scale or offset is flagged in the report, because
Garmin's SDKs [do not agree](rulings.md#fit-protocol-questions) on it.

## JSON

This is the app's own format, and the [demo run](../RunPlayStudio/Resources/sample_run.json)
is an example. Route points are required. Times are ISO 8601 without fractions of
a second.

## Strava bulk export

Request the archive in Strava on the web, under **Settings → My Account →
Download or Delete Your Account**, and save the ZIP. The app does not sign in to
Strava.

| In the archive | Result |
| --- | --- |
| `.fit`, `.gpx`, `.tcx`, also as `.gz` | Read |
| Run, trail run, virtual run, walk or hike with GPS | Imported |
| Another or an unknown sport, or no GPS (treadmill) | Skipped and reported |
| Same Strava activity or same file as a run in the library | Skipped as a duplicate |
| Same Strava activity with other contents | Not imported; delete the old run first |
| Entry with a password, an unsafe path or a ZIP inside | Skipped and reported |
| FIT file with several sessions | Refused; import that file by itself |

A walk or hike with GPS is also counted as new when it was recorded as FIT. The
import then refuses it, as it does every [FIT](#fit) walk or hike, and the report
says so. Walks and hikes in GPX and TCX files are imported.

The archive is not unpacked to disk.

## Garmin Connect

This import is optional. It downloads the original files of your runs with
Garmin's Personal API.

1. Make a personal API key on
   [Garmin's website](https://connect.garmin.com/app/settings/personalApiToken).
   Garmin shows the key only once, and it expires after the time you choose there.
2. Choose **Import from Garmin Connect…**, paste the key and choose the first day.
3. Check the number of new runs, and click **Import**.

The key stays in your keychain, so step 1 is needed once per key. See
[privacy](privacy.md#garmin-connect-import) for what is sent to Garmin.

| In Garmin Connect | Result |
| --- | --- |
| Activity of the type running, all kinds of run included | Downloaded and imported |
| Any other activity, and other health data | Never asked for |
| Run in the library with the same Garmin activity ID, or at exactly the same time | Already imported; not downloaded |
| Run that overlaps one in the library, for example from a Strava archive | Possible duplicate; not downloaded |
| File with the same contents as a run in the library | Skipped after the download |
| Run typed in by hand | Cannot be read, because it has no file |
| Run without GPS (treadmill) | Downloaded, then reported as not readable |
| Run that is one part of a multisport activity | Not in Garmin's list |

- The runs are downloaded one at a time, oldest first, and only when you start
  an import. There is no sync.
- A run that cannot be read is reported, and the rest continue. A treadmill run
  is therefore downloaded again at each import that includes its day.
- If Garmin asks the app to slow down, does not accept the key, has a server
  error (HTTP 5xx) or cannot be reached, the import ends early. The runs that are
  complete are saved, and the next import gets the others. After a request to slow
  down, the app sends nothing more until the time that Garmin gives.
- If Garmin lists more than 50,000 runs since the first day, the app imports none
  and asks for a later day.
- The download is a ZIP, and the limits of a Strava archive apply to it.
- The app uses only `personal.connectapi.garmin.com`. Garmin also lists a server
  for China, `personal.connectapi.garmin.cn`, which is not supported.

**Garmin's terms.** Garmin's
[FAQ](https://developer.garmin.com/gc-developer-program/personal/personal-faq/)
says that the Personal API is for your own data and for non-commercial use. Use
your own key for your own account only.

The endpoints and field names come from Garmin's
[Swagger page](https://developer.garmin.com/gc-developer-program/personal/swagger-docs/).

## The import screen

A Strava archive, an [Apple Health export](apple-health-import.md), a FIT file
with several sessions and [Garmin Connect](#garmin-connect) use the same screen. It shows the number of new runs, and
how many runs are already imported, are possible duplicates or could not be
read. Activities that are not runs are in none of these counts. Walks and hikes
in a [Strava archive](#strava-bulk-export) are counted as runs.

**Import** adds every new run. It skips duplicates and possible duplicates. There
is no list of runs to choose from. To import one run only, import a file that
holds only that run.

The runs are saved together at the end, so a cancelled import or a failed save
changes nothing. The report shows how many runs were imported, how many were
already in the library, how many were imported without a route, and how many
could not be read, during the scan or the import. It names the first five that
the import could not read, with the reason.

## Opening files from Finder

GPX, TCX, FIT, JSON and ZIP files also open with **Open With** in Finder, or with
a drop on the window or the Dock icon. The app never becomes the default app for
these files by itself.

- Files are imported one at a time. A file waits while a sheet or another import
  is open.
- A ZIP opens the import screen for what it holds. Its name does not matter. The
  app refuses a ZIP that is not a Strava or an Apple Health export.
- A file whose contents are already in the library is skipped and reported.
  **Import File…** does not skip it.

## Limits

A run over a limit is refused whole, because a run that was silently shortened
would be wrong. In a batch, only that run fails. The values are in
`WorkoutImportResourceLimits`, `WorkoutArchiveSecurityPolicy` and
`FITMultiSessionImportPolicy`.

| Limit | Value |
| --- | --- |
| Activity file, or route file in an Apple Health export | 100 * 1024 * 1024 bytes |
| Route points in one run | 1,000,000 |
| ZIP archive | 2 * 1024 * 1024 * 1024 bytes |
| Entries in a ZIP archive | 100,000 |
| Activities in one archive, and runs in one list from Garmin | 50,000 |
| Compressed activity in a Strava archive, and a download from Garmin | 50 * 1024 * 1024 bytes |
| Uncompressed activity in a Strava archive or a download from Garmin | 100 * 1024 * 1024 bytes |
| All activities in a Strava archive, uncompressed | 5 * 1024 * 1024 * 1024 bytes |
| Expansion of one entry in a Strava archive or a download from Garmin | 100 times |
| Strava's `activities.csv` | 50 * 1024 * 1024 bytes and 100,000 rows |
| Sessions in a FIT file | 256 |
| Messages in a FIT file | 1,000,000 |
| Heart-rate readings kept from an Apple Health export | 2,000,000 |

`export.xml` in an Apple Health export has no limit of its own, because the app
streams it ([details](apple-health-import.md#limits-and-refusals)).
