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

A pull request runs only the lanes and test targets that its changed paths can
reach. `scripts/ci-select-lanes.sh` holds the table. The `changes` job in
[.github/workflows/ci.yml](../.github/workflows/ci.yml) runs it. The `lint` job
self-tests it and runs the Lizard complexity limit on every PR. The module
graph is
`RunPlayEngine` → `RunPlayCore` → `RunPlayPlatform` → `RunPlayStudio`. Each
change reaches its own module and the modules downstream. The package tests
run through `swift test`. The Studio tests run through `xcodebuild`, and every
macOS run of the PR lane runs them.

| Changed path | Runs |
|---|---|
| `*.md` outside `RunPlay*/**` and `Tests/**`, `docs/**` (including `docs/assets/**`), `LICENSE`, `.github/ISSUE_TEMPLATE/**`, the Lizard tool files (`pyproject.toml`, `uv.lock`, `uv.toml`, `.python-version`) | lint only |
| `RunPlayStudio/**` (a `*.md` there too; the xcconfigs and `Info.plist` live there), `RunPlayStudio.xcodeproj/**` (the project, its shared scheme and its `Package.resolved`), `scripts/build-app.sh` | macOS: Studio tests (xcodebuild) and `scripts/build-app.sh`, no package tests; boundary validator |
| `RunPlayPlatform/**` | macOS: `swift test --filter RunPlayPlatformTests` and the Studio tests; boundary validator |
| `RunPlayCore/**`, `RunPlayEngine/**`, `Tests/**`, `Package.swift`, `Package.resolved`, `scripts/**`, `.github/**`, and any path not listed | everything |

- Every path is classified, and the widest result wins. A renamed file counts
  under both its old and its new path.
- The selector fails open: an unlisted path, an empty or unreadable diff, or
  any event other than `pull_request` selects everything. The nightly reaches
  `ci.yml` through `workflow_call`, so it always runs everything on `main`.
  A wrong mapping therefore shows up on the next nightly.
- On a stacked PR, the diff is against the parent PR's branch, so the
  selection of a child PR covers only its own changes. Each PR below it is
  verified by its own CI.
- The engine boundary validator (`scripts/validate-swift-engine-boundaries.py`)
  runs once per CI run, in the tests leg of `core-linux`. It is a static
  source scan, a check of the SwiftPM target graph, and a check that the two
  targets of the Xcode project link only `RunPlayCore` and `RunPlayPlatform`
  from the local package. The validator scans Core, Platform and Studio, so a
  Studio-only PR needs it. Therefore that lane runs when the selector turns
  on `linux` OR `macos`. When only `macos` is on, that leg runs only the
  checkout, the `python3` install and the validator, and the sanitizers leg
  skips all its steps. The engine tests, the Core gate, consumer smoke and the
  AddressSanitizer run need `linux`. Every macOS job runs the target-graph
  check of the validator (`--graph-only`), because the Linux package graph
  omits the macOS-only Platform target. The Swift image pin stays on the one `container:` line in `core-linux`.
- Every macOS run also checks the String Catalogs
  (`scripts/check-localization.sh`) without a second build. For Core and
  Platform, the one package `swift build` passes `-emit-localized-strings`,
  which only adds `.stringsdata` outputs. For Studio, the
  `xcodebuild build-for-testing` of the app writes them under its derived data
  (the project sets `SWIFT_EMIT_LOC_STRINGS = YES`). The check reads both with
  `--skip-build --scratch-path .build --stringsdata-dir <dir>
  --xcode-derived-data .build/xcode`. A Studio-only change still builds the
  package products, without tests, for that extraction. A macOS-only change to the strings or catalog of a module
  selects the macOS lane through `RunPlay*/**`.
- Every macOS run of the PR lane also runs `scripts/build-app.sh`, the build
  that the README gives to users, so that path cannot break unnoticed.
- The `CI` gate accepts a skipped lane only when the selector turned that
  lane off (`core-linux`: both `linux` and `macos` off). A lane that the
  selector turned on must succeed.
