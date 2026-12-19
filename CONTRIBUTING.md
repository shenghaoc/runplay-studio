# Contributing

RunPlay Studio follows the rules in its [constitution](docs/constitution.md).

## Workflow

1. Find the module that owns the behavior in the
   [architecture](docs/architecture.md). The [engine policy](docs/engine.md#engine-policy)
   applies to `RunPlayEngine` and its Core adapters.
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

## Build from source

**Requirements**

- A Mac with Apple silicon (arm64) and macOS 26.0 or later.
- Xcode 26.6 or later to build from the command line. Xcode 27.2 or later to
  run from the Xcode IDE (27.0 and 27.1 not tested). Select Xcode with
  `xcode-select` and accept its licence. No Apple ID, team or certificate is
  needed: the project signs the app ad hoc.

**In Xcode.** Open `RunPlayStudio.xcodeproj`, select the **RunPlayStudio**
scheme and **My Mac**, and press **⌘R**. The first ⌘R may ask for your password
to let Xcode's debugger run. To run every test, open `RunPlayStudio.xcworkspace`
and press **⌘U**: the scheme's test plan lists the Studio and the package tests.

**On the command line.**

```bash
git clone https://github.com/shenghaoc/runplay-studio.git
cd runplay-studio
xcodebuild build -quiet -project RunPlayStudio.xcodeproj -scheme RunPlayStudio \
  -configuration Release -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .build/xcode-release -disableAutomaticPackageResolution \
  SWIFT_SUPPRESS_WARNINGS=NO
open .build/xcode-release/Build/Products/Release/RunPlayStudio.app
```

An app that you build yourself is not quarantined, so macOS opens it without a
Gatekeeper prompt. [verification](docs/verification.md#validation) explains
`SWIFT_SUPPRESS_WARNINGS=NO` and lists the test commands.
