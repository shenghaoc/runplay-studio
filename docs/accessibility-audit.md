# Accessibility conventions — RunPlay Studio

This document describes the durable keyboard and accessibility contract.

## Command architecture

Focused scene values publish action bundles from the active workspace:

| Bundle | Source | Menu |
|--------|--------|------|
| `AppWorkspaceActions` | `ContentView` | File import, Library destinations |
| `ReplayActions` | `WorkoutDetailView` | Replay |
| `ElevationActions` | `WorkoutDetailView` | Workout → Correct Elevation, Use Recorded Elevation |
| `LibraryActions` | `WorkoutLibraryView` | Find, Edit Tags |
| `MapActions` | Map / Heatmap / Comparison map | Fit, 2D/3D; Route Color, Follow Runner and Open in Maps (single-workout map only) |
| `ExportActions` | `ContentView` workout workspace, relayed to `ExportView` | File → Export |
| `workoutTabSelection` | `WorkoutDetailView` | Workout tabs |

`WorkoutViewCommands` (`RunPlayStudio/Sources/Views/WorkoutViewCommands.swift`)
declares every menu command with its title, shortcut and help text. The menu
bar lists the menu shortcuts; the app has no separate shortcut sheet. Local
shortcuts, such as the bare arrows on the replay buttons, are described under
the key rules below.

`ExportView` sits in the window toolbar. A focused scene value published from
a toolbar item does not reach the menu bar's `Commands`. The workout
workspace therefore publishes `ExportActions` that post to an
`ExportCommandRelay`. `ExportView` performs each request through the same path
as its pull-down. It reports its asynchronous MP4 eligibility back to the relay.

The NotificationCenter fallback stays only for the Library menu's destinations,
for when scene focus is cleared after the main window reopens.

## Shortcut-conflict analysis

- **⌘N / ⌘O / ⌘S / ⌘W / ⌘Q / ⌘,**: left to system/document defaults; not rebound.
- **⌘+/-**: not bound; MapKit zoom steppers own zoom.
- **Space**: menu command. macOS does not deliver it to the menu while a text
  field or text editor is first responder. The sidebar, the splits and laps
  tables and the Segments list take the key themselves while they have focus
  (`playsReplayWithSpace()`), because it does not reach the menu from them.
- **Bare arrows**: not global. Tables, lists, sliders, and text retain native
  behaviour. Frame step uses local shortcuts on replay buttons.
- **Escape / Delete**: not global. Escape in the All Runs search field is the
  system search field's own key. Delete deletes only one eligible selected
  persisted workout from the table context. In a field of the All Runs
  inspector it deletes text.
- **⌘Z / ⇧⌘Z**: the system Undo and Redo items. They take back and repeat a
  change to a run's name, notes, tags or favourite mark, a merge of two routes,
  and the removal of a run from its route. A deletion is not undone. While a text field or the search field has focus, they act on its
  text, as in every Mac app. The fields of the All Runs inspector have an undo
  history of their own, so there they never reach a change to a run.
- **⌃⌘I**: Show or Hide Inspector in the View menu, from SwiftUI's
  `InspectorCommands`. It is disabled outside All Runs. The system owns it.
- **⌘E / ⌘⇧E**: bound to Summary Card and Route Replay export. The app has no
  Find panel, so the standard "Use Selection for Find" (⌘E) is not displaced.
- **⌥⌘0 – ⌥⌘4**: Route Color modes. The Option modifier makes them distinct
  from Fit Map (⌘0) and Workout tabs (⌘1 – ⌘4).
- **Toggle 2D/3D**: stays keyboard reachable through the native View menu.
  It has no global chord on purpose, because ⌘⌥D belongs to the system Dock.
- **Follow Runner**, **Open in Maps** and **Map Style**: in the View menu,
  without a chord. The map has the same three controls, with labels, hints
  and, where they have one, values for VoiceOver.

## Focus management

- All Runs search is the system search field of the window toolbar
  (`.searchable`); Command-F focuses it through `.searchFocused`. The tags of
  the Tags filter are tokens in the field, each with the tag's name as its
  label, and the field suggests the other tags.
- **Edit Details…** selects the run, opens the All Runs inspector and focuses
  the name field. Return saves the name and gives up the focus. The name and
  the notes are also saved when the focus leaves the field, another run is
  selected, the inspector closes or the app quits. A text that is not valid
  stays in its field with the reason below the notes, and is not saved. A save
  that fails shows its reason there too, or in an alert that names the run when
  the inspector no longer shows it. The text is back when the run is selected
  again, until the app quits. In the notes, Tab types a tab, as in every
  text view; ⌃Tab and ⌃⇧Tab leave the field.
- Sheets use `.keyboardShortcut(.defaultAction)` / `.cancelAction` where primary
  and dismiss actions exist.
