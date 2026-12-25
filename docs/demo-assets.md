# README Demo Assets

The README media come from the bundled synthetic sample runs, never from a
private library:
[`sample_run.json`](../RunPlayStudio/Resources/sample_run.json) ("Morning Park
Run") and
[`comparison_park_run.json`](../RunPlayStudio/Resources/fixtures/comparison_park_run.json)
("Morning Park Progression Run"), the same pair the app loads on first launch.
A UI test captures the app window. A debug build of the app renders the summary
cards and the replay with its own exporters.

The Morning Park Run states its timing three ways: timestamps, `elapsedSeconds`
and `speedMetersPerSecond`. The summary card follows the timestamps, and the
replay's [15-second pace](../RunPlayCore/Sources/Services/SmoothedSpeedSeries.swift) follows the
speeds. An edit must keep all three in agreement. `JSONImporterTests` and
`JSONWorkoutImporterTests` fail when they do not agree.

## The files

| File | Source | Fixed settings | Committed |
|---|---|---|---|
| `demo-app-window.png` | UI test | Charts tab, dark appearance, default window | yes |
| `demo-summary-light.png`, `demo-summary-dark.png` | summary card exporter | metrics-only layout, 1200×1600 at scale 1 | yes |
| `demo-route-replay-light.gif` | the replay MP4 | 720×405, 10 fps, 7.5 s loop at 2× playback | yes |
| `demo-assets-provenance.txt` | the last command below | macOS and Xcode versions | yes |
| `demo-route-replay-light.mp4` | video exporter | 1920×1080, 30 fps, 15 s, heart-rate route colours | no |
| `demo-route-replay-light-poster.png` | first frame of the MP4 | | no |

The committed files are in `docs/assets/`. The size budget is at most 3,000,000
bytes for each file and 7,000,000 bytes for all of them. There is a budget
because every committed byte stays in the clone history.

The summary cards use the metrics-only layout, because map imagery cannot be
rendered the same twice. The replay always needs a basemap. It is Apple Maps
imagery, so the README credits Apple Maps next to the GIF.

## Generating the media

You need macOS 27, Xcode 27.2 or later, a logged-in GUI session, and network
access for the replay's basemap. The UI test takes over the screen. Run the
commands from the repository root:

```bash
rm -rf .build/demo-assets .build/demo-window .build/demo-window.xcresult
mkdir -p .build/demo-assets

# Build the debug app and capture its window with an empty library
TEST_RUNNER_DEMO_LIBRARY_ROOT="$(mktemp -d)" xcodebuild test \
  -project RunPlayStudio.xcodeproj -scheme RunPlayStudioDemoScreenshots \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/xcode \
  -disableAutomaticPackageResolution -resultBundlePath .build/demo-window.xcresult \
  -only-testing:RunPlayStudioDemoUITests/DemoScreenshotTests/testCaptureAppWindow
xcrun xcresulttool export attachments --path .build/demo-window.xcresult \
  --output-path .build/demo-window --filter 'demo-app-window*'
mv .build/demo-window/*.png .build/demo-assets/demo-app-window.png

# Render the summary cards, the replay and the GIF
TZ=UTC SWIFT_DETERMINISTIC_HASHING=1 \
  .build/xcode/Build/Products/Debug/RunPlayStudio.app/Contents/MacOS/RunPlayStudio \
  -AppleLocale en_US -AppleLanguages '(en-US)' \
  --demo-assets render --output-dir .build/demo-assets

# Record the versions, then check the sizes against the budget
printf 'macos: %s (%s)\nxcode: %s\n' "$(sw_vers -productVersion)" \
  "$(sw_vers -buildVersion)" "$(xcodebuild -version | xargs)" \
  > .build/demo-assets/demo-assets-provenance.txt
stat -f '%z %N' .build/demo-assets/*
```

- `TEST_RUNNER_DEMO_LIBRARY_ROOT` is the library folder of the UI test. It must
  be empty, so that the app loads its bundled runs. The test runner is sandboxed
  and cannot write the screenshot itself, so the commands export the attachment.
- The renderer refuses to start without the locale, the language, `TZ` and
  `SWIFT_DETERMINISTIC_HASHING` above. It also refuses when the Mac has a
  date-format override, such as a forced 24-hour clock. Each of them would
  change the result.
- `--output-dir` must exist beneath `.build/`, which git ignores.
- `--only summary` renders only the cards and needs no network. `--only videos`
  renders only the replay and its GIF.
- The renderer fails when heart-rate colours are unavailable, or when the
  bundled runs are not the two runs above. It also fails when a card is not
  1200×1600, or when both cards are identical.

## How far the results reproduce

- **Window screenshot:** window chrome, display scale and font rasterisation
  follow the Mac.
- **Summary cards:** byte-identical across runs on one macOS build. Text
  rasterisation can change between builds.
- **Replay and GIF:** the basemap changes when Apple updates its map data, and
  the H.264 encoder does not write the same bytes twice.

## Refreshing docs/assets

Refresh the media only when they would visibly change, in the same PR as the UI
change that caused it.

1. Generate the media. Copy only the files marked "yes" above into
   `docs/assets/`.
2. Open each file and look at it. The window shows the Charts tab with the
   synthetic run. The GIF marker travels the coloured route and the progress bar
   fills. Both cards show the same run.
3. Stage the files by name, commit, and check the README.

The files are binary and cannot be merged. When two open PRs change the same
file, land one and regenerate the other.

## Implementation

- `RunPlayStudioDemoUITests/Sources/DemoScreenshotTests.swift`: the window
  capture, in the scheme `RunPlayStudioDemoScreenshots`. It captures Charts and
  not Overview, so the image holds no map tiles. The target also holds the
  [keyboard and menu checks](accessibility-audit.md#swiftui-conventions). It is
  not part of `RunPlayStudioTests`, the `RunPlayStudio` scheme or CI.
- `RunPlayStudio/Sources/DemoAssets/`: the headless mode, in debug builds only.
  `DemoAssetCatalog` in `DemoAssetGenerator.swift` holds the export settings.