- When you add a module, or a test that reads a file outside its own module
  (for example by `#filePath`), update `scripts/ci-select-lanes.sh` in the
  same PR. The table above covers tests that read the repository
  (`RunPlayStudio/Resources/**` fixtures).

## Validation

Use the same warning-clean SwiftPM and xcodebuild commands that CI enforces.
Warnings are errors in every Swift target we own. `Package.swift` sets
`.treatAllWarnings(as: .error)` on them (and on `Tests/PackageConsumerSmoke`'s
target). The Xcode project's `RunPlayStudio/Configuration/Shared.xcconfig`
sets `SWIFT_TREAT_WARNINGS_AS_ERRORS` and `GCC_TREAT_WARNINGS_AS_ERRORS` for the
app and its tests. So a plain `swift build`, `swift test` or `xcodebuild` is
the gate. Do not pass `-Xswiftc -warnings-as-errors`. It also reaches
dependency targets, which SwiftPM compiles with `-suppress-warnings`, and
swift-build on Swift 6.3 rejects that combination.

**CI's Xcode is the toolchain authority.** `setup-macos-build` selects
`/Applications/Xcode_26.6.app` (Swift 6.3.3) by path. That path is the one
macOS pin, as the `container:` line is the one Linux pin. The repository has
no `.swift-version` or `.xcode-version` file. A local build may use a newer
Xcode. Select it with `xcode-select` or `DEVELOPER_DIR`; never use a swiftly
toolchain for macOS builds. Name the Xcode that produced each local result. A
change that passes on a newer Xcode but fails on CI's Xcode is a real failure.
The cause can be a newer language feature, an SDK-only API, or a warning that
only one toolchain emits. Fix the code to build on both, never by lowering the
warning level.

**Xcode 26.6 and the local package's warnings.** Xcode 26.6 builds the targets
of the local package with `-suppress-warnings`. This clashes with the
`-warnings-as-errors` that `.treatAllWarnings(as: .error)` adds, and the build
stops with "conflicting options". Xcode 27.2 does not suppress them. Every
`xcodebuild` call therefore passes `SWIFT_SUPPRESS_WARNINGS=NO`. This setting
is defined once for the scripts (`RUNPLAY_XCODEBUILD_PACKAGE_WARNINGS` in
`scripts/lib/xcodebuild-settings.sh`) and once for CI
(`XCODEBUILD_PACKAGE_WARNINGS` in `macos-verify.yml`). It lowers no warning
level.

**User Xcode and CI Xcode.** `scripts/build-app.sh` needs Xcode 26.6 or
later, because it passes the setting; CI runs it on 26.6. To run from the IDE,
the README requires Xcode 27.2 or later, which is newer than CI's Xcode 26.6.
A project cannot set build settings on package targets: with
`SWIFT_SUPPRESS_WARNINGS` in `Shared.xcconfig`, `-suppress-warnings` reaches
the app target but not `RunPlayCore` or `RunPlayPlatform`. So ⌘R and ⌘U in the
Xcode 26.6 IDE fail with the clash above. Xcode 27.2 is the oldest Xcode
tested with ⌘R; 27.0 and 27.1 were not tested.

The Xcode project's format is "Xcode 16.0-compatible" (`objectVersion = 77`,
`preferredProjectObjectVersion = 77`). A newer Xcode must not raise it. After
you save the project in the IDE, check that `objectVersion` is still 77.