- The import screen and PNG export keep progress as a single status element. They
  do not move VoiceOver focus on each percentage tick.
- Descendant sheet/alert hosts publish
  `CommandBlockingPresentationPreferenceKey`. `ContentView` folds that into
  `sheetPresentationActive`. Background workspace shortcuts therefore disable
  for tag, collection, export, help, archive, importer, and error
  presentations. The All Runs inspector is no such presentation and leaves them
  enabled.

## Replay keyboard behaviour

`ReplayController` / `PlaybackEngine` support:

- `seekBySeconds(_:)` with timeline clamping
- `slower()` / `faster()` over `speedOptions`
- `restart()` → stop at beginning, paused
- Replay commands disable when the selected workout has no playable GPS
  timeline.

Deliberate announcements: play, pause, restart, end reached, speed change.
Timer ticks never announce.

## Sidebar and All Runs

- Section destinations expose labels and selection via native list semantics.
- All Runs table columns expose concise values. A missing device uses
  “unavailable” wording, not a silent zero.
- Result count is near the heading (`resultSummary`).
- A custom date range is edited in a row under the controls, not in the
  Filters menu, where a `DatePicker` is drawn as a disabled item. "From" is
  a date picker named "Custom range start". "To" is a checkbox beside a date
  picker named "Custom range end"; with the checkbox off the range has no
  end.
- Tag chips combine into tag names. Overflow uses the full tag list in the
  combined accessibility label.
- Mixed bulk-tag state speaks “Mixed”, not colour alone.

## Tags and smart collections

- Manage Tags / Edit Tags / Smart Collection sheets keep cancel and default
  actions.
- Collection Modified badge has an explicit accessibility label.
- The Organise menu is reachable without the pointer.

## Workout detail

- Header metrics use separate label/value/hint accessibility elements.
- Tab picker retains shortcut help in control help strings.
- Replay dock exposes timeline slider value, play state, speed, distance.
- Splits vs recorded laps remain distinguishable with mode accessibility labels.
- Segments expose type, range, value, selection, and seek action.

## Chart accessibility

- `ChartAccessibilityModel` builds summary text (range, average orientation,
  current value, gap count).
- `MetricChartDescriptor` implements `AXChartDescriptorRepresentable` with
  bounded, separately emitted continuous regions. Thus audio graphs do not
  bridge recording gaps.
- Series aggregates and descriptor samples rebuild only when the selected
  metric or route data changes. Replay ticks update only the current value.
- Keyboard seek: Jump to distance field, stepper, and VoiceOver custom actions
  “Seek earlier” / “Seek later” (±100 m).

## Map and heatmap summaries

- Route map accessibility value: distance, segments, start/finish, replay
  position, colour mode, coverage.
- Each workout, comparison, or heatmap map exposes its analytical summary once.
  Decorative siblings and child map content do not duplicate the same long
  VoiceOver value.
- The metric legend combines numeric ends and direction text.
- The comparison summary uses Primary P / Comparison C text identity. When
  Differentiate Without Colour is on, the legend shows P/C symbols.
- Heatmap summary: included runs, distance, max overlap, cell sizes, date
  filter, minimum repeats. Cells are not individual VoiceOver elements.
- The route progression chart carries an `AXChartDescriptor`. Member rows read
  name, date, pace and "representative". The Routes view and its view model
  post no announcements.

## Comparison accessibility

- The distance slider and metrics row expose selected distance and deltas.
- The legend is above the map. It speaks the whole name, date and start time of
  each run, also when a long name is cut on screen.
- Warnings retain symbol + text.
- End Comparison / Compare runs toolbar controls use clear spoken names.
- The comparison alignment picker announces Distance vs Route-Aware.
  Route-Aware summaries include quality, coverage, matched progress, mapped
  distances, and spatial separation. When the shorter run is matched to a part
  of the longer one, the status also says which part. They do not expose
  individual DTW anchors.

## Import / export

- File and Strava import remain on File menu and empty states.
- Operation overlays expose combined accessibility labels.
- Archive sheet phases keep candidate table, progress, and report primary
  actions. Cancellation and completion paths are keyboard reachable.
- PNG export preview remains one coherent accessibility description (existing
  view-model label tests).
- Video export exposes full duration names, appearance and route-colour labels,
  one coherent poster summary, frame-count progress, and explicit completed,
  failed, cancelling, and cancelled status. The text in the video frames is
  drawn by SwiftUI in fixed Light and Dark colours; the credit's contrast is
  tested over a black and a white map. The finished video plays in AVKit's
  player, whose controls Apple labels. The native default and cancel
  actions remain keyboard reachable.

## Dynamic announcement policy

Announce: library/import/export phase completions, heatmap ready, query result
publication (once per distinct count), comparison enter/exit, deliberate replay
state changes, and successful tag/collection updates. App-owned view models
share one retained, injectable `AccessibilityAnnouncementPolicy`.

