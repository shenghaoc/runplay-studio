---
name: RunPlay Studio
description: A native macOS post-run 2D/3D route replay and analysis app for runners.
colors:
  primary-blue: "#0A84FF"
  comparison-orange: "#FF9F0A"
  energetic-green: "#30D158"
  alert-red: "#FF453A"
  soft-purple: "#BF5AF2"
  warm-yellow: "#FFD60A"
  duration-ice: "#64D2FF"
  pace-sky: "#409CFF"
typography:
  section-headline:
    fontFamily: "SF Pro Text, system-ui"
    fontSize: "headline"
    fontWeight: 600
  metric-value:
    fontFamily: "SF Pro Text, system-ui"
    fontSize: "callout"
    fontWeight: 600
  metric-label:
    fontFamily: "SF Pro Text, system-ui"
    fontSize: "caption"
    fontWeight: 500
  compact-label:
    fontFamily: "SF Pro Text, system-ui"
    fontSize: "caption2"
    fontWeight: 500
rounded:
  sm: "6pt"
  md: "8pt"
  lg: "12pt"
spacing:
  xs: "2pt"
  sm: "4pt"
  compact: "6pt"
  inner: "8pt"
  component: "12pt"
  section: "16pt"
  generous: "20pt"
  major: "24pt"
components:
  button-primary:
    backgroundColor: "{colors.primary-blue}"
    textColor: "#FFFFFF"
    rounded: "{rounded.md}"
  metric-display:
    backgroundColor: "transparent"
    textColor: "inherit"
  card-panel:
    backgroundColor: "ShapeStyle.background"
    rounded: "{rounded.md}"
---

# Design System: RunPlay Studio

## 1. Overview

**Creative North Star: "The Cartographer's Desk"**

RunPlay Studio is a precision instrument for runners who take their data seriously. It is closer to a cartographer's workstation than to a fitness app. The interface is clean and analytical. A map dominates the visual field, and metrics surround it with a semantic purpose. All chrome serves data comprehension. Question every pixel of decoration.

The system is **flat and tonal**. Depth comes from native adaptive surfaces, not from decorative shadows. Generous spacing and restrained backgrounds separate the surfaces. Color is vibrant but never gratuitous. Each hue has a specific semantic role, and no color appears without meaning.

This system rejects the Strava/Garmin aesthetic: no dark/black-heavy schemes, no social feeds, no gamification badges, no motivational copy. The vibe is "field notebook meets DAW": a tool that disappears so that the data can speak.

**Key Characteristics:**
- Map-centric layout with metrics as supporting context
- Semantic color: every hue maps to a specific data type or action
- Flat tonal depth via native backgrounds and light tints of a semantic color
- System-native typography (SF Pro) — no custom fonts
- Monospaced digits on all metric values for precise comparison
- Vibrant but controlled palette — one small, fixed set of semantic colors, on icons, lines and markers rather than on numbers

## 2. Colors

The palette is vibrant and semantic. Each color tells something about the data it represents. No color appears only for decoration.