```bash
python3 scripts/validate-swift-engine-boundaries.py
swift build --target RunPlayEngine
swift test --filter RunPlayEngineTests
LSAN_OPTIONS=suppressions=$PWD/scripts/lsan-xctest-discovery.supp \
  swift test --sanitize=address --filter RunPlayEngineTests   # engine tests under ASan (Linux)
swift test --filter RunPlayCoreTests
swift build --package-path Tests/PackageConsumerSmoke
swift test --filter RunPlayPlatformTests                               # macOS
swift test                                                            # macOS: every package test
# macOS: the app and its Studio tests, from RunPlayStudio.xcodeproj
xcodebuild build-for-testing -project RunPlayStudio.xcodeproj -scheme RunPlayStudio \
  -configuration Debug -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .build/xcode -disableAutomaticPackageResolution SWIFT_SUPPRESS_WARNINGS=NO
xcodebuild test-without-building -project RunPlayStudio.xcodeproj -scheme RunPlayStudio \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/xcode \
  -disableAutomaticPackageResolution -resultBundlePath .build/xcode-results/studio.xcresult
python3 scripts/report-test-counts.py --label Studio --xcresult .build/xcode-results/studio.xcresult
./scripts/check-localization.sh   # macOS: catalogs match source; zh-Hans/zh-Hant complete
git diff --check
```

**Swift 6.3.x on macOS needs `--build-system swiftbuild`.** SwiftPM 6.3's
default (native) build system copies a String Catalog uncompiled. The resource
bundles then get no `.lproj` folders and no plural forms, and the localization
tests fail. The swift-build system compiles the catalogs and is the default
from Swift 6.4. CI (`macos-verify.yml`) and `check-localization.sh` pass the
flag to every SwiftPM call. A `swift test --skip-build` must use the build
system that built. `xcodebuild` builds the app and compiles the catalogs
itself. On Linux the native system stays. It builds Core without catalogs (the
Core catalog is declared on macOS only). `retry-swiftpm-libdispatch-crash.sh`
handles swift-build's libdispatch crash on Linux.

Studio's tests run in an `xcodebuild` result bundle. Read its counts with
`xcrun xcresulttool get test-results summary` (`totalTestCount`,
`skippedTests`); `scripts/report-test-counts.py --xcresult` does this. The
same script reads a `swift test` log (`--swift-test-log`). It sums XCTest's
per-bundle summaries and Swift Testing's run summaries. CI reports both
runners through it and fails a run in which no test ran.

A filtered or soaked run must assert the expected `Executed N tests` count
for the named suite, never only the exit code. `swift test --filter` exits 0
when the filter matches nothing. A loop that branches on the exit status then
reports a clean 25/25 having run nothing. Anchor the check on the suite's own
summary line. `swift test` runs every bundle, and the bundles with no match
print `Executed 0 tests`. So the first `Executed` line in the log is usually
an unrelated zero.

A run must also report how many tests executed, not only that nothing failed.
XCTest counts **skipped tests inside** `Executed N tests`. Five test methods
with three skipped report `Executed 5 tests, with 3 tests skipped`, so
`N - S` is the number that ran. `0 failures` alone cannot distinguish a full
suite from a suite where nearly every test took an `XCTSkip` path. That is the
shape a corelibs-only breakage takes. `canImport(FoundationXML)` is true on
Linux, so a mass skip would have to come from a test-side guard, and this gate
could not see it. Report `Executed N, skipped S, ran N-S`. Report the same
figures when you cite a Linux result in a PR: a bare test count is not
evidence that those tests ran.

The Linux gate then keys on **skip reasons, not counts**. A count ceiling was
the first design, and it was rejected. It cannot catch mass-skipping: 90 skips
sits under any bound loose enough to survive ordinary drift. It also rots as
Core grows. Instead, every skip reason in the run must match an allowlist in
`scripts/linux-container-verify.sh` (`ALLOWED_SKIP_PATTERN`): the `RUNPLAY_*=1`
benchmark/profile switches, and nothing else. A reason outside that set fails
the gate **and names the reason**. So a mass skip cannot pass, and the report
names the gap that tripped it instead of a bare number that moved. The
root-only `testFailedWorkoutWritePreservesPriorValidData` skip ("root bypasses
POSIX permission bits") is deliberately absent. Every entrypoint runs
non-root. If that reason appears, an entrypoint regressed to root and lost the
permission-injection coverage. The gate reads both shapes that corelibs XCTest
prints: `Test skipped: required … - <msg>` from `XCTSkipIf`/`XCTSkipUnless`,
and `Test skipped - <msg>` from a bare `throw XCTSkip`. It fails unless it
parsed exactly one reason per skip that XCTest counted. So a skip that it
cannot read fails instead of bypassing the allowlist.

CI runs this same script. The Linux `tests` leg calls
`./scripts/linux-container-verify.sh native` instead of a bare `swift test`,
so the allowlist and floor gate merges, not only local runs. `native` runs
`swift test` directly because the job is already inside the pinned image, and
it refuses uid 0. The job's container starts as root (its `apt-get` step needs
it). So the step hands the checkout to an unprivileged uid, drops to it with
`setpriv`, and hands the tree back afterwards.

