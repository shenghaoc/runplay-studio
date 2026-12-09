# Constitution

RunPlay Studio is a native macOS application for local, post-run GPS workout
visualization, replay, analysis, comparison, and export. It is not a live
tracker, cloud service, social network, web app, or AI product.
[PRODUCT.md](../PRODUCT.md) and [DESIGN.md](../DESIGN.md) describe the
product and its design; this page states the rules every change follows.

## Executable truth

Source code, tests, `Package.swift`, `RunPlayStudio.xcodeproj` and its
xcconfigs, and CI workflows are executable truth. Documentation provides
detailed reference material.

When prose conflicts with implementation, inspect the implementation, tests,
and CI. Correct durable documentation drift in the same change when relevant;
do not silently follow stale prose.

## Project invariants

- Do not add a third-party dependency without explicit owner approval and
  license review.
- Keep the app local-only. Do not add an app-operated backend, accounts,
  telemetry, analytics, cloud sync, or AI API without an explicit product
  decision.
- Never commit real workout data, screenshots, or exports. Private dogfood
  files belong only in ignored `local-workouts/` or `private-workouts/` paths;
  committed fixtures and demo assets must be synthetic or anonymized.
- Use explicit `git add <path>` for changes that could include local data.
  Before committing, inspect `git status --short` and
  `git diff --cached --name-status`.

See [private-data.md](private-data.md) and [privacy.md](privacy.md) for
detail.

## Change discipline

- Make the smallest coherent change that satisfies its stated objective.
- Preserve public APIs unless the change explicitly sets out to change them.
- Add or update focused tests for behavior changes.
- When an assertion looks GUI-only, first extract the underlying computation
  (geometry, membership, formatting, ordering) from the view into a pure
  helper and unit-test it; reserve GUI automation and manual passes for what
  only eyes can judge — layout, timing feel, and VoiceOver output.
- Do not claim GUI, format, platform, or workflow support without verification;
  report the actual command or manual boundary instead.
- Keep documentation tied to durable behavior, never transient branch status.

The [architecture](architecture.md#module-structure) and the
[engine policy](engine.md#engine-policy) define the module boundaries, and
[verification](verification.md) defines the checks.
