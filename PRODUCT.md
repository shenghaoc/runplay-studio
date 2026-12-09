# Product

## Register

product

## Users

Runners who want to analyze GPS workout data locally on their Mac. They care about precision metrics (pace, elevation, heart rate, splits), route visualization, and comparing runs against each other. They value privacy and do not want their data to leave their machine.

Context: post-run analysis at a desk, not mid-activity. The user has just finished a run and wants to examine the data. Or the user reviews past performance to plan tomorrow's effort.

## Product Purpose

RunPlay Studio is a local-first desktop replay and analysis studio for GPS running workouts. Import completed runs from GPX, TCX, FIT, or JSON files, from a multi-session FIT container, or from a local Strava bulk-export ZIP. Explore them with synchronized 2D/3D maps, charts, split analysis, and route comparison. Export summaries in these forms:

- JSON or CSV.
- Configurable PNG summary cards (optional static Apple Maps region, Light/Dark appearance, and metric route coloring) at a fixed 1200×1600 pixel size.
- Offline deterministic H.264 MP4 route-replay videos (1920×1080, 30 fps, 15/30/60 second presets). They compress the full source elapsed timeline without screen capture.
- Comparison-replay MP4 videos that animate both workouts over Distance or Route-Aware domains with P/C identity.

Success means: a runner opens the app, imports a workout, and within seconds sees the route on a map with meaningful metrics. There are no accounts, no cloud, and no friction.

## Scope

RunPlay Studio is not:

- a live run tracker;
- a cloud service;
- a social network or a Strava clone;
- a generic fitness dashboard;
- a web app;
- an AI product;
- a custom 3D globe or terrain renderer.

## Desktop continuity

RunPlay Studio is a single-workspace macOS app rather than a document editor.
It presents one native main window backed by one app-owned coordinator.
macOS restores the window frame. The app restores its logical workspace from
a separate, versioned session file. A relaunch can return to a workout tab,
manual All Runs query, active smart collection, Personal Heatmap filters,
Trends period/range/scope, comparison pair and alignment mode, paused replay
position, and sidebar visibility.

The library manifest is the authority for library membership, order,
selected workout, favourites, tags, assignments, and smart collections.
Session restoration is best-effort. The app validates it against the freshly
loaded library, and deleted references fall back safely. Sheets, alerts,
active playback, map/cache data, query results, table selections, and
in-progress operations are transient. The app never reopens them.

## Brand Personality

**Clean, energetic, focused.**

- **Clean**: Layouts that breathe. Information organized, not crammed. The tool disappears so the data speaks.
- **Energetic**: Vibrant but purposeful color. Blue for primary/action, orange for comparison, green for positive deltas. Color signals meaning, not decoration.
- **Focused**: Every feature earns its place. No social feeds, no gamification, no upsells. Deep analysis on few features rather than shallow coverage of many.

## Anti-references

**Do not look like Strava or Garmin.** Specifically avoid:

- Social/community features, follower counts, kudos, leaderboards
- Gamification mechanics (badges, challenges, streaks)
- Overly busy dashboards with dozens of competing metrics
- Dark/black-heavy color schemes (Strava's orange-on-black aesthetic)
- Corporate fitness-app tropes: motivational copy, "you vs. you" language, workout selfies

RunPlay Studio is a precision instrument, not a social network. The vibe is "professional tool for people who take their data seriously" — closer to a DAW or a code editor than a fitness app.

## Design Principles

1. **Local-first privacy by design.** No accounts, no cloud backend, no telemetry, no AI APIs. The app processes everything on-device. This is not a feature flag. It shapes every decision: no login screen, no sync settings, no "share to web" buttons.

2. **Data clarity over decoration.** Metrics use monospaced digits, semantic color, and consistent typography. Charts are interactive but uncluttered. Question every pixel of chrome: does it help the user understand their run?

3. **Energetic precision.** Color signals meaning: blue = primary/action, orange = comparison, green = improvement, red = heart rate/effort. Colors are vibrant but never gratuitous. Motion is purposeful (map transitions, chart scrubbing), never decorative.

4. **Focused depth, not shallow breadth.** Deep replay, rich comparison, relative route metric coloring on the native map, personal route heatmap across the local library, a scalable All Runs browser (search, filter, sort, favourites, tags, smart collections, name/notes),
library-wide trends over time (distance, pace, heart rate, ascent by week/month/year, scoped to
any smart collection), and precise segment detection. No feature-creep: if it does not help a runner understand their workout better, it does not ship.

5. **Native-first, not cross-platform lowest-common-denominator.** The app feels like a macOS app — native navigation, system fonts, platform conventions, Apple Maps integration. No Electron-style generic UI.

## Accessibility & Inclusion

- WCAG 2.1 AA equivalent where applicable on macOS (sufficient color contrast, keyboard navigation, VoiceOver compatibility). See [docs/accessibility-audit.md](docs/accessibility-audit.md) for the accessibility conventions.
- Semantic color usage ensures metrics remain distinguishable for common forms of color blindness (blue/orange/green/red are on distinct hue axes)
- Reduced motion support via system `Reduce Motion` accessibility setting
- Dynamic Type support for system font scaling