A **floor** (`RUNPLAY_LINUX_MIN_EXECUTED`, 1,378) guards the count that ran.
It is not redundant with the allowlist. The allowlist sees only tests that
*print* a skip. A test class compiled out on Linux (`#if os(macOS)`, a
`canImport` guard that is false on corelibs) or dropped from the target
vanishes without a line. So the count is the only guard against silent
disappearance, and it is tight enough to bite. Provenance: 1,378 against
1,450 executed on the head that set it, under the non-root container user
(`Executed 1470, skipped 20`), about 5% headroom. That head lowered the floor
from 1,389 on purpose. It removed the C++ engine and, with it, the 14 XCTest
cases that tested only the C++ bridges. The headroom is room for a PR that
legitimately deletes a few tests. It is not tolerance for drift. A PR that
removes more tests lowers the floor deliberately and says why. When the
headroom passes ~10%, raise the floor back to ~5% below the real count in the
PR that adds Core tests.

The parser is itself tested. `./scripts/linux-container-verify.sh --self-test`
runs `gate_log` over fixtures in `scripts/fixtures/linux-container-verify/`
and asserts each verdict. The fixtures are two real CI logs from the negative
control, plus one synthetic log per failure path. Every gate run self-tests
first on the awk that it parses with: the image's `mawk` in CI (`native`), the
host's awk in the docker and podman modes, and BSD awk in the macOS
verification job. A parser change that breaks a verdict fails there, not on a
merge. A new skip shape or failure path gets a fixture in the same change.

**A failure means investigate, never bump.** A *drop* in executed tests or a
*rise* in skips is a signal that something changed on the test side. First
find out what changed and why. Raising the floor or adding a reason to the
allowlist is a deliberate act. It belongs in the PR that introduces the
newly-skipping tests, with the reason stated there. It does not belong in a
drive-by edit that restores the original problem.

CI and a local run measure the same thing. Both run non-root, so on one
commit their `Executed N, skipped S` figures should match. Run as root, the
same suite reports one more skip (measured in the pinned image: 17 skipped as
root against 16 non-root, out of 1,096). The gate fails that skip by name.

The smoke-consumer entry is platform-asymmetric, and the ignore rule that
covers it is load-bearing. SwiftPM prunes unused package dependencies per
product at build planning, but per package at resolution. The consumer uses
only the `RunPlayCore` product. So on macOS,
`swift build --package-path Tests/PackageConsumerSmoke` still resolves
ZIPFoundation through the root path dependency. It writes an ignored
`Tests/PackageConsumerSmoke/Package.resolved` that pins ZIPFoundation, but it
never compiles the library itself. On Linux the same graph is pruned before
resolution, and no lockfile is written. Testing on Linux alone therefore
cannot show this rule working; do not remove it as dead code.

One warning is expected and accepted. While SwiftPM compiles ZIPFoundation's
own `Package@swift-5.9.swift` manifest, it emits a watchOS `.v4` deprecation
warning (`'v4' is deprecated: watchOS 9.0 is
the oldest supported version`). It appears on macOS and Linux alike, but only
in cold workspaces: every fresh CI runner, not local warm builds. The
manifest's `treatAllWarnings(as: .error)` cannot catch it, because it is a
dependency-manifest diagnostic, not target compilation. The fix is upstream's;
do not re-investigate.