Never announce: replay ticks, map camera motion, every progress percent,
per-keystroke search.

## Reduce Motion

- Map fit and pitch updates skip animation when Reduce Motion is enabled.
- Empty-state decorative animation respects the environment.
- Replay content stays available. The motion of the route marker is the product.

## Differentiate Without Colour

- Comparison legend shows P/C text markers under the system setting.
- Tag assignment uses checked / unchecked / mixed states with symbols and spoken
  values.
- Metric legends include numeric bounds and direction words.

## Increased Contrast and Reduce Transparency

- Controls use system semantic colours and `AppDesign` tokens.
- Map overlays use `.regularMaterial` / `.ultraThinMaterial`. Thus Reduce
  Transparency hardens materials through the system, not through custom
  hardcoded fills.

## SwiftUI conventions

- An icon-only button built from a bare `Image(systemName:)` gets both
  `.help()` and `.accessibilityLabel()`. A `Label`-based button already exposes
  its title. Do not repeat it in `.accessibilityLabel()`.
- Users meet buttons in empty states, overlays and recovery banners without
  their surrounding context. Give each a contextual `.help()`, and an
  `.accessibilityLabel()` where the title alone is ambiguous. Share one control
  when the same recovery action appears in several states.
- An empty state offers the action that resolves it inline, such as an import
  button.
- A clickable custom view is a `Button` with `.buttonStyle(.plain)`, not
  `.onTapGesture`. Thus it takes Tab focus and Space/Return.
- A required-name Create or Save control is disabled while the trimmed name is
  empty, on the same control that owns `.defaultAction`. Create and inline Edit
  keep separate drafts.
- A borderless `Menu` with its own `.accessibilityLabel` puts the name of its
  label's SF Symbol in AXDescription; use
  `DecorativeMenuSymbol.image(systemName:)` for that icon. A toolbar menu does
  not, and uses a plain `systemImage`. `MenuAccessibilityTests` checks both on
  the running app.
- A `Menu` with its own `.accessibilityLabel` puts the same label on its label
  view too (see the `PersonalHeatmapView` route filter).
- Name each picker from one source. A picker with a visible label gets no
  `.accessibilityLabel`. Use `accessibilityLabel(_:isEnabled:)` when the label
  comes and goes. Omit the label view instead of using `labelsHidden()`.
- A selectable menu row is a `Toggle`, so the menu draws the check mark and
  reports `AXMenuItemMarkChar` (see `WorkoutRouteColorMode.menuCheck`).

Verify AX behaviour with the Item Chooser or an AX attribute dump on a built app
bundle. SwiftUI modifiers do not always reach the native menu button.

Real key presses and the accessibility output of menus exist only in the
running app. `RunPlayStudioDemoUITests` checks them with XCUITest, which takes
over the screen. Run it by hand after changing a menu's label:

```bash
TEST_RUNNER_DEMO_LIBRARY_ROOT="$(mktemp -d)" xcodebuild test \
  -project RunPlayStudio.xcodeproj -scheme RunPlayStudioDemoScreenshots \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/xcode \
  -skip-testing:RunPlayStudioDemoUITests/DemoScreenshotTests
```

## Automated tests

| Suite | Coverage |
|-------|----------|
| `FocusedActionTests` | Replay/library/map action wiring, sheet gate |
| `ReplayControllerTests` | Seek by seconds, speed, restart |
| `AccessibilitySummaryTests` | Route/comparison/heatmap/chart models |
| `ChartAccessibilityTests` | Series, gaps, missing data |
| `MetricChartAccessibilityTests` | Bounded samples and separate gap series |
| `AccessibilityAnnouncementTests` | Policy, no tick spam |

## Automated verification commands

```bash
git diff --check origin/main
# Core suites (SwiftPM package)
swift test --filter "AccessibilitySummaryTests|ChartAccessibilityTests"
# Studio suites (the app's tests, from RunPlayStudio.xcodeproj)
xcodebuild test -project RunPlayStudio.xcodeproj -scheme RunPlayStudio \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/xcode \
  -only-testing:RunPlayStudioTests/FocusedActionTests \
  -only-testing:RunPlayStudioTests/MetricChartAccessibilityTests \
  -only-testing:RunPlayStudioTests/AccessibilityAnnouncementTests \
  -only-testing:RunPlayStudioTests/ReplayControllerTests
```

Head-specific results belong in the live PR testing section.

## Known limitations

- The map basemap stays mainly visual. Summaries give only analytical meaning
  (no reverse geocoding / place names).
- Heatmap cells are not individually accessible (by design).
- Under SwiftUI, focus return to the exact invoking control after each sheet
  is best-effort.
- High-frequency metric readouts update values on focused controls without
  global announcements.
