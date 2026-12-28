# Third-Party Notices

## ZIPFoundation

- **Version:** 0.9.20, exact-pinned (`.package(url:…, exact: "0.9.20")` in
  `Package.swift`); `Package.resolved` records resolved revision
  `22787ffb59de99e5dc1fbfe80b19c97a904ad48d` for that tag.
- **Acquisition:** remote SwiftPM dependency of the root package. A bump is a
  manual, reviewable edit to the pin in `Package.swift`
  ([ruling](docs/rulings.md#zipfoundation-exact-pin)).
- **Upstream:** https://github.com/weichsel/ZIPFoundation
- **License:** MIT (see the upstream repository's `LICENSE`).
- **Purpose:** ZIP container read access for local Strava bulk-export and Apple
  Health archive import, in `RunPlayCore` only.
- **Security review notes:**
  - CVE-2023-39138 (Zip Slip / path traversal) affected ZIPFoundation
    **below 0.9.18** during *extraction to disk*. The fix landed in 0.9.18,
    so the pinned 0.9.20 includes it.
  - RunPlay Studio **never extracts the full archive to a temporary directory**.
  - `WorkoutArchivePathValidator` validates entry paths before use.
  - Entry data is read into bounded memory with centralized size and ratio limits.
  - `StravaArchiveService` rejects non-file URLs before it opens any archive.
    Upstream 0.9.20 does not itself enforce a local-file-URL scheme in
    `Archive(url:)`.

## Garmin FIT Swift SDK

- **Version:** 21.223.0, exact-pinned (`.package(url:…, exact: "21.223.0")` in
  `Package.swift`); `Package.resolved` records resolved revision
  `ba19a8a8c3c4162af3c437c626e63640e78ac5b0` for that tag.
- **Acquisition:** remote SwiftPM dependency of the root package, used
  unmodified ([ruling](docs/rulings.md#garmin-fit-sdk)).
- **Upstream:** https://github.com/garmin/fit-swift-sdk
- **License:** Flexible and Interoperable Data Transfer (FIT) Protocol License
  Agreement (see the upstream repository's `LICENSE.txt`). It is not an
  open-source license: either party may end it with 30 days' written notice.
- **Purpose:** decodes FIT activity files in `RunPlayCore` only.

## swift-collections

- **Version:** 1.7.8, resolved through the Garmin FIT Swift SDK's
  requirement (`from: "1.2.0"`); `Package.resolved` records revision
  `c423e344e9d88520855da70b8e51c38624895e8b`.
- **Acquisition:** transitive SwiftPM dependency of the Garmin FIT Swift SDK.
- **Upstream:** https://github.com/apple/swift-collections
- **License:** Apache License 2.0 (see the upstream repository's `LICENSE.txt`).
- **Purpose:** `OrderedCollections`, used inside the FIT SDK.

## Phosphor Icons

- **Used:** the "person-simple-run" icon. The runner in the app icon
  (`RunPlayStudio/AppIcon.icon`) is drawn from it, with changes.
- **Upstream:** https://github.com/phosphor-icons/core
- **License:** MIT, Copyright (c) 2023 Phosphor Icons. The full text is in
  [phosphor-icons.txt](RunPlayStudio/Resources/Licenses/phosphor-icons.txt), and
  the app contains that file.

## Test-only packages

The tests link these packages. The app does not contain them, so the release
`.dmg` does not carry their license texts.

- **swift-snapshot-testing** 1.19.7, exact-pinned, MIT:
  https://github.com/pointfreeco/swift-snapshot-testing. It resolves
  swift-custom-dump and swift-issue-reporting (both MIT) and swift-syntax
  (Apache License 2.0).
- **swift-numerics** 1.1.1, exact-pinned, Apache License 2.0:
  https://github.com/apple/swift-numerics.
