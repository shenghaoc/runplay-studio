# Contributing

RunPlay Studio follows the rules in its [constitution](docs/constitution.md).

## Workflow

1. Find the module that owns the behavior in the
   [architecture](docs/architecture.md). The
   [kernel policy](docs/architecture.md#kernel-policy) applies to the
   computational kernels in `RunPlayCore/Sources/Kernels` and the Core
   services that call them.
2. Make the change on its own branch, started from current `origin/main`.
   **Never commit directly to `main` and never rewrite or force-push it.**
3. Run the checks that [verification](docs/verification.md) selects for the
   change, on the final integrated tree.
4. Open a pull request with the [PR template](.github/pull_request_template.md).

## Pull requests

- One change equals one branch and one PR.
- Open the PR as a draft. Fill in the
  [PR template](.github/pull_request_template.md), and report results as the
  [reporting rule](docs/verification.md#reporting) says.
- A stacked PR describes only its own diff and names its direct parent PR.
- Do not store current commit hashes in committed documentation. `git log`,
  the live PR, and CI are the current-state sources.

## Writing

Use ASD-STE100 Simplified Technical English as a guide, without enforcing its dictionary or claiming compliance.
Write short, direct sentences with consistent technical terms.
Preserve identifiers, citations and requirement strength.
Keep machine-read content unchanged.

## Repository layout

The repository holds two things that build together:

- a **Swift package** (`Package.swift`) with the `RunPlayCore` library and its
  tests (`RunPlayCoreTests`);
- an **Xcode project** (`RunPlayStudio.xcodeproj`) whose `RunPlayStudio` app
  target and `RunPlayStudioTests` unit tests use that package as a local
  package.

`RunPlayStudio.xcworkspace` holds both. Open it in Xcode to run the tests of
both (⌘U).

The Xcode project is committed and is the source of truth for the app target;
no project generator is used. Its JSON configuration is
`RunPlayStudio.xcodeproj/project.xcproj`, read by Xcode 27 or later. Source,
localization, and test folders are synchronized folders, so adding or removing
a file there does not change the project file. The app version is
`MARKETING_VERSION` in `RunPlayStudio/Configuration/Shared.xcconfig`.

## Build and test

Requirements: an Apple silicon Mac, macOS 27.0 or later, Xcode 27.2 or later,
and the Xcode licence accepted. No Apple ID, team, or certificate is needed.

```bash
# Build the Release app from source, then open it
xcodebuild build -quiet -project RunPlayStudio.xcodeproj -scheme RunPlayStudio \
  -configuration Release -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath build/DerivedData -onlyUsePackageVersionsFromResolvedFile \
  && open build/DerivedData/Build/Products/Release/RunPlayStudio.app

# Build the app and every test, then run both suites, as CI does
xcodebuild build-for-testing -workspace RunPlayStudio.xcworkspace -scheme RunPlayStudio \
  -configuration Debug -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .build/xcode -disableAutomaticPackageResolution \
  SWIFT_SUPPRESS_WARNINGS=NO SWIFT_EMIT_LOC_STRINGS=YES
xcodebuild test-without-building -workspace RunPlayStudio.xcworkspace -scheme RunPlayStudio \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/xcode \
  -disableAutomaticPackageResolution

# Check the String Catalogs against that build
./scripts/check-localization.sh --skip-build

# Core and its tests alone
swift test
```

To build from source instead of downloading the release zip, use the first two
commands above. To keep the app, copy it to `~/Applications`. A `v*` tag runs `.github/workflows/release.yml`, which builds the same
Release app ad hoc and attaches `RunPlayStudio.zip` to GitHub Releases; it does
not produce a `.dmg` or notarize the app.

Follow [docs/verification.md](docs/verification.md) for the checks a change
needs, the lane selector, and the reporting rules. The
[architecture guide](docs/architecture.md) and [rulings](docs/rulings.md) explain
module boundaries and kernel policy.

## Continuous integration

Every pull request runs lint and the lane selector, then only the lanes that
its changed paths reach (the table is in
[verification](docs/verification.md#lane-selection)). The macOS lane makes
[one build](docs/rulings.md#one-build-per-pull-request), runs both test suites
from it, and checks the String Catalogs against it. The number of passed tests
per suite is in the GitHub Actions step summary.

A nightly workflow (`.github/workflows/nightly.yml`) runs on `main` when it
moves: the full pull-request lane, plus the Release builds (the app and every
test target). A break that only a Release
build shows appears there, not on the pull request. The UI test target is
not part of CI.

## Demo assets

The README media are generated on demand by
`./scripts/generate-demo-assets.sh`; the manual **Demo Assets** workflow
(`.github/workflows/demo-assets.yml`) runs the same script and uploads the
result as the `runplay-demo-assets` artifact. It never commits. The script
captures a real app window through a test of the XCUITest target
`RunPlayStudioDemoUITests` (scheme `RunPlayStudioDemoScreenshots`) and renders
the summary cards and replay GIF through the app's exporters. That UI test
target is a local tool, not part of `RunPlayStudioTests` or CI. See
[docs/demo-assets.md](docs/demo-assets.md) for the fixed settings and how to
refresh `docs/assets/`.

To trigger the workflow, go to **Actions → Demo Assets → Run workflow**.
