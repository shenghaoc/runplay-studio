# Verification

This page defines the checks a change must pass, the CI lanes that run them,
and the complexity limit. Source code, tests, `Package.swift`,
`RunPlayStudio.xcodeproj` and its xcconfigs, and the CI workflows are
executable truth ([constitution](constitution.md#executable-truth)). If this
page disagrees with them, they win.

## Final integrated tree

Each change must pass its applicable verification on the final integrated
tree. This is the tree that will merge, after the change is combined with the
current `main` or with its parent change. When that integration changes the
inputs of a check, the check runs again on the integrated tree. Successful CI
on that tree satisfies the checks that CI runs. A check that applies but is
missing, cancelled or skipped does not count as a pass. The checks that CI
does not run, such as a check of a UI change in the running app, run locally
on that tree.

## Lane selection

A pull request runs only the lanes that its changed paths can reach. The
`changes` job in [.github/workflows/ci.yml](../.github/workflows/ci.yml) selects
them with [`dorny/paths-filter`](https://github.com/dorny/paths-filter), pinned
by commit. There are two lanes. `lint` runs on every PR: script syntax,
actionlint and the Lizard complexity limit. The macOS lane makes
[one build](rulings.md#one-build-per-pull-request) of the app and every test
target, runs both test suites from it, and checks the String Catalogs against
it. `RunPlayStudioDemoUITests` holds XCUITests run by hand: the screenshot
capture of `scripts/generate-demo-assets.sh` and the
[keyboard and menu checks](accessibility-audit.md). It is not part of
`RunPlayStudioTests`, the `RunPlayStudio` scheme, or CI.

| Changed path | Runs |
|---|---|
| `*.md` outside `RunPlay*/**`, `docs/**` (including `docs/assets/**`), `LICENSE`, `.github/ISSUE_TEMPLATE/**`, the Lizard tool files (`pyproject.toml`, `uv.lock`, `uv.toml`, `.python-version`) | lint only |
| any other path | lint and macOS |

- One path outside the first row is enough to run the macOS lane. A renamed
  file counts under both its old and its new path.
- The selection fails open: an unlisted path, a list of changed files that is
  empty or cannot be read, or any event other than `pull_request` selects
  everything. The nightly reaches `ci.yml` through `workflow_call`, so it always
  runs everything on `main`.
- On a stacked PR, the list is against the parent PR's branch, so the
  selection of a child PR covers only its own changes. Each PR below it is
  verified by its own CI.
- The `CI` gate accepts a skipped macOS lane only when the selection turned it
  off. A lane that the selection turned on must succeed.

## Validation

Use the same warning-clean commands that CI enforces.
Warnings are errors in every Swift target we own. `Package.swift` sets
`.treatAllWarnings(as: .error)` on them. The Xcode project's `RunPlayStudio/Configuration/Shared.xcconfig`
sets `SWIFT_TREAT_WARNINGS_AS_ERRORS` and `GCC_TREAT_WARNINGS_AS_ERRORS` for the
app and its tests. So a plain `swift build`, `swift test` or `xcodebuild` is
the gate. Do not pass `-Xswiftc -warnings-as-errors`. It also reaches
dependency targets. The workspace build passes `SWIFT_SUPPRESS_WARNINGS=NO`,
because Xcode can silence the warnings of a package.

**CI's Xcode is the toolchain authority.** `setup-macos-build` selects
`/Applications/Xcode_27.2.app` (Swift 6.4.2) by path, on the `xcode-27`
runner image (macOS 27). That path is the one toolchain pin. The
repository has no `.swift-version` or `.xcode-version` file. A local build may
use a newer Xcode. Select it with `xcode-select` or `DEVELOPER_DIR`; never use a swiftly
toolchain for macOS builds. Name the Xcode that produced each local result. A
change that passes on a newer Xcode but fails on CI's Xcode is a real failure.
The cause can be a newer language feature, an SDK-only API, or a warning that
only one toolchain emits. Fix the code to build on both, never by lowering the
warning level.

**User Xcode and CI Xcode.** The deployment target is macOS 27.0
(`Package.swift` `.macOS(.v27)`, which needs `swift-tools-version:6.4`, and
`MACOSX_DEPLOYMENT_TARGET` in `Shared.xcconfig`). `scripts/build-app.sh` and
the README both require Xcode 27.2 or later, which is CI's Xcode.
Xcode 27.2 is the oldest Xcode tested with ⌘R; 27.0 and 27.1 were not
tested.

The Xcode project uses the JSON project configuration format
(`RunPlayStudio.xcodeproj/project.xcproj`), which Xcode 27 and later read.
Keep it in that format: after you save the project in the IDE, check that no
`project.pbxproj` came back.

`RunPlayStudio.xcworkspace` holds the project and the package root. Xcode
shows a package's test target only when the package is a root of the workspace.
The test plan `RunPlayStudio.xctestplan` lists both suites, `RunPlayCoreTests`
and `RunPlayStudioTests`, and gives them a throwaway library through
`RUNPLAY_LIBRARY_ROOT`. These are the commands of the macOS lane:

```bash
xcodebuild build-for-testing -workspace RunPlayStudio.xcworkspace -scheme RunPlayStudio \
  -configuration Debug -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .build/xcode -disableAutomaticPackageResolution \
  SWIFT_SUPPRESS_WARNINGS=NO SWIFT_EMIT_LOC_STRINGS=YES
xcodebuild test-without-building -workspace RunPlayStudio.xcworkspace -scheme RunPlayStudio \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/xcode \
  -disableAutomaticPackageResolution -resultBundlePath .build/xcode-results/tests.xcresult
xcrun xcresulttool get test-results summary --path .build/xcode-results/tests.xcresult
./scripts/check-localization.sh --skip-build   # catalogs match source; zh-Hans/zh-Hant complete
git diff --check
```

While you work on Core alone, `swift test` is quicker: it builds and runs
`RunPlayCoreTests` without the app. CI does not use it.

CI gates on the exit code of `xcodebuild`, plus one check that each suite ran: a
run that executes no test, or skips every test, still exits 0. The test step
reads the result bundle and fails unless it holds at least one passed test of
`RunPlayCoreTests` and at least one of `RunPlayStudioTests`. It writes both
numbers to the step summary. CI does not compare them with an earlier run. Read
the counts of a local result bundle with
`xcrun xcresulttool get test-results summary` (`totalTestCount`,
`skippedTests`).

A filtered or soaked run must assert the expected test count for the named
tests, never only the exit code. `swift test --filter` exits 0 when the filter
matches nothing; it then prints `No matching test cases were run` and no run
summary. A loop that branches on the exit status then reports a clean 25/25
having run nothing. Anchor the check on Swift Testing's run summary,
`Test run with N tests in M suites passed`.

A run must also report how many tests ran, not only that nothing failed. The
`N` in `Test run with N tests` includes tests that did not run. A test whose
`.enabled(if:)` trait is false prints `➜ Test … skipped: "<reason>"`. A test
that calls
`Test.cancel` when a runtime condition rules it out (running as root, a disk
image that would not mount) prints `➜ Test … was cancelled after …:
"<reason>"`. `N - S - C`, with `S` skipped and `C` cancelled lines, is the
number that ran. `passed` alone cannot distinguish a full suite from a suite
where nearly every test was skipped. Report `N tests, skipped S, cancelled C,
ran N-S-C` when you cite a result in a PR: a bare test count is not evidence
that those tests ran.

One warning is expected and accepted. While SwiftPM compiles ZIPFoundation's
own `Package@swift-5.9.swift` manifest, it emits a watchOS `.v4` deprecation
warning (`'v4' is deprecated: watchOS 9.0 is
the oldest supported version`). It appears only in cold workspaces, not
in warm builds. The manifest's `treatAllWarnings(as: .error)` cannot catch it, because it is a
dependency-manifest diagnostic, not target compilation. The fix is upstream's;
do not re-investigate.

For isolated verification runs, note that SwiftPM has no
`--manifest-cache-path`. On 6.3.3, `swift build`, `swift test` and
`swift package`, with or without a subcommand, reject it as an unknown option.
SwiftPM keeps the manifest cache under `--cache-path`, so a redirect of
`--cache-path` covers both caches. On 6.3.3, `--scratch-path` and
`--cache-path` are accepted before and after the `package` subcommand
(`show-dependencies`, `resolve`), and as direct options of `swift build` and
`swift test`. Use `swift package --scratch-path X --cache-path Y <subcommand>`.

**Three lockfiles pin the dependencies**: the root `Package.resolved` (SwiftPM),
`RunPlayStudio.xcworkspace/xcshareddata/swiftpm/Package.resolved` (the workspace:
CI and the String Catalog check) and
`RunPlayStudio.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`
(the project: `build-app.sh`, the release and the demo assets). Every pin that
two of them share must be the same revision. The project's file has no
`swift-numerics`, which only the package's tests use. A dependency bump updates
all three in the same PR. CI runs `xcodebuild` with
`-disableAutomaticPackageResolution`, so a stale workspace lockfile fails the
build instead of re-resolving. See the [ruling](rulings.md#zipfoundation-exact-pin).

The nightly workflow (`nightly.yml`) makes the Release builds, which the PR lane
does not: `scripts/build-app.sh`, the local build that `CONTRIBUTING.md` gives to
source builders, and every test target in release mode. A break that only a
Release build shows therefore appears in the nightly, not on the PR. Before you
merge a change to `scripts/build-app.sh` or the Release settings, run the script
yourself. A `v*` tag builds the portable release zip through
`.github/workflows/release.yml`
([ruling](rulings.md#distribution-portable-zip-on-github-releases)).

A change to the app's UI is also checked in the running app. The PR's Results
section states what was exercised and what was seen. There is no fixed
checklist. [docs/manual-testing.md](manual-testing.md) has the build and launch
procedures.

A change that alters the app window, PNG summary card, or replay GIF should
refresh the committed README media in the same PR, as
[docs/demo-assets.md](demo-assets.md) describes. Run
`./scripts/generate-demo-assets.sh` or the manual Demo Assets workflow, and
commit the curated files. CI does not compare or enforce them. The media are
binary, so serialize PRs that change the same asset.

## Reporting

A report gives the final results and the commands that reproduce them. Raw
logs, captures, screenshots and intermediate output stay local. Do not commit,
attach or paste them, unless the maintainer asks for specific material.
Disclose a required check that failed or did not run as a limitation.

Verification ends when the applicable checks pass. A rerun needs a changed
input, a specific unresolved failure or a maintainer request. A wish for more
evidence is not a reason to rerun.

## Complexity limit

Every Swift function, in sources and tests, stays at or below Lizard
cyclomatic complexity (CCN) 15. Run the check from the repository root:

```bash
uv run --locked --only-group complexity --managed-python python -X utf8 -m lizard RunPlayCore RunPlayStudio -l swift -C 15 -w
```

`-w` prints only the functions above the limit, one warning line each. The
command exits non-zero when it prints one. The `lint` job in
[.github/workflows/ci.yml](../.github/workflows/ci.yml) runs the same command on
every pull request and fails on any warning. It installs uv with
`astral-sh/setup-uv`, pinned by commit, which reads the minimum uv from
`uv.toml`. The limit is plain CCN. There is no `-m` (which counts a whole
`switch` as one decision) and no nesting limit. Lizard's default limits of
1,000 lines and 100 parameters per function stay on as a backstop, so a
function above either one also fails the check. For Swift, Lizard counts each
`if`, `guard`, `for`, `while`, `case`, `catch`, `&&`, `||` and ternary `?`,
and each comma between the clauses of an `if`, `guard` or `while` condition.
A closure is part of the function that contains it, so a SwiftUI `body` counts
the paths of every closure in it.

Lizard is a tool, not a package dependency: nothing in `Package.swift`
refers to it. `pyproject.toml` declares it in the `complexity` dependency
group. `uv.lock` records the release and its hashes. `.python-version` names
the Python that uv installs. `uv.toml` sets the minimum uv version and lets uv
use only the Python it manages. The repository's `python3` scripts keep using
the system Python.

The reasons for the limit, its exception and the rejected alternatives are in
the [rulings register](rulings.md#complexity-limit).

The one exception is a `#lizard forgives(cyclomatic_complexity)` comment
inside the function, with a one-sentence reason:

```swift
// #lizard forgives(cyclomatic_complexity): an exhaustive mapping from each FIT sport to its display name.
```

The reason is one of these: the function's paths are one ordered operation,
an exhaustive mapping, or mutually exclusive implementations. The comment
waives only the function that contains it, and only CCN. The length and
parameter backstops still apply to it.

In the kernels (`RunPlayCore/Sources/Kernels`) a split may only move statements: the same operations in
the same order, each multiply and add still in its own statement, with
`@inline(__always)` kept on a measured hot path, and every kernel test still
passes (see [literal translation](architecture.md#literal-translation)). Instead, an
ordered numerical pass may be forgiven as one ordered operation.
