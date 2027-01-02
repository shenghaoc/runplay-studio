# README Demo Assets

The README media come from the bundled synthetic sample runs, never from a
private library:
[`sample_run.json`](../RunPlayStudio/Resources/sample_run.json) ("Morning Park
Run") and
[`comparison_park_run.json`](../RunPlayStudio/Resources/fixtures/comparison_park_run.json)
("Morning Park Progression Run"), the same pair the app loads on first launch.
A UI test captures the app windows. The summary cards and the replay are
exported from the app by hand.

Both runs are invented. Their routes are two different loops on the drives of
Golden Gate Park in San Francisco. The waypoints were plotted by hand and
adjusted by eye on a map; no geometry was exported from a map service or taken
from a recorded run. The Morning Park Run is an easy run at an even pace. The
Morning Park Progression Run gets faster with each kilometre.

Each run states its timing three ways: timestamps, `elapsedSeconds` and
`speedMetersPerSecond`. The summary card follows the timestamps, and the
replay's [15-second pace](../RunPlayCore/Sources/Services/SmoothedSpeedSeries.swift) follows the
speeds. An edit must keep all three in agreement, and
`distanceFromStartMeters` must be the distance that the app computes from the
coordinates. `JSONImporterTests` and `JSONWorkoutImporterTests` fail when these
values do not agree, or when a run opens with an analysis note.

## The files

| File | Source | Fixed settings | Committed |
|---|---|---|---|
| `demo-app-window.png` | UI test | Overview tab with the heart-rate route, replay at 45%, Light, 1400×880 pt window | yes |
| `demo-compare-window.png` | UI test | comparison of the two runs by distance, at 87%, Light, 1400×850 pt window, scrolled to its end | yes |
| `demo-summary-light.png`, `demo-summary-dark.png` | the PNG summary export of the Morning Park Run | metrics-only layout, 1200×1600 at scale 1 | yes |
| `demo-route-replay-light.gif` | the video export of the Morning Park Run, converted to a GIF | 720×405, 10 fps, 7.5 s loop at 2× playback, heart-rate route colours | yes |
| `app-icon-light.png`, `app-icon-dark.png` | `RunPlayStudio/AppIcon.icon`, exported with Icon Composer | macOS, Default and Dark, 256×256 at scale 1 | yes |
| `demo-assets-provenance.txt` | a command below | macOS and Xcode versions | yes |

The committed files are in `docs/assets/`. The size budget is at most 3,000,000
bytes for each file and 7,000,000 bytes for all of them. There is a budget
because every committed byte stays in the clone history.

The summary cards use the metrics-only layout, because map imagery cannot be
rendered the same twice. The app has no command that renders the cards or the
replay: [export them from the app](#generating-the-media), and convert the video
to the GIF with a tool of your choice. The windows and the replay show Apple Maps imagery, so
the README credits Apple Maps next to each of them.

## Generating the media

You need macOS 27, Xcode 27.2 or later, a logged-in GUI session, and network
access for the maps. The screen must be at least 1512×982 pt, on a Retina
display. The UI test takes over the screen, and macOS can ask you to approve UI
automation. Run the commands from the repository root:

```bash
rm -rf .build/demo-assets .build/demo-window .build/demo-window.xcresult
mkdir -p .build/demo-assets

# Build the debug app and capture its windows with an empty library
TEST_RUNNER_DEMO_LIBRARY_ROOT="$(mktemp -d)" xcodebuild test \
  -project RunPlayStudio.xcodeproj -scheme RunPlayStudioDemoScreenshots \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/xcode \
  -disableAutomaticPackageResolution -resultBundlePath .build/demo-window.xcresult \
  -only-testing:RunPlayStudioDemoUITests/DemoScreenshotTests
for name in demo-app-window demo-compare-window; do
  xcrun xcresulttool export attachments --path .build/demo-window.xcresult \
    --output-path ".build/demo-window/$name" --filter "$name*"
  mv ".build/demo-window/$name"/*.png ".build/demo-assets/$name.png"
done

# Record the versions
printf 'macos: %s (%s)\nxcode: %s\n' "$(sw_vers -productVersion)" \
  "$(sw_vers -buildVersion)" "$(xcodebuild -version | xargs)" \
  > .build/demo-assets/demo-assets-provenance.txt

# Open the app with a new, empty library, so that it loads the bundled runs
open -n --env RUNPLAY_LIBRARY_ROOT="$(mktemp -d)" \
  .build/xcode/Build/Products/Debug/RunPlayStudio.app
```

Export the two summary cards and the replay video from that window. Save the
cards and the GIF in `.build/demo-assets` under the names in the table. Then
check all the sizes against the budget:

```bash
stat -f '%z %N' .build/demo-assets/*
```

- `TEST_RUNNER_DEMO_LIBRARY_ROOT` is the folder for the libraries of the UI
  test. Each launch makes a new, empty library in it, so that the app loads its
  bundled runs. The test runner is sandboxed and cannot write the screenshots
  itself, so the commands export the attachments.

## How far the results reproduce

- **Window screenshots:** they differ between runs. The map tiles and labels
  come from Apple Maps and change with its data, and MapKit can place labels
  differently. Window chrome, display scale and font rasterisation follow the
  Mac.
- **Summary cards:** text rasterisation can change between macOS builds.
- **Replay and GIF:** the basemap changes when Apple updates its map data, and
  the H.264 encoder does not write the same bytes twice.

## Refreshing docs/assets

Refresh the media only when they would visibly change, in the same PR as the UI
change that caused it.

1. Generate the media. Copy only the files marked "yes" above into
   `docs/assets/`.
2. Open each file and look at it. In both windows the map has its tiles, the
   Apple Maps logo is readable, and no title or control is cut off. The main
   window shows the whole route with the replay marker on it. The comparison
   shows both whole routes, and the legend is above the map. The GIF marker
   travels the coloured route and the progress bar fills. Both cards show the
   same run.
3. Stage the files by name, commit, and check the README.

The files are binary and cannot be merged. When two open PRs change the same
file, land one and regenerate the other.

## Implementation

- `RunPlayStudioDemoUITests/Sources/DemoScreenshotTests.swift`: the window
  captures, in the scheme `RunPlayStudioDemoScreenshots`. Before a capture it
  waits until the map has its tiles and has stopped changing. The
  target also holds the
  [keyboard and menu checks](accessibility-audit.md#swiftui-conventions). It is
  not part of `RunPlayStudioTests`, the `RunPlayStudio` scheme or CI.
