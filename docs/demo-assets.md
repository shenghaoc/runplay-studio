# README Demo Assets

The README media come from the bundled synthetic sample runs, never from a
private library. The app-window screenshot is captured from the real running
app by an XCUITest. The summary cards and the replay GIF
are rendered through the app's own PNG and video exporters. No build records
the user's screen, and no step reads or writes the user's workout library.

The data is synthetic:
[`sample_run.json`](../RunPlayStudio/Resources/sample_run.json) ("Morning Park
Run") and
[`comparison_park_run.json`](../RunPlayStudio/Resources/fixtures/comparison_park_run.json)
("Morning Park Progression Run"), the same pair the app loads on first launch.
The Morning Park Run is a steady 5:00/km run, and it states its timing three
ways: timestamps, `elapsedSeconds`, and `speedMetersPerSecond`. The summary card
follows the timestamps. The Route Replay HUD shows the
[15-second pace](architecture.md#smoothedspeedseries), which comes from the
speeds. An edit must therefore keep all three in agreement.
`JSONImporterTests` and `JSONWorkoutImporterTests` fail when they do not agree.

## What Is Generated

| File | Source | Fixed settings |
|------|--------|----------------|
| `demo-app-window.png` | XCUITest capture of the real app window | Charts tab, dark appearance, default window, fresh synthetic library |
| `demo-summary-{light,dark}.png` | PNG summary card exporter | Metrics-only layout, exactly 1200×1600 at scale 1 |
| `demo-route-replay-light.mp4` | Route Replay exporter | 1920×1080, 30 fps, 15 s preset (450 frames), heart-rate route colouring |
| `demo-route-replay-light.gif` | Derived from the Route Replay MP4 | 720×405, 10 fps, 7.5 s loop at 2× playback |
| `demo-route-replay-light-poster.png` | First frame of the Route Replay MP4 | Workflow artifact only |
| `demo-assets-provenance.txt` | — | The macOS and Xcode versions used by the export run |
| `SHA256SUMS` | Checksums of the generated files | Not committed |

Only the curated set is committed to `docs/assets/`:
`demo-app-window.png`, `demo-summary-light.png`, `demo-summary-dark.png`,
`demo-route-replay-light.gif`, and `demo-assets-provenance.txt`. There is one
committed replay GIF and one pair of summary cards.

The summary card uses the metrics-only layout. The map-inclusive layout embeds
live Apple Maps imagery, which cannot be rendered the same twice. The replay
needs a basemap and always fetches one. That basemap is Apple Maps imagery, so
the README credits Apple Maps next to the GIF. The generator does not fall back
silently. It fails when heart-rate colouring is unavailable, when a summary
card is not 1200×1600, when the light and dark cards are byte-identical, or
when the bundled runs are not the two documented workouts with routes.

The export settings live in `DemoAssetCatalog`
(`RunPlayStudio/Sources/DemoAssets/DemoAssetGenerator.swift`).

## The App-Window Screenshot

The target `RunPlayStudioDemoUITests` (`RunPlayStudioDemoUITests/Sources/DemoScreenshotTests.swift`)
captures one real app window through XCUITest. The shared scheme
`RunPlayStudioDemoScreenshots` contains only that target and the app. It is not
part of `RunPlayStudioTests`, the `RunPlayStudio` scheme, or CI;
`scripts/generate-demo-assets.sh` is the only caller of this test.

For each run the script creates an empty temporary library and removes it when
it exits. It passes the library directory to the test through `xcodebuild`'s
`TEST_RUNNER_` environment variables. The test launches the app with
`RUNPLAY_LIBRARY_ROOT` pointing at that library, so the app loads its two
bundled synthetic runs. It then waits for the app window, opens the **Charts**
tab, and attaches the screenshot to the test result. The test runner is
sandboxed and cannot write the file itself, so the script exports it as
`demo-app-window.png`.

The test pins the parts it can: `-AppleLocale en_US`,
`-AppleLanguages '(en-US)'`, `TZ=UTC`, `SWIFT_DETERMINISTIC_HASHING=1`,
`-ApplePersistenceIgnoreState YES`, and sidebar visibility `all`. It passes
`--demo-dark-appearance`, a debug-only flag that shows the app in Dark whatever
the Mac's own appearance is. It captures Charts rather than Overview so the committed
image does not depend on live MapKit map tiles or network access. Window size
and pixel scale still follow the runner's display and macOS window chrome.

XCUITest needs a logged-in macOS GUI session. The target is a local tool, not a
unit-test suite.

## Running It

```bash
./scripts/generate-demo-assets.sh
```

The output goes to `.build/demo-assets/`, which git ignores. `--output-dir`
picks another directory, resolved from the current directory. The script
resolves symlinks in existing ancestors before any creation or cleanup. It
accepts only strict descendants of the repository's real `.build/`. It also
refuses a non-empty directory it did not create.

The script runs `xcodebuild build-for-testing` for the
`RunPlayStudioDemoScreenshots` scheme into `.build/xcode`, then
`xcodebuild test-without-building` for the one screenshot test. It then launches
the built app executable with `--demo-assets`. `--skip-build` reuses that
existing `build-for-testing` product.

Requirements:

- macOS 27 with Xcode 27.2 or later selected, and a logged-in GUI session for
  the XCUITest capture.
- Network access for the MapKit replay basemap. The window screenshot and
  summary cards do not need it.
- Python 3 for realpath resolution.

The exit status is 0 on success, 1 when the curated set is over the size
budget (see below), 2 for any other failure, and 64 for a usage error.

The manually triggered **Demo Assets** workflow
([`.github/workflows/demo-assets.yml`](../.github/workflows/demo-assets.yml))
runs the script on a hosted macOS runner. It uploads everything as the
`runplay-demo-assets` artifact, kept for 30 days. To start it, go to
**Actions → Demo Assets → Run workflow** and pick a branch. It never commits.
Neither the script nor the workflow is part of CI, and nothing in CI compares
the committed media with the generator.

## Reproducibility

Every export input that shapes a pixel is fixed:

- **Data:** the bundled synthetic runs, imported by the app's importer.
- **Randomness:** the export pipeline's only random values are identifiers (the
  `UUID`s of route points, segments, and card rows). None of them reaches a
  pixel. Swift's per-process `Hasher` seed is the one seed in play, so the
  script sets `SWIFT_DETERMINISTIC_HASHING=1`.
- **Locale, language, time zone:** the card's date line follows the current
  locale and time zone. The replay HUD follows the time zone. MapKit labels
  follow the preferred language. The script passes `-AppleLocale en_US`,
  `-AppleLanguages '(en-US)'`, and `TZ=UTC`.
- **Appearance:** Light and Dark summary cards are each rendered on purpose.
  The app-window screenshot is captured in Dark appearance. The system
  appearance is never read for the export cards, so a Mac in Dark Mode renders
  the same bytes.
- **Sizes:** the cards are 1200×1600 at scale 1 and the video is 1920×1080 at
  30 fps. Both come from the export policies. The GIF is 720 px wide at 10 fps.
  The export renderer uses no window or display, so no window size or display
  scale can leak into the exports.

The headless exporter checks every pin before it renders. It refuses to start
if one is missing or if a user date-format override, such as a forced 24-hour
clock, is active. A direct launch therefore cannot quietly produce different
export pixels.

How far the results reproduce:

- **App-window screenshot:** captured from the live app, so macOS window chrome,
  display scale, font rasterisation, and the default window placement can vary
  the bytes and pixel size. Data, appearance, language, and tab are fixed.
- **Summary PNGs:** byte-identical across runs on one macOS build. Text
  rasterization can change between macOS builds, so cards rendered on different
  builds can differ without any UI change.
- **MP4s:** the frame content is fixed except for the basemap. The basemap is
  Apple Maps imagery fetched at render time, so it changes when Apple updates
  its map data. The bytes also change from run to run because the hardware H.264
  encoder does not turn identical frames into identical output.
- **GIFs:** derived from the encoded Route Replay, so they carry over the MP4's
  variation. ImageIO is part of macOS.

## The GIF Step

The debug-only headless app samples the Route Replay MP4 at 2× playback. It
encodes an infinite loop with ImageIO at 10 frames/s and writes the first frame
as a static PNG. The README uses the single Light replay GIF.

## Size Budget

Only the curated set is committed to `docs/assets/`:

- `demo-app-window.png` (about 0.4 MB)
- `demo-summary-light.png` and `demo-summary-dark.png` (about 120 KB each)
- `demo-route-replay-light.gif` (about 1.9 MB)
- `demo-assets-provenance.txt`

At most **3 MB per file** and **7 MB in total**. Generation checks the curated
set it produced and fails when it is over either limit. The replay MP4 (about
12 MB) and poster (under 1 MB) are never committed; they exist only in the
workflow artifact. Every committed byte stays in clone history. Refresh only
when the README media would visibly change.

## Refreshing docs/assets

The script never writes to `docs/assets/`, and no workflow commits. A refresh
is an ordinary reviewed change, normally in the same PR as the UI change that
caused it:

1. Run `./scripts/generate-demo-assets.sh`, or run **Demo Assets** on the PR
   branch and download `runplay-demo-assets`. The runner image decides the text
   rasterisation and window chrome. Prefer the workflow when the cards matter.
2. Copy only the curated files into `docs/assets/`:
   `demo-app-window.png`, `demo-summary-light.png`, `demo-summary-dark.png`,
   `demo-route-replay-light.gif`, and `demo-assets-provenance.txt`.
3. Open each file and look at it. The window shows the real Charts tab with
   the synthetic run. The GIF marker travels the heart-rate-coloured route and
   the progress bar fills. Both summary cards show the same run in their
   appearance. After step 4, check that the README shows the window, the GIF,
   and both summary-card variants.
4. Stage the files by name (`git add docs/assets/<file>`), commit, and push.

The media are binary and cannot be merged. Two open PRs that both change the
same asset conflict on it. Land one and regenerate the other. Adding or
renaming a committed asset changes the curated set.

## Implementation

- `scripts/generate-demo-assets.sh`: build, safe output directory, XCUITest
  capture, pinned headless render, provenance, checksums, and the size budget.
- `RunPlayStudioDemoUITests/Sources/DemoScreenshotTests.swift`: the window
  capture. The target also holds the
  [keyboard and menu checks](accessibility-audit.md#swiftui-conventions), which
  the script does not run.
- `RunPlayStudio.xcodeproj/xcshareddata/xcschemes/RunPlayStudioDemoScreenshots.xcscheme`:
  the scheme of that target.
- `RunPlayStudio/Sources/RunPlayStudioEntryPoint.swift`: the process entry
  point. In debug builds, it sends a `--demo-assets` launch to the headless
  mode.
- `RunPlayStudio/Sources/DemoAssets/`: the export specification, environment
  pins, bundled-data loading and rendering (`DemoAssetGenerator.swift`), the GIF
  and poster step (`DemoAssetReplayGIF.swift`), argument parsing and exit codes
  (`DemoAssetCommand.swift`), and the Dark window for the capture
  (`DemoDarkAppearance.swift`).
- `.github/workflows/demo-assets.yml`: the manual workflow.