### Primary
- **Run Blue** (#0A84FF): The primary brand color. It marks the primary route polyline, key interactive elements, distance icons and charts, and primary action buttons. It is the dominant accent of the system.

### Secondary
- **Comparison Orange** (#FF9F0A): The comparison/secondary accent. It marks comparison route overlays, speed metrics, split indicators, pauses, and chart drag indicators. It is visually distinct from blue and stays warm and energetic.

### Tertiary
- **Energetic Green** (#30D158): Better deltas (such as a faster pace), elevation, start markers, success states. Signals improvement and upward movement.
- **Alert Red** (#FF453A): Heart rate metrics, finish markers, worse deltas, destructive actions. High-impact, used sparingly.
- **Soft Purple** (#BF5AF2): Elevation loss, descent segments, cadence. Cooler and calmer than the other accents.
- **Warm Yellow** (#FFD60A): Current position marker, caution states, power metric accent. High visibility; as a background, only a light tint behind a caution banner.

### Neutral
- **Duration Ice** (#64D2FF): Duration metrics. A lighter, cooler blue distinct from the primary.
- **Pace Sky** (#409CFF): Pace metrics. Sits between primary blue and duration ice on the blue ramp.

### Named Rules
**The Semantic-Only Rule.** Every color in the palette maps to a specific data type or UI role. Never introduce a new color without defining its semantic purpose. Decorative accent colors are prohibited.

**The Neutral-Number Rule.** Metric numbers use `.primary` in the run header, the live metrics panel, the replay controls, the route detail, the split tables, the Compare tables and the exported summary card. In a sidebar row, they use `.secondary`. The color sits on the icon, chart line, route or marker beside them. In Compare, a blue or an orange dot in the column header names the run, and a blue 1 or an orange 2 beside the result names the faster run. The words faster and slower tell better from worse, and the icon beside a split's delta repeats it in green or red.

**The One-Accent-Per-Screen Rule.** Primary blue dominates. Secondary orange appears only for its listed uses. Tertiary colors appear only when their semantic data type is present. No rainbow dashboards.

## 3. Typography

**Display Font:** SF Pro Rounded (system, with `.rounded` design modifier)
**Body Font:** SF Pro Text (system, default design)
**Mono Digits:** Applied via `.monospacedDigit()` on all metric values

**Character:** Clean, native, unpretentious. The system font is at home on macOS and does not draw attention to itself. The rounded design on large metrics adds warmth and keeps precision. Monospaced digits align numbers for scannable comparison.

### Hierarchy
- **Large Metric** (.title3, rounded, semibold): The run header's values. The export card also uses the rounded design, at its own fixed sizes.
- **Section Headline** (.headline, semibold): Panel titles, section headers. Secondary color.
- **Metric Value** (.callout, semibold, monospaced): Data values in badges and cards. Primary color.
- **Table Value** (.body, monospaced): All columns of a main table, such as All Runs, Records and the splits. Primary color.
- **Metric Label** (.caption, medium): Labels beside or beneath metric values. Secondary color.
- **Compact Metric** (`caption`, medium): Tight-space values in comparison badges and sidebar rows.
- **Compact Label** (`caption2`, medium): The smallest text tier — sidebar metadata, pill labels, chart axis labels.

## 4. Elevation

The system uses **flat tonal layering**. Native adaptive backgrounds, not decorative shadows, show depth:

- **Panel Background:** `.background` — native grouped surface for panels.
- **Card Background:** `.background.secondary` — subtly separated card surfaces.
- **Overlay Background:** `.regularMaterial` or `.ultraThinMaterial` — legends and controls on a map or chart.

All surfaces are flat at rest. No component has a shadow. This keeps the interface clean and content-first: the data, not the chrome, defines the visual weight.

## 5. Components

### Buttons
- **Primary:** `.borderedProminent` style, which follows the system accent color. Large control size for the CTA (empty state import).
- **Toolbar:** System toolbar buttons with SF Symbols. Icon + label in compact form.
- **Follow Runner, on the map:** Off: primary text on `.regularMaterial`. On: the capsule fills with the primary text color, and the text takes the window background color.
- **Destructive:** System red role for delete actions. A dialog confirms each deletion.
- **Shape:** Rounded rect, 8pt radius (system default for `.borderedProminent`).

### Metric Display
The core data atom: label + value + optional icon. Only the icon has the semantic color.
- A vertical stack, icon above value above label, in compact contexts such as the live metrics panel.
- Value text always uses `.monospacedDigit()` for precise comparison.
- Labels use the secondary foreground style, in the case of the text: no `.textCase(.uppercase)`. Text never uses the tertiary or quaternary style, because it is too faint to read at these sizes. A decorative icon or separator may.
- No small heading above a title that repeats where the user is ("WORKOUT", "COMPARE").
- The window title names the page; the page does not repeat it. A count of runs or routes is the window subtitle. A page of one run has the name of the run as its title, although its header also names the run: the Window menu and Mission Control show only the title.
- A page has at most one sentence of explanation, above its filters. Filters start at the leading edge.
- Text beside an icon starts at the same place in each row: use `Label` in a `List`.

### Cards / Panels
- **Corner Style:** 12pt radius for panels, 8pt for cards, 6pt for badges and tags.
- **Background:** The panel and card backgrounds of [Elevation](#4-elevation). They adapt automatically to the system appearance.
- **Border:** Usually none. Selectable items, such as segments, laps and record history, are rows in a native `List` or `Table`, which draws their selection.
- **Internal Padding:** 8–12pt (inner to component scale).

### Navigation
- **Sidebar:** Native `.sidebar` list style. Library destinations and bounded workout rows share one selection. Library lists **All Runs**, **Personal Heatmap**, **Trends**, **Records**, and **Routes**. Workout lists use capped **Favourites** and **Recent** sections (plus **Selected Run** when necessary), not the full library. Each row has one leading symbol, one title line, and one compact metadata line. The title line ends with the short date of the run, as in Mail; the name is cut first. A run from the past 12 months shows its day and month; any other run shows a numeric date with the year.
- **All Runs:** The system search field in the window toolbar, with the selected tags as search tokens, compact filter/sort controls, and a `Table` of lightweight columns (favourite, date, name, tags, distance, active pace, elapsed, source, device). The date, name, distance, active pace and elapsed headers sort the table; they show and set the same sort as the Sort menu. A missing value shows an em dash or "Unavailable", not a fake zero. A system `.inspector` holds the name, notes, tags and source of the selected run; it starts closed. In a window under 900 pt it hides the sidebar, so the table keeps its date and name columns.
- **Same-named runs:** A date tells them apart, never a number: a number would change with each import. The run header, the primary run in Compare and the legend above the Compare map show the date and start time in secondary text under the name. Each entry of the **Compare With** menu shows name, date, start time and distance. The menu has the order of the sidebar. The open run keeps its place in the menu, marked "(open run)", but cannot be chosen. A run without a date shows none.
- **Part of a longer run:** When Route-Aware compares the shorter run with a part of the longer one, the status line says which part, for example "Matched 0.00 to 4.00 km of the longer run". A refused pair shows the real reason and a button that switches to Distance.
- **Tab Bar:** Horizontal picker for workout detail tabs (Overview, Charts, Splits, Segments).
- **Toolbar:** Primary action buttons (Compare, Export) in the toolbar, not inline.

### Window and session behavior

- **Main window:** A stable-ID SwiftUI `Window` gives one coordinated
  workspace. `RunPlayStudioApp` owns the `AppState`.
  `ContentView` receives it and never creates production root state.
- **Native frame restoration:** macOS owns close, minimise, zoom, full-screen,
  placement, and frame restoration. Only a new window uses the display-aware
  default near 1200×800. The minimum content size is 720×500.
- **Presentation continuity:** SwiftUI scene and app storage restore only the
  selected workout, the workout-detail tab, the All Runs inspector, and sidebar
  visibility.
  The library store stays authoritative for library organisation.
- **Transient state:** The app does not restore the workspace destination,
  queries, filters, comparison, replay position, sheets, alerts, editors, active
  operations, map/cache data, query results, or table selections. Replay pauses
  when the window becomes inactive or closes.

### Import screen

Strava archive, Apple Health, multi-session FIT and Garmin Connect import share one sheet: the
number of new runs as its heading, the file name, one row for each nonzero count
(already imported, possible duplicates, could not be read), and a footer with
Cancel and Import. It has no table, search or checkboxes. The progress and the
report replace the counts in place; they do not open a second sheet. For Garmin
Connect, the same sheet first asks for the API key and the start date. The
progress bar is determinate, because the number of new runs is known.

### Empty State
`ContentUnavailableView` on the native workspace background, with two large buttons. **Import File** uses `.borderedProminent`; **Import Strava Archive** uses the default style.

### Route Replay Video Export
Fixed **1920×1080** landscape H.264 MP4 at **30 fps** (15 / 30 / 60 second presets).
Offline renderer: static top-down MapKit basemap, segmented route, start/finish
markers, moving current-position marker, and a metrics HUD (elapsed, active,
distance, pace, HR/elevation with truthful unavailable placeholders,
gap/movement state, progress). The Light and
Dark palettes are explicit. The renderer compresses the source elapsed timeline
into the selected video length. Timing does not depend on machine speed or live
replay.
A **Map imagery via Apple Maps** badge sits bottom right, level with the
progress caption, on every frame and on the poster.
The header, the metrics panel, and the footer row are SwiftUI views
(`VideoPanelRenderer`). The caption and the badge are one image, the footer
row. A panel is drawn again only when its content, size or style changes. The
marker and the progress bar are drawn for each frame.
An unavailable metric route colour falls back to Solid. A video is thus never
labelled with a colour mode that it cannot draw. During encoding, the
configuration controls are disabled and the footer button becomes
**Cancel Export**. A finished video replaces the poster under the heading
**Finished Video**, in AVKit's player with Apple's own controls. It does not
start by itself. Changing an option discards the video and brings the poster
back. An encode or save failure offers **Try Again…**. A cancelled
or failed export leaves no partial destination file. The app also deletes its
`runplay-video-*` temporary file, but it ignores an error from that deletion.
The temporary file can thus remain when the deletion fails.

### PNG Summary Export Card
Fixed **1200×1600** canvas for offline sharing. The card uses **explicit Light and Dark export
palettes** (never the ambient window background). Map-inclusive hierarchy:

1. Branding, title, date, source
2. Static Apple Maps basemap with composited route + start/finish
3. Route-color legend when Pace, Heart Rate, Power or Elevation is active
4. Primary metrics
5. Compact key segments (up to 3) and splits (up to 5)
6. Privacy/map note

The metrics-only layout keeps up to 5 segments / 10 splits. Typography uses larger
inline system sizes that suit the fixed canvas. Route metric hex stops match
the live map palettes.
The card draws start and finish markers, never a replay marker. A workout with
no usable route has Include Map off and unavailable. Cancelling generation
shows no error alert.

## 6. Do's and Don'ts

### Do:
- **Do** use Run Blue (#0A84FF) only for the uses listed in [Colors](#2-colors). Its rarity on screen gives it meaning.
- **Do** use monospaced digits on all metric values so numbers align for scannable comparison.
- **Do** use semantic metric colors consistently on icons, charts and routes: distance=blue, pace=sky, speed=orange, elevation=green, heart rate=red, cadence=purple, power=yellow.
- **Do** keep single-workout route metric palettes sequential and relative to the workout. Never imply personalised HR zones. Comparison stays blue/orange, and heatmap density colors stay separate.
- **Do** use native adaptive surfaces and restrained semantic tints for separation — never decorative shadows.
- **Do** keep the map as the dominant visual element. Metrics support the map, not the reverse.
- **Do** resolve export Light/Dark colors explicitly, so that the system appearance at render time does not change the PNG output.
- **Do** prefer native SwiftUI components and SF Symbols over custom-drawn equivalents.
- **Do** use the system text styles, not fixed point sizes, in the app's views. Only the fixed-size export card sets sizes itself.
- **Do** route menu commands through focused action bundles, and write each title, shortcut and help text at its button in `WorkoutViewCommands`. The menu bar is the list of shortcuts.
- **Do not** announce replay ticks or continuous progress; announce only deliberate state changes.
- **Do** provide chart descriptors, map summaries, and non-colour identity for comparison (P/C text) when Differentiate Without Colour is enabled.

### Don't:
- **Don't** look like Strava or Garmin — no dark/black-heavy schemes, no social feeds, no gamification badges, no leaderboard aesthetics.
- **Don't** introduce decorative colors. Every color maps to a data type or UI role. No "accent for accent's sake."
- **Don't** use shadows for depth. The system is flat and tonal. Use native adaptive backgrounds instead.
- **Don't** use gradient text (`background-clip: text` equivalent). Solid semantic colors only.
- **Don't** use side-stripe borders greater than 1pt as decorative accents on cards or panels.
- **Don't** add gamification language ("You crushed it!", "New record!", streaks, challenges).
- **Don't** clutter the interface with social features — no sharing buttons, follower counts, kudos, or community feeds.
- **Don't** use custom fonts. SF Pro (system) is the only typeface. The rounded design modifier is for large metrics and the export card only.

## Tags and smart collections

- Tag chips show the **name** with a finite supplemental color token (not RGB freeform).
- All Runs table Tags column shows up to three chips plus `+N`; untagged shows `—`.
- Smart Collections appear as a bounded sidebar section (cap 8) with overflow management.
- Active collection chrome shows Modified, Revert, and Update Collection (never silent save).
