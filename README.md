# RunPlay Studio

A native macOS app for exploring completed runs. Replay a route on Apple Maps
in 2D or 3D, read synchronized charts, compare two runs, track records and
trends, and export a summary — all from local files, with no account or cloud
service.

<p align="center">
  <img src="docs/assets/demo-app-window.png" width="760" alt="RunPlay Studio showing the bundled synthetic Morning Park Run on its Charts tab, with the run library sidebar, summary metrics, elevation chart, and replay controls">
</p>

## Install

Download the latest `RunPlayStudio.zip` from
[GitHub Releases](https://github.com/shenghaoc/runplay-studio/releases/latest),
unzip it, and move `RunPlayStudio.app` anywhere you like — Applications is the
usual place.

The app is ad-hoc signed and not notarized, so macOS Gatekeeper blocks it on
first launch. Open the app once, then go to **System Settings → Privacy &
Security** and click **Open Anyway**. That one-time permission lets it open
normally afterwards.

RunPlay Studio requires an Apple silicon Mac running macOS 27 or later. To
build and run it from source instead, follow
[CONTRIBUTING.md](CONTRIBUTING.md#build-and-test).

The app opens with two bundled synthetic runs. Import your own completed runs
with the sidebar import button: GPX, TCX, FIT, JSON, a Strava export ZIP, or an
Apple Health export archive.

## What it does

- **Apple Maps replay** — One route view with a native 2D/3D pitch toggle,
  timeline controls, chart click or drag to seek, and route coloring by pace,
  heart rate, power, or corrected elevation. Follow Runner keeps the map on
  the replay position, and in 3D turns it with the direction of travel. The
  map is a standard map, satellite imagery or both. Look Around shows Apple's
  street-level imagery at the replay position when you ask for it. Open in
  Maps hands the location of that point to Apple Maps and shows it there.
- **Shortcuts and Spotlight** — The Open Run action opens a run of your
  library from Shortcuts. The app lists your runs in the on-device Spotlight
  index by name, date and distance.
- **Quick Look in Finder** — Press the space bar on a GPX, TCX or FIT file to
  see the run's route, date, distance, time and average pace. macOS finds the
  preview after you have opened the app once. A FIT file with a route also
  has that route as its icon. GPX and TCX files keep the icon that macOS gives
  to text files.
- **Synchronized analysis** — Current metrics, distance charts, calculated
  kilometre splits, source-recorded laps, and detected segments stay in sync
  with the replay position.
- **Effort in context** — Time in heart-rate zones from your own maximum, and
  an estimated grade-adjusted pace for the run and each split.
- **Comparisons** — Compare two runs by distance or by Route-Aware GPS shape
  matching, with deltas, an active-pace chart, and a combined 2D/3D map.
- **Library and records** — Search, filter, sort, tag, favourite, and rename
  runs; save smart collections; see personal records and improvement history.
  In All Runs, an inspector shows the selected run's source, and you edit its
  name, notes and tags there while you browse.
  Undo and redo a change of name, notes, tags or favourite from the Edit menu.
- **Across the library** — Personal Heatmap, Trends, and route grouping show
  where, when, and how often you run.
- **Elevation** — Correct recorded elevation from Terrarium DEM tiles that you
  supply from a local folder; the app never downloads them.
- **Exports** — JSON and CSV data, a 1200×1600 PNG summary card, and a
  deterministic Route Replay MP4 that you can play before you save it.
- **Accessible and localised** — English, 简体中文, and 繁體中文 UI, exports,
  and spoken summaries; keyboard shortcuts and VoiceOver support.
- **Local-only privacy** — No account, telemetry, analytics, or AI service.

## Import your runs

| Format | What works |
| --- | --- |
| GPX | Timestamped tracks, with heart rate, cadence and recorded speed extensions |
| TCX | Activities, laps, heart rate, cadence, recorded speed, and partial timestamps |
| FIT | Common running activities, multi-session review, laps, power, and running dynamics |
| JSON | Native format with every field |
| Strava export ZIP | Running activities from a local bulk export |
| Apple Health export | Running workouts from `export.zip`, including indoor and route-less runs |

Use the import commands, drop files on the window or the Dock icon, or choose
**Open With** in Finder.

See [import formats](docs/import-formats.md) and the
[Apple Health guide](docs/apple-health-import.md) for details and limits.

## Privacy

Workout files stay on your Mac in the app's Application Support folder, and
originals are never modified. RunPlay Studio has no backend, sign-in, tracking,
or AI API. Apple MapKit loads map imagery using the region around your route; no
workout file or metrics are sent. DEM tiles are read only from your chosen
folder. See [docs/privacy.md](docs/privacy.md).

## Known limits

- Apple silicon and macOS 27 or later only; there is no Intel or Linux build.
- Route-Aware comparison matches GPS shape, not roads; opposite-direction runs
  and large cyclic start rotations can be unavailable.
- Moving and stopped times are conservative GPS estimates. Active time is
  recorded time inside continuous route segments.
- Apple Maps, Look Around and video basemaps need a network connection. DEM correction needs
  local Terrarium tiles, described in [docs/dem-tiles.md](docs/dem-tiles.md).
- Direct HealthKit access is not supported. Use an Apple Health export archive.
- FIT support covers common running activities; course and workout files are
  not imported.

## Demo media

The window image above was captured from the running app on bundled synthetic
runs. The summary cards and replay GIF are rendered through the app's own
exporters. Regenerate them with `./scripts/generate-demo-assets.sh`; see
[docs/demo-assets.md](docs/demo-assets.md). Replay map imagery: Apple Maps.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/demo-summary-dark.png">
    <img src="docs/assets/demo-summary-light.png" width="360" alt="PNG summary card export of the synthetic run: distance, elapsed, active, and moving time, paces, elevation, heart rate, segments, and kilometre splits">
  </picture>
</p>

<p align="center">
  <img src="docs/assets/demo-route-replay-light.gif" width="720" alt="Route Replay export of the synthetic run: a top-down Apple Maps route coloured by relative heart rate, a moving position marker, and a live metrics panel">
</p>

## Contributing

Build and test commands, CI details, and the demo-asset pipeline are in
[CONTRIBUTING.md](CONTRIBUTING.md). The [constitution](docs/constitution.md),
[architecture](docs/architecture.md), and
[verification guide](docs/verification.md) hold the project rules. Localisation
notes are in [docs/localization.md](docs/localization.md).

## License

MIT. See [LICENSE](LICENSE).
