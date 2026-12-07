# RunPlay Studio — Demo Script

This page is a 3–5 minute walkthrough of the core capabilities of RunPlay
Studio. It uses the bundled synthetic demo runs. Use only the bundled runs for
a public demo.

## Prerequisites

- macOS 26.0+
- A newer Xcode than 26.6 to run from the IDE (the app builds only through
  `RunPlayStudio.xcodeproj`, and the Xcode 26.6 IDE cannot build its local
  package; see [verification](verification.md#validation))
- Clone the repository and build:

```bash
git clone https://github.com/shenghaoc/runplay-studio.git
cd runplay-studio
open RunPlayStudio.xcodeproj
```

Select the **RunPlayStudio** scheme, choose **My Mac**, and press **⌘R**.

With an empty library, the app shows the two bundled synthetic demo runs.

## Demo flow

1. **Overview.** Select a run. The **Overview** tab shows the route map and
   the summary. Point out **Elapsed**, **Active**, and **Pace**. Elapsed
   includes recording gaps. Active and Pace exclude them.
2. **Route replay.** Use the map's pitch toggle to switch the same route
   between 2D and 3D. Start the replay with the play button (Space), then click
   **Fit Route** to restore the route framing.
3. **Charts and segments.** In the **Charts** tab, click or drag on a chart to
   seek the replay. In the **Segments** tab, click a segment to seek to it.
4. **Comparison.** Click **Compare** in the toolbar and choose the other
   bundled run in **Compare With**. Show the summary deltas, the split
   comparison, and the distance slider that moves the "P" and "C" markers.
   Click **End Comparison** to leave comparison mode.
5. **Export.** Open the **Export** menu and show the formats. All exports are
   local files.
6. **Privacy.** The app is local-only: no cloud, no analytics, no telemetry,
   no account, and no AI API.

## Packaged demo

[`scripts/package-demo.sh`](../scripts/package-demo.sh) builds the unsigned
demo app (`RunPlayStudio.app` and `RunPlayStudio.app.zip`, in
`.build/artifacts` by default). The README media come from
[`scripts/generate-demo-assets.sh`](../scripts/generate-demo-assets.sh). See
[demo assets](demo-assets.md).
