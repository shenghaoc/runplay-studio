<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/app-icon-dark.png">
    <img src="docs/assets/app-icon-light.png" width="96" alt="RunPlay Studio app icon: a runner above a coloured route on a map">
  </picture>
</p>

# RunPlay Studio

RunPlay Studio is a Mac app for looking back at your runs. It replays a run on
Apple Maps, shows its charts and splits, compares it with other runs, and keeps
your records and trends. It works with files on your Mac, and it needs no
account. If you want, it can also download your runs from Garmin Connect.

<p align="center">
  <img src="docs/assets/demo-app-window.png" width="760" alt="RunPlay Studio replaying the bundled synthetic Morning Park Run: a loop in Golden Gate Park on Apple Maps coloured by heart rate, a marker at 2.43 km, and the time, pace, elevation and heart rate at that point">
  <br><sub>Map imagery: Apple Maps</sub>
</p>

## What it does

<table>
<tr>
<td width="42%">

**Replay a run.** Play the route on a 2D or 3D map, coloured by pace, heart
rate, power or elevation. Drag on a chart to move to any point, and use Follow
Runner to keep the map on that point.

**See the place.** Switch to satellite imagery, open Look Around at the replay
position, or show the position in Apple Maps.

</td>
<td align="center">
<img src="docs/assets/demo-route-replay-light.gif" width="440" alt="Route Replay export of the synthetic run: a top-down Apple Maps view of the park loop coloured by relative heart rate, a moving position marker, and a live metrics panel">
<br><sub>Map imagery: Apple Maps</sub>
</td>
</tr>
<tr>
<td>

**Export and share.** Save a run as a summary card (PNG), a replay video (MP4),
or data (JSON and CSV). You can also send a card or a video through the macOS
share menu, or drag it to another app. Copy selected splits, laps or runs to
paste them into a spreadsheet, or send them to a service in the Services menu.

</td>
<td align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/demo-summary-dark.png">
  <img src="docs/assets/demo-summary-light.png" width="240" alt="PNG summary card export of the synthetic run: distance, elapsed, active, and moving time, paces, elevation, heart rate, segments, and kilometre splits">
</picture>
</td>
</tr>
</table>

**Compare two runs.** Compare them by distance, or match the shape of their
routes, with the differences on charts and a shared map.

<p align="center">
  <img src="docs/assets/demo-compare-window.png" width="760" alt="RunPlay Studio comparing the two bundled synthetic runs: two loops in Golden Gate Park on one Apple Maps map, the times and paces of each run at 4.58 km, a table of kilometre splits, and a chart of both paces">
  <br><sub>Map imagery: Apple Maps</sub>
</p>

- **Read the details.** See charts, kilometre splits, the laps your watch
  recorded, and your fastest and hilliest stretches.
- **Judge the effort.** See the time in each heart-rate zone and an estimated
  grade-adjusted pace. The zones use the maximum heart rate that you enter.
- **Organise your library.** Search, filter, tag, rename and favourite runs, and
  save a search as a smart collection. On a Mac with Apple Intelligence, you can
  also search in plain words, such as "10 km runs under 50 minutes this year".
- **Follow your progress.** See personal records, trends by week, month or year,
  a heatmap of where you run, and your repeated routes.
- **Correct the elevation.** Use terrain tiles that you download yourself. See
  [DEM tiles](docs/dem-tiles.md).
- **Use it from macOS.** Open a run from Spotlight, import and find runs in
  Shortcuts, and press Space in Finder to preview a GPX, TCX or FIT file.
- **Use it your way.** The app is in English, 简体中文 and 繁體中文, and it works
  with the keyboard and VoiceOver.

## Install

You need an Apple silicon Mac with macOS 27 or later.

1. Download `RunPlayStudio.dmg` from
   [GitHub Releases](https://github.com/shenghaoc/runplay-studio/releases/latest).
   If it is not there, [build the app from source](CONTRIBUTING.md#build-and-test).
2. Open the `.dmg`, and drag `RunPlayStudio.app` to the Applications folder
   next to it.
3. Eject the **RunPlay Studio** disk image.
4. Open the app once. macOS blocks it, because it is not notarized by Apple.
5. Go to **System Settings → Privacy & Security** and click **Open Anyway**.

macOS asks for **Open Anyway** once for each version that you install, not only
the first time.

The app opens with two synthetic runs, so you can try it before you import your
own.

## Import your runs

Use the import commands in the **File** menu, drop files on the window or the
Dock icon, or use **Open With** in Finder.

| Source | What you get |
| --- | --- |
| GPX | A track with times, heart rate, cadence and speed |
| TCX | One activity with its laps, heart rate, cadence and speed |
| FIT | Runs with laps, power and running dynamics; one file can hold several runs |
| JSON | The app's own format for a route and its metrics |
| Strava export ZIP | Runs, and walks and hikes with GPS that are GPX or TCX files, from a bulk export |
| Apple Health export ZIP | Running workouts, including indoor runs without a route |
| Garmin Connect (optional) | Your runs since a day that you choose, with your own Garmin API key |

See [import formats](docs/import-formats.md) and the
[Apple Health guide](docs/apple-health-import.md) for the steps and limits.

## Privacy

Your runs stay on your Mac, and the app never changes the files you import.
There is no RunPlay Studio account, tracking, cloud service or cloud AI. Search
in Plain Words uses Apple's on-device model, and what you type stays on your
Mac. There are no AI summaries and no training advice.

The app uses the network for Apple's maps and, only if you set it up, for
**Import from Garmin Connect**. That import sends Garmin your API key, the day
you chose and the IDs of the runs to download. It uploads nothing, and it runs
only when you start it. The key is kept in your Mac's keychain.

To load a map, the app asks Apple for the area around your route. Two features
pass on the location of the point you chose, and only when you ask: **Look Around** sends it to Apple, and **Open in
Maps** gives it to the Apple Maps app. See [the privacy policy](docs/privacy.md).

## Known limits

- Maps and Look Around need a network connection.
- Route matching compares GPS shapes, not roads. It is not available for two
  runs in opposite directions. When one run is clearly longer, the whole shorter
  run is compared with one part of it; of several laps, the first.
- Moving and stopped times are estimates from GPS.
- The app does not read Apple Health directly. Use a Health export.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

MIT. See [LICENSE](LICENSE).
