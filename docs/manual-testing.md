# RunPlay Studio Manual Testing

This page holds the procedures to build and launch the app to check a change
in it. It defines no checklist:
[verification](verification.md#validation) says what a UI change needs. These
checks supplement the automated suites (the package's `swift test` and the
app's `xcodebuild` tests). Do not commit local workout files or generated
exports.

## Building and running the app

The app is the `RunPlayStudio` target of `RunPlayStudio.xcodeproj`. In Xcode,
open the project, select the **RunPlayStudio** scheme and **My Mac**, and press
⌘R. This does not work in the Xcode 26.6 IDE, which cannot build the local
package (see [verification](verification.md#validation)). From the command
line, build the debug app and open it:

```bash
xcodebuild build -project RunPlayStudio.xcodeproj -scheme RunPlayStudio -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/xcode SWIFT_SUPPRESS_WARNINGS=NO && open .build/xcode/Build/Products/Debug/RunPlayStudio.app
```

A check that needs launch arguments or environment variables launches the
executable of that bundle directly:
`.build/xcode/Build/Products/Debug/RunPlayStudio.app/Contents/MacOS/RunPlayStudio`.

### A dev app with its own identifier

Some checks launch a copy of the app with a `dev.local.runplay.*`
bundle identifier. This keeps its preferences and window state apart from
those of the real app. Build the `RunPlayStudio` scheme and copy the app out
of the derived data. Set the identifier on the copy, then sign the copy ad hoc
again: the build signs ad hoc, and the identifier edit breaks that seal.

Copy the release build from its own derived data. A debug app in
`.build/xcode` that a test build has touched embeds the unsigned
`RunPlayStudioTests.xctest`, and `codesign` then rejects the copy. Do not pass
`PRODUCT_BUNDLE_IDENTIFIER` to `xcodebuild`: a command-line setting reaches
every target, including the resource bundles of the package. For example, a
release build at `/tmp/dev/RunPlayStudio.app` with identifier
`dev.local.runplay.example`:

```bash
xcodebuild build -project RunPlayStudio.xcodeproj -scheme RunPlayStudio \
  -configuration Release -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .build/xcode-dev SWIFT_SUPPRESS_WARNINGS=NO
rm -rf /tmp/dev/RunPlayStudio.app && mkdir -p /tmp/dev
ditto .build/xcode-dev/Build/Products/Release/RunPlayStudio.app /tmp/dev/RunPlayStudio.app
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier dev.local.runplay.example' \
  /tmp/dev/RunPlayStudio.app/Contents/Info.plist
codesign --force --sign - /tmp/dev/RunPlayStudio.app
codesign --verify --strict /tmp/dev/RunPlayStudio.app
```

For automated status, use live CI and the warning-clean SwiftPM and Xcode
commands in [verification](verification.md#validation). The accessibility
conventions are in [accessibility-audit.md](accessibility-audit.md).

## Running a check against a throwaway library

Set `RUNPLAY_LIBRARY_ROOT` to point the app at a scratch library instead of
`~/Library/Application Support/RunPlayStudio`:

```bash
RUNPLAY_LIBRARY_ROOT=/tmp/runplay-check .build/xcode/Build/Products/Debug/RunPlayStudio.app/Contents/MacOS/RunPlayStudio
```

`HOME` does not do this. Application Support resolves through the OS, not the
environment. A launch without the override opens the real library. On an
analysis-version bump, that launch also migrates and rewrites every workout in
the library. Use the override for any check that imports, deletes or migrates.