One crash is known and retried. On Linux, SwiftPM 6.4 itself can die of
SIGSEGV (exit 139) in libdispatch's `_dispatch_event_loop_drain` while
swift-build pre-plans a build. This is an upstream epoll use-after-free
(swiftlang/swift#87033, swiftlang/swift-corelibs-libdispatch#949), not a
package bug. Every SwiftPM build in the Linux CI lane runs through
`scripts/retry-swiftpm-libdispatch-crash.sh`, including the `swift test`
inside `scripts/linux-container-verify.sh`. The wrapper reruns a command once
for exactly that crash signature. It does this only while SwiftPM has reported
no error and has not yet printed `Build complete!`. So a reported build error
or any test result is final. `-q`/`--quiet` and `--skip-build` hide that line,
so they turn the retry off. Each retry leaves a warning annotation on the run.
Do not widen the wrapper to other failures. Delete it when the pinned image
ships the libdispatch fix.

For isolated verification runs, note that SwiftPM has no
`--manifest-cache-path`. On 6.3.3, `swift build`, `swift test` and
`swift package`, with or without a subcommand, reject it as an unknown option.
SwiftPM keeps the manifest cache under `--cache-path`, so a redirect of
`--cache-path` covers both caches. On 6.3.3, `--scratch-path` and
`--cache-path` are accepted before and after the `package` subcommand
(`show-dependencies`, `resolve`), and as direct options of `swift build` and
`swift test`. Use `swift package --scratch-path X --cache-path Y <subcommand>`.

RunPlayCore changes must verify the Linux build in a container on the final
integrated tree. Linux CI is container-only by policy
([ruling](rulings.md#linux-ci-in-the-pinned-swift-container)). The CI job runs
inside the official Swift image pinned by the single `container:` line in
[.github/workflows/ci.yml](../.github/workflows/ci.yml). Local verification
must use that exact image, read from the same pin (currently `swift:6.3.3@sha256:4f4230…29b1e9`).
[scripts/linux-container-verify.sh](../scripts/linux-container-verify.sh) is
the single source of the invocation. It reads the pin by its `container:` key
and fails fast if the line moves. The comment above the line documents its
shape and matches a plain `swift:` grep; for the same reason, the CI identity
step anchors on the key. Usage:

```bash
./scripts/linux-container-verify.sh                                # full RunPlayCoreTests
./scripts/linux-container-verify.sh --filter RouteGroupingTests     # a narrower filter
./scripts/linux-container-verify.sh podman ...                      # force the runtime
./scripts/linux-container-verify.sh native                         # already inside the image, non-root (CI)
```

Without a forced runtime, the script probes the candidates instead of trusting
their names. It drives a `docker` binary that reports podman (Fedora's
`podman-docker` shim) with podman's flags. The reason is that the docker branch
omits `--userns=keep-id`, and the shim is rootless podman. The script always
runs `swift test` warning-clean with the scratch tree at `.build-linux`
(`.build` in `native` mode). It preserves two mandatory properties:

1. The container user must be non-root and must own the mounted sources.
   The default container user is root, and root bypasses POSIX permission
   bits (CAP_DAC_OVERRIDE). Filesystem-permission failure injection (for
   example a 0o555 read-only directory) then never fails, and tests report
   false "did not throw" failures.
2. HOME must be writable. A non-root uid has no passwd entry, so HOME
   resolves to `/` and SwiftPM fails with `invalid access to
   /.cache/org.swift.swiftpm`. HOME lives at
   `/src/.build-linux/container-home`, inside the ignored `.build-linux/`
   tree. (`.gitignore` covers it, so the run still leaves
   `git status --porcelain` empty.) So the SwiftPM cache shares the workspace
   filesystem. On a host whose root filesystem is full, a `HOME=/tmp` form
   fails before any test runs, and that opaque SwiftPM error is the only clue.

The script applies these runtime specifics. It mounts the volume `:Z`, which
relabels for SELinux-enforcing hosts and is a no-op elsewhere. It runs rootless
podman with `--userns=keep-id`. Without that flag, the container uid maps into
the subuid range, `/src` appears root-owned, and the non-root user cannot
write the checkout. The failure surfaces as SwiftPM `invalid
access to /src/.build-linux/repositories`. `--userns=keep-id` is
podman-specific and docker rejects it, which is why the runtimes differ.

The package has a remote dependency (ZIPFoundation, exact-pinned in
`Package.swift`). So the first build or `swift package resolve` inside the
container needs network access and `git` (the pinned image ships it). It
fetches into the scratch tree and commits nothing beyond the checked-in
`Package.resolved`. That checkout is also why the script passes
`safe.directory` as container-scoped `GIT_CONFIG_*` environment entries. A
Docker Desktop bind mount on macOS does not satisfy git's ownership check,
even when `-u` matches the host uid. The run then dies with
`detected dubious ownership in repository at
'/src/.build-linux/checkouts/ZIPFoundation'`. The exception must name the
checkout, not the mount. `safe.directory` is an exact-path match, so a lone
`/src` fails identically. Hence the entries are `/src` plus git's recursive
`/src/*`. Passing them through the environment changes nothing on the host or
in the repository. They are inert wherever the uid already owns the mount,
which is why Linux CI and rootless podman never needed them.

**Two lockfiles pin ZIPFoundation**: the root `Package.resolved` (SwiftPM) and
`RunPlayStudio.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`
(Xcode). They must pin the same revision. A ZIPFoundation bump updates both
in the same PR. CI runs `xcodebuild` with `-disableAutomaticPackageResolution`,
so a stale Xcode lockfile fails the build instead of re-resolving. See the
[ruling](rulings.md#zipfoundation-exact-pin).

The Swift version in the Linux image must equal the Swift version in the Xcode
that `setup-macos-build` provides to the macOS jobs
([ruling](rulings.md#linux-ci-in-the-pinned-swift-container)). This is a
convention, not a CI check. Bump the `container:` pin in
[.github/workflows/ci.yml](../.github/workflows/ci.yml) and that Xcode in the
same PR. An Xcode point release that changes the Swift patch version needs a
matching image.

`--scratch-path .build-linux` keeps the Linux build tree out of `.build`.
Container runs and host macOS builds then do not invalidate each other's
caches; alternating them would otherwise force a full rebuild each time.
Some platform APIs look correct on macOS
(`String(localized:defaultValue:)`, Mach VM probes) but do not exist on
corelibs-foundation. The container catches them before they burn a CI cycle.

Benchmark scripts need release-mode test builds. The nightly workflow
(nightly.yml, via the reusable macos-verify.yml workflow) guards them with a
release-mode test compile; the PR lane does not. No binaries are published
([ruling](rulings.md#distribution-build-from-source)). The macOS PR lane runs
`scripts/build-app.sh`, the build that the README gives to users.

A change to the app's UI is also checked in the running app. The PR's Results
section states what was exercised and what was seen. There is no fixed
checklist. [docs/manual-testing.md](manual-testing.md) has the build and launch
procedures.

A change that alters the PNG summary card should refresh the committed README
cards in the same PR, as [docs/demo-assets.md](demo-assets.md) describes.
Run `./scripts/generate-demo-assets.sh` or the manual Demo Assets workflow, and
commit the curated files. CI does not compare or enforce them. The cards are
binary, so serialize PRs that change the card.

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
uv run --locked --only-group complexity --managed-python python -X utf8 -m lizard RunPlayEngine RunPlayCore RunPlayPlatform RunPlayStudio Tests -l swift -C 15 -w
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

In `RunPlayEngine` a split may only move statements: the same operations in
the same order, each multiply and add still in its own statement, with
`@inline(__always)` kept on a measured hot path. Every golden digest stays
unchanged (see the [engine policy](engine.md#engine-policy)). Instead, an
ordered numerical pass may be forgiven as one ordered operation.
