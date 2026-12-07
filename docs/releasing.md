# Releasing RunPlay Studio (macOS)

This document describes the **v0.1 release pipeline**: versioning, packaging,
signing, notarization, and publication. It does not by itself authorize
publishing a release.

Releases are unsigned or ad-hoc signed. Developer ID signing and notarization
are not planned ([ruling](rulings.md#release-signing)). `scripts/package-release.sh` and `release.yml` still contain a
Developer ID and notarization path. The sections below describe that path as
the code stands, not as a future release step.

**Status**

| Item | State |
|------|--------|
| Release pipeline tooling | Ready (this repository) |
| Official release | Not yet published |
| Demo (unsigned) packaging | Available via `scripts/package-demo.sh` |

A `vX.Y.Z` tag push runs the Developer ID path in `release.yml`. This path
needs release-environment secrets. Without them, no official binary is
produced.

---

## Prerequisites

- macOS 26.0+ host for local packaging
- Xcode 26.6 / Swift 6.3.3 (CI's Xcode, the authority; a newer local Xcode
  builds too, but its bundle carries that Xcode's `DT*` keys and SDK)
- Apple Silicon (`arm64`) only for this release train
- For the Developer ID path (not planned): Apple Developer Program membership,
  Developer ID Application certificate, App Store Connect API key with Notary
  access
- For the Developer ID path in CI: the GitHub environment `release` with the
  secrets listed below. The repository has no environments yet. GitHub
  auto-creates an environment the first time a job references it, and an
  auto-created environment has **no** protection rules. An owner must create
  `release` deliberately and add the required reviewers / branch restrictions
  before the first tag push.

---

## Version ownership

Authoritative marketing version:

```text
VERSION
```

Rules:

- Exactly three nonnegative integer components (`x.y.z`)
- No leading `v`
- No prerelease label for the initial `0.1.0` line
- Packaging scripts, workflows, and release notes read this file
- Do not hardcode the marketing version in unrelated sources

Production Git tags **must** be annotated, point at the commit being packaged,
and reference a commit already reachable from `main`:

```text
v<contents of VERSION>
```

Example: `VERSION` is `0.1.0` → tag `v0.1.0`.

The release workflow fails before signing when:

- the tag is malformed;
- the tag does not match `VERSION`;
- the tag is lightweight rather than annotated;
- `HEAD` is not the tagged commit;
- the tagged commit is not reachable from `main`;
- the worktree is dirty;
- the archived app's version, build number or bundle identifier disagrees with
  `VERSION`, the build number, or the distribution identifier.

Dry runs may run from a branch without a tag.

### Build number (`CFBundleVersion`)

- Positive integer, digits only, no leading zeros, practical length bound
- Local default: `1`
- GitHub Actions default: `GITHUB_RUN_NUMBER`
- Never a Git SHA, timestamp with punctuation, or arbitrary string

Marketing version (`CFBundleShortVersionString`) comes only from `VERSION`.
Packaging passes both to `xcodebuild archive` as the build settings
`MARKETING_VERSION` and `CURRENT_PROJECT_VERSION`. The project's
`RunPlayStudio/Info.plist` reads these settings. The copy of
`MARKETING_VERSION` in `RunPlayStudio/Configuration/Shared.xcconfig` serves
IDE builds. CI's lint fails when it differs from `VERSION`.

---

## Scripts

| Script | Role |
|--------|------|
| `scripts/lib/release-common.sh` | Shared validation, `xcodebuild archive` and built-app checks, checksums, signing helpers |
| `scripts/package-demo.sh` | Unsigned demo `.app` + `RunPlayStudio.app.zip` |
| `scripts/package-release.sh` | Versioned release packaging (unsigned / adhoc / developer-id) |
| `scripts/verify-app-bundle.sh` | Non-mutating structural + signing verification |
| `scripts/test-release-packaging.sh` | Credential-free packaging tests |

### Building the app

Both packaging scripts build the app with one command,
`release_xcode_archive` in `scripts/lib/release-common.sh`:

```bash
xcodebuild archive -project RunPlayStudio.xcodeproj -scheme RunPlayStudio \
  -configuration Release -destination 'generic/platform=macOS' \
  -archivePath <stage>/RunPlayStudio.xcarchive -derivedDataPath .build/xcode-archive \
  -disableAutomaticPackageResolution SWIFT_SUPPRESS_WARNINGS=NO \
  MARKETING_VERSION=<VERSION> CURRENT_PROJECT_VERSION=<build> CODE_SIGNING_ALLOWED=NO
```

They take `Products/Applications/RunPlayStudio.app` out of the archive and
check it with `release_validate_built_app`. The check covers the executable,
the Studio demo resources, the Core and Platform resource bundles, the
compiled `zh-Hans`/`zh-Hant` strings, and the version, build number and
identifier. Then they copy the app into the staging directory. Signing is off
in the archive, so the copy carries only the linker's signature on its
executable. Packaging then signs it for its mode (below). `-exportArchive` is
not used; the archive's app is the bundle. `package-release.sh --archive <path>`
reuses an existing archive instead of archiving. The version and build number
of that archive must match.

### Info.plist

```text
RunPlayStudio/Info.plist
```

The app's Info.plist is a file of the Xcode project. Its keys are bundle
identity, versions (`MARKETING_VERSION`, `CURRENT_PROJECT_VERSION`), minimum
OS (`MACOSX_DEPLOYMENT_TARGET`), localizations, high-resolution capability,
and `LSApplicationCategoryType = public.app-category.healthcare-fitness`
(fitness/workout analysis product). Xcode adds its build keys
(`BuildMachineOSBuild`, `CFBundleSupportedPlatforms`, `DTCompiler`,
`DTPlatformBuild`, `DTPlatformName`, `DTPlatformVersion`, `DTSDKBuild`,
`DTSDKName`, `DTXcode`, `DTXcodeBuild`).

**Bundle identifier (distribution):** `com.shenghaoc.runplay-studio`
Do not change it casually: it affects trust records and future upgrades.
Application Support storage uses the fixed folder name `RunPlayStudio`, not a
reverse-DNS derivation from this ID.

There is one bundle-structure implementation: the Xcode project. No script
assembles a bundle. Developers run the app from Xcode (⌘R) or from its
`xcodebuild` build (README).
"Repeatable" here means one validated process and deterministic logical
metadata/naming. Signed archives are not claimed to be byte-for-byte
reproducible, because build timestamps and secure signing timestamps vary.

---

## Demo packaging (unsigned)

```bash
./scripts/package-demo.sh [output-dir]
```

Produces:

- `RunPlayStudio.app`
- `RunPlayStudio.app.zip`

Label: **Unsigned — demo/testing only**

- Never requires Apple credentials
- Never notarizes
- Never claims Gatekeeper acceptance
- Workflow: `.github/workflows/package-demo.yml` (`workflow_dispatch`)

The app comes from `xcodebuild archive` with code signing off. On Apple
Silicon the linker still attaches an ad-hoc signature to the executable. That
signature is still **not** a public distribution signature.

---

## Local dry run (ad-hoc)

```bash
./scripts/package-release.sh \
  --signing-mode adhoc \
  --skip-notarization \
  --dry-run \
  --output-dir /private/tmp/runplay-v0.1-dry-run
```

Label: **Ad hoc signed — not trusted for public distribution**

Unsigned, ad-hoc, and deliberately non-notarized output must pass `--dry-run`.
The CLI refuses to emit an official-looking `"dry_run": false` manifest for
those modes. A non-dry production invocation also requires Developer ID
signing, notarization, an annotated tag at `HEAD`, and a clean worktree.

Produces versioned artifacts:

```text
RunPlayStudio.app                                 # internal bundle name
RunPlayStudio-0.1.0-macos-arm64.zip               # publishable archive name
RunPlayStudio-0.1.0-release.json                  # machine-readable manifest
SHA256SUMS
```

The zip always contains `RunPlayStudio.app` (standard macOS presentation). Outer
artifact names are versioned, so the generic `RunPlayStudio.app.zip` is not the
release publication name.

---

## Signing modes

### `unsigned`

Demo / structural diagnostics only.

### `adhoc`

```bash
codesign --force --sign - <code-object>
```

CI dry runs and signing-order checks use this mode. It is not eligible for
notarization.

### `developer-id`

Requires `--signing-identity` matching a **Developer ID Application** identity.

```bash
codesign \
  --force \
  --options runtime \
  --timestamp \
  --sign "$SIGNING_IDENTITY" \
  "$APP_PATH"
```

Requirements:

- Hardened runtime
- Secure timestamp
- Explicit identity (never `-`)
- Inside-out signing of nested Mach-O objects, then outer bundle
- Immediate `codesign --verify` (including `--deep` as a **check**, not as the
  signing strategy)

Custom entitlements: **none** for v0.1. MapKit in a non-sandboxed Developer ID
app does not require invented entitlements. Sign without an entitlements file
unless a future feature proves a narrow need.

---

## Notarization

Use **`xcrun notarytool`** only (no altool).

Preferred CI authentication: App Store Connect API key (`.p8` + key id + issuer).

Sequence:

1. Assemble app
2. Developer ID sign nested code, then outer bundle
3. Verify signatures
4. Create a **temporary** notarization zip with `ditto`
5. `xcrun notarytool submit --wait`
6. Require accepted status
7. Staple ticket; `stapler validate`
8. `spctl --assess --type execute`
9. Create **final** distribution zip from the stapled app
10. Generate `SHA256SUMS` and release manifest

Never distribute the pre-stapling zip as the final artifact.
On failure: fail the job, do not publish, and do not mark the manifest
notarized. The app, zip, manifest, and checksum set are staged inside the
output directory. They replace the public output paths only after the
verification and ZIP extraction checks pass. `SHA256SUMS` moves last as the
completion marker.

---

## Temporary keychain (CI)

Production jobs:

1. Create a temporary keychain under `$RUNNER_TEMP`
2. Import the Developer ID `.p12`
3. Configure key partition list for `codesign`
4. Prefer that keychain for the job
5. Sign / notarize
6. **Always** delete the decoded certificate, keychain, and API key file in
   cleanup, including when setup failed partway through

Do not import release certificates into the permanent login keychain.

---

## GitHub Actions

### `.github/workflows/release.yml`

| Trigger | Behavior |
|---------|----------|
| `workflow_dispatch` with `dry_run=true` (default) | Tests + ad-hoc package + artifact upload; **no** GitHub Release; **no** Apple credentials |
| `push` of annotated tag `v*` | Production path: validate tag↔VERSION↔HEAD and `main` ancestry, Developer ID, notarize, staple, Gatekeeper, then `gh release create --verify-tag` |

Permissions:

- Default `contents: read`
- `contents: write` only on the production publish job

Concurrency:

- Production: `release-prod-<ref>` (do not cancel in progress)
- Dry run: `release-dryrun-<ref>`

Both paths package into `release-artifacts/` inside the checkout. That
directory is git-ignored. So packaging output cannot be committed by accident,
and it cannot dirty the worktree that production packaging requires to be
clean.

### Environment `release`

Configure GitHub Environment protections (recommended):

- Required reviewers
- Restricted to release tags / protected refs
- Environment secrets only
- Optional wait timer

### Secrets (names)

```text
DEVELOPER_ID_CERT_P12_BASE64
DEVELOPER_ID_CERT_PASSWORD
DEVELOPER_ID_APPLICATION_IDENTITY
APP_STORE_CONNECT_API_KEY_P8_BASE64
APP_STORE_CONNECT_KEY_ID
APP_STORE_CONNECT_ISSUER_ID
RELEASE_KEYCHAIN_PASSWORD          # optional; random if unset
```

Never commit `.p12` / `.p8` files. Never print decoded keys or passwords.

### Packaging verification

The Release workflow verifies packaging; pull-request CI and the nightly do
not. The reason is that macOS runners are scarce, and few changes can break
packaging. The pull-request lane itself runs only the lanes and test targets
that a change can reach ([verification](verification.md#lane-selection)). The
nightly runs everything on `main`, so a wrong selection shows up there. All of
this verification is credential-free, except the production path:

- The `Lint` job in [.github/workflows/ci.yml](../.github/workflows/ci.yml)
  runs `bash -n` over every packaging script on every pull request.
- [.github/workflows/release.yml](../.github/workflows/release.yml) dispatched
  with `dry_run=true` (the default) builds a real ad-hoc `.app` and its zip with
  `scripts/package-release.sh --signing-mode adhoc --skip-notarization
  --dry-run`. It then runs `scripts/verify-app-bundle.sh` over it. A tag push
  runs the same path, then signs, notarizes and publishes.
- `scripts/test-release-packaging.sh` (the packaging contract suite) and the
  manual `Package Demo` workflow (`scripts/package-demo.sh`) are run by hand;
  no scheduled job runs them. The CI `lint` job runs only
  `scripts/test-release-packaging.sh --version-helpers-only`: the toolchain
  version helpers against stub tools, with no build.

**Before tagging**, run a Release dry run (`dry_run=true` dispatch of
`release.yml`) on the tag commit and wait for it to pass. That pre-tag dry run
catches a change that breaks packaging; the merge does not.

Pull-request CI never signs with a Developer ID, never notarizes, never uploads
app artifacts, and never creates a GitHub Release. The Developer ID → notarize
→ staple → Gatekeeper path has no PR coverage by construction. It needs
`release` environment secrets and runs only on a `vX.Y.Z` tag push.

---

## Artifact naming

| Artifact | Purpose |
|----------|---------|
| `RunPlayStudio-<ver>-macos-arm64.zip` | Official downloadable app archive |
| `RunPlayStudio-<ver>-release.json` | Machine-readable release record |
| `SHA256SUMS` | Checksums for published files |

Architecture is **arm64 only**, not universal. Do not label otherwise.

---

## Release manifest

`RunPlayStudio-<ver>-release.json` records product metadata, commit SHA, tag (or
null), toolchain versions, artifact hash/size, signing mode, hardened-runtime
flag, and notarization / stapling / Gatekeeper statuses.

Statuses are written from **actual command results**. Requesting notarization
does not set `"notarization_status": "accepted"`.

Dry runs set `"dry_run": true`. Production publish refuses a dry-run manifest.
The publish job downloads the artifact set. Before it creates the release, it
revalidates `SHA256SUMS`, version, tag, commit, artifact hash and size,
architecture, signing mode, hardened runtime, and
notarization/stapling/Gatekeeper states.

---

## Privacy

Release and demo bundles contain only:

- application code;
- approved synthetic demo resources, under `Contents/Resources/Resources`;
- the package's resource bundles (Core and Platform strings, ZIPFoundation's
  privacy manifest).

They must not contain:

- user `manifest.json` / `session.json` libraries;
- imported workout snapshots;
- exports;
- certificates, API keys, or keychains.

Notarization uploads the **app archive** to Apple for malware scanning. No user
workout library is packaged or uploaded. Signing and notarization are not
product telemetry.

See also [privacy.md](privacy.md) and [private-data.md](private-data.md).

---

## Icon

No approved custom `.icns` is checked in for v0.1. The pipeline does not invent
a low-quality icon or pull artwork from the internet. Finder/Dock use the
default executable icon until a designed asset is added deliberately.

---

## Third-party licenses

Binary distribution includes **ZIPFoundation 0.9.20** (MIT), the package's
single remote SwiftPM dependency. It is exact-pinned in `Package.swift`, and
`Package.resolved` records the resolved revision. See
[THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md); the licence text lives
in the upstream repository. The pin and bump rules are in the
[rulings register](rulings.md#zipfoundation-exact-pin).

---

## Verification after download

```bash
shasum -a 256 -c SHA256SUMS
ditto -x -k RunPlayStudio-0.1.0-macos-arm64.zip ./extracted
codesign --verify --deep --strict --verbose=2 ./extracted/RunPlayStudio.app
codesign -dvvv ./extracted/RunPlayStudio.app
xcrun stapler validate ./extracted/RunPlayStudio.app   # official only
spctl --assess --type execute --verbose=4 ./extracted/RunPlayStudio.app
```

Ad-hoc dry-run artifacts are **not** expected to pass Gatekeeper.

---

## Rollback

- Do not delete Git tags casually. If a tag must be retracted, remove the
  GitHub Release assets. After the fix, publish a higher build number or patch
  version.
- Yanked releases should be marked on the GitHub Release notes.
- Rotate Developer ID certificates and App Store Connect API keys if leaked.
  Update the environment secrets. Re-run production packaging only after
  rotation.

---

## Troubleshooting notarization

- Confirm Developer ID Application (not Mac Development) identity
- Confirm hardened runtime and secure timestamp
- Inspect the notarytool log for the failing submission id (sanitized; no secrets):

  ```bash
  xcrun notarytool log <submission-id> \
    --key "$NOTARY_KEY" --key-id "$KEY_ID" --issuer "$ISSUER_ID"
  ```
- Ensure no unexpected nested unsigned Mach-O code
- Retry only after you fix the root cause. Do not publish a failed
  notarization.

---

## Out of scope for this pipeline

- Mac App Store / TestFlight / Sparkle auto-update
- DMG installer
- Intel / universal binaries
- iOS / HealthKit
- Sandbox migration
- Telemetry, accounts, cloud backends
