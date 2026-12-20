# RunPlay Studio

A native macOS app for exploring completed runs. Replay a route on Apple Maps
in 2D or 3D, read synchronized charts, compare two runs, track records and
trends, and export a summary — all from local files, with no account or cloud
service.

<p align="center">
  <img src="docs/assets/demo-app-window.png" width="760" alt="RunPlay Studio showing the bundled synthetic Morning Park Run on its Charts tab, with the run library sidebar, summary metrics, elevation chart, and replay controls">
</p>

## Get the app

RunPlay Studio is a portable app for Apple silicon Macs running macOS 27 or
later. No binaries are published here, so build it once from source; the
project signs ad hoc, and no Apple ID, team, or certificate is needed.

```bash
git clone https://github.com/shenghaoc/runplay-studio.git
cd runplay-studio
./scripts/build-app.sh --open
```

The script checks Xcode 27.2 or later, builds `build/RunPlayStudio.app`, and
opens it. Keep the app in Applications, or zip it to move it to another Mac:
download or copy that portable zip there, unzip it, and open
`RunPlayStudio.app`. You can also open `RunPlayStudio.xcodeproj`, choose the
**RunPlayStudio** scheme and **My Mac**, and press ⌘R.

The app opens with two bundled synthetic runs. Import your own completed runs
with the sidebar import button: GPX, TCX, FIT, JSON, a Strava export ZIP, or an
Apple Health export archive.

## What it does

- **Apple Maps replay** — One route view with a native 2D/3D pitch toggle,
  timeline controls, chart click or drag to seek, and route coloring by pace,
  heart rate, power, or corrected elevation.
- **Synchronized analysis** — Current metrics, distance charts, calculated
  kilometre splits, source-recorded laps, and detected segments stay in sync
  with the replay position.
- **Comparisons** — Compare two runs by distance or by Route-Aware GPS shape
  matching, with deltas, an active-pace chart, and a combined 2D/3D map.
- **Library and records** — Search, filter, sort, tag, favourite, and rename
  runs; save smart collections; see personal records and improvement history.
- **Across the library** — Personal Heatmap, Trends, and route grouping show
  where, when, and how often you run.
- **Elevation** — Correct recorded elevation from Terrarium DEM tiles that you
  supply from a local folder; the app never downloads them.
- **Exports** — JSON and CSV data, a 1200×1600 PNG summary card, and a
  deterministic Route Replay MP4.
- **Accessible and localised** — English, 简体中文, and 繁體中文 UI, exports,
  and spoken summaries; keyboard shortcuts and VoiceOver support.
- **Local-only privacy** — No account, telemetry, analytics, or AI service.

## Import your runs

| Format | What works |
| --- | --- |
| GPX | Timestamped tracks, heart rate and cadence extensions |
| TCX | Activities, laps, heart rate, cadence, and partial timestamps |
| FIT | Common running activities, multi-session review, laps, power, and running dynamics |
| JSON | Native format with every field |
| Strava export ZIP | Running activities from a local bulk export |
| Apple Health export | Running workouts from `export.zip`, including indoor and route-less runs |

See [import formats](docs/import-formats.md) and the
[Apple Health guide](docs/apple-health-import.md) for details and limits.

## Privacy

Workout files stay on your Mac in the app's Application Support folder, and
originals are never modified. RunPlay Studio has no backend, sign-in, tracking,
or AI API. Apple MapKit loads map imagery using the region around your route; no
workout file or metrics are sent. DEM tiles are read only from your chosen
folder. See [docs/privacy.md](docs/privacy.md).

## Known limits

- Apple silicon and macOS 27 or later only; there is no Intel or Linux build and
  no published binary.
- Route-Aware comparison matches GPS shape, not roads; opposite-direction runs
  and large cyclic start rotations can be unavailable.
- Moving and stopped times are conservative GPS estimates. Active time is
  recorded time inside continuous route segments.
- Apple Maps and video basemaps need a network connection. DEM correction needs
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
