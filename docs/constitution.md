# Constitution

RunPlay Studio is a native macOS application for local, post-run GPS workout
visualization, replay, analysis, comparison, and export.
[PRODUCT.md](../PRODUCT.md#scope) states what the product is and is not.
[DESIGN.md](../DESIGN.md) describes its design.
This page states the rules that every change follows.

## Executable truth

Source code, tests, `Package.swift`, `RunPlayStudio.xcodeproj` and its
xcconfigs, and CI workflows are executable truth. Documentation provides
detailed reference material.

When prose conflicts with the implementation, inspect the implementation,
tests, and CI. Correct related durable documentation drift in the same change.
Do not silently follow stale prose.

## Project invariants

- Use Apple's frameworks first. When a reputable, widely used library already
  does a job, propose it to the owner instead of hand-rolling the job. Never
  copy a library's code. Add a dependency only with explicit owner approval
  and license review ([ruling](rulings.md#third-party-dependencies)).
- Keep the app local-only. Do not add an app-operated backend, accounts,
  telemetry, analytics, cloud sync, or AI API without an explicit product
  decision. One account connection is decided: the optional
  [import from Garmin Connect](rulings.md#garmin-connect-import). The one AI
  feature is [plain-word search](rulings.md#on-device-model-for-plain-word-search).
- Never commit real workout data, screenshots, or exports. Private dogfood
  files belong only in ignored `local-workouts/` or `private-workouts/` paths.
  Committed fixtures and demo assets must be synthetic or anonymized.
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
  helper. Unit-test that helper. Use GUI automation and manual passes only
  for what only eyes can judge: layout, timing feel, and VoiceOver output.
- Do not claim GUI, format, platform, or workflow support without verification.
  Report the actual command or manual boundary instead.
- Tie documentation to durable behavior. Never tie it to transient branch
  status.

The [architecture](architecture.md#module-structure) and the
[kernel policy](architecture.md#kernel-policy) define the module boundaries, and
[verification](verification.md) defines the checks.
