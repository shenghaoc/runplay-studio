# Product

## Register

product

## Users

Runners who want to analyze GPS workout data locally on their Mac. They care about precision metrics (pace, elevation, heart rate, splits), route visualization, and comparing runs against each other. They value privacy and do not want their data to leave their machine.

Context: post-run analysis at a desk, not mid-activity. The user has just finished a run and wants to examine the data. Or the user reviews past performance to plan tomorrow's effort.

## Product Purpose

RunPlay Studio is a local-first desktop replay and analysis studio for GPS running workouts. Import completed runs from GPX, TCX, FIT, or JSON files, from a multi-session FIT container, from a local Strava bulk-export ZIP, from an Apple Health export archive, or, if the user connects it, from Garmin Connect. Explore them with synchronized 2D/3D maps, charts, split analysis, and route comparison. Export summaries in these forms:

- JSON or CSV.
- Configurable PNG summary cards (optional static Apple Maps region, Light/Dark appearance, and metric route coloring) at a fixed 1200×1600 pixel size.
- Offline deterministic H.264 MP4 route-replay videos (1920×1080, 30 fps, 15/30/60 second presets). They compress the full source elapsed timeline without screen capture.

A summary card or a finished video can also go to the macOS share menu, or be dragged to another app. The file leaves the app only when the user picks a destination there or drops it.

Success means: a runner opens the app, imports a workout, and within seconds sees the route on a map with meaningful metrics. No account is needed, and there is no cloud and no friction.

## Scope

RunPlay Studio is not:

- a live run tracker;
- a cloud service;
- a social network or a Strava clone;
- a generic fitness dashboard;
- a web app;
- an AI product: one optional search feature uses Apple's on-device model, and
  there is no cloud AI, AI summary or training advice;
- a custom 3D globe or terrain renderer.

## Desktop continuity

RunPlay Studio is a single-workspace macOS app rather than a document editor.
It presents one native main window. macOS restores the window frame.

The app remembers only four pieces of workspace state across launches: the
selected workout, the workout-detail tab, whether the All Runs inspector is
open, and sidebar visibility. If the
remembered workout no longer exists in the loaded library, the app opens with
no workout selected. Preferences, such as the route color and the map style,
are saved too.

The library store remains the authority for library membership, order,
favourites, tags, assignments, and smart collections. Active playback, the
selected comparison pair, search text and filters, map/cache data, query
results, table selections, sheets, alerts, and in-progress operations are
transient and are not restored.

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

1. **Local-first privacy by design.** No app account, no cloud backend, no telemetry, no cloud AI. The app processes everything on-device, and Search in Plain Words uses Apple's on-device model only to turn a sentence into filters. It uses the network for two things. The first is Apple's map services: map loading, and Look Around, which sends the location of the chosen replay point to Apple and only when the user asks. Open in Maps hands the location of that point to the Apple Maps app, also only on the user's click. The second is optional: Import from Garmin Connect downloads the user's own runs with an API key that the user makes. It is one-way and starts only by hand: no background sync, no upload, and no health data other than runs. This is not a feature flag. It shapes every decision: no login screen for the app, no sync settings, no "share to web" buttons.

2. **Data clarity over decoration.** Metrics use monospaced digits, semantic color, and consistent typography. Charts are interactive but uncluttered. Question every pixel of chrome: does it help the user understand their run?

3. **Energetic precision.** Color signals meaning: blue = primary/action, orange = comparison, green = improvement, red = heart rate/effort. Colors are vibrant but never gratuitous. Motion is purposeful (map transitions, chart scrubbing), never decorative.

4. **Focused depth, not shallow breadth.** Deep replay, rich comparison, relative route metric coloring on the native map, personal route heatmap across the local library, a scalable All Runs browser (search, search in plain words, filter, sort, favourites, tags, smart collections, name/notes), library-wide trends over time (distance, pace, heart rate, ascent by week/month/year, scoped to any smart collection), personal records, route groups, and precise segment detection. No feature-creep: if it does not help a runner understand their workout better, it does not ship.

5. **Native-first, not cross-platform lowest-common-denominator.** The app feels like a macOS app — native navigation, system fonts, platform conventions, Apple Maps integration. No Electron-style generic UI.

## Accessibility & Inclusion

- WCAG 2.1 AA equivalent where applicable on macOS (sufficient color contrast, keyboard navigation, VoiceOver compatibility). See [docs/accessibility-audit.md](docs/accessibility-audit.md) for the accessibility conventions.
- Semantic color usage ensures metrics remain distinguishable for common forms of color blindness (blue/orange/green/red are on distinct hue axes)
- Reduced motion support via system `Reduce Motion` accessibility setting
- Text uses system text styles, not fixed sizes
