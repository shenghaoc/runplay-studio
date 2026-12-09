# RunPlay Studio Manual Testing

This page holds the procedures for building and launching the app to check a
change in it. It defines no checklist:
[verification](verification.md#validation) says what a UI change needs. These
checks supplement the automated suites (the package's `swift test` and the
app's `xcodebuild` tests). Do not commit local workout files or
generated exports.

## Building and running the app

The app is the `RunPlayStudio` target of `RunPlayStudio.xcodeproj`. In Xcode,
open the project, select the **RunPlayStudio** scheme and **My Mac**, and press
⌘R (not in the Xcode 26.6 IDE, which cannot build the local package; see
[verification](verification.md#validation)). From the command line, build the debug app and open it:

```bash
xcodebuild build -project RunPlayStudio.xcodeproj -scheme RunPlayStudio -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/xcode SWIFT_SUPPRESS_WARNINGS=NO && open .build/xcode/Build/Products/Debug/RunPlayStudio.app
```

A check that needs launch arguments or environment variables launches that
bundle's executable,
`.build/xcode/Build/Products/Debug/RunPlayStudio.app/Contents/MacOS/RunPlayStudio`,
directly.

### A dev app with its own identifier

Some checks launch a copy of the app with a `dev.local.runplay.*`
bundle identifier, so its preferences and window state stay apart from the
real app's. Build the `RunPlayStudio` scheme, copy the app out of the derived
data, set the identifier on the copy, and sign the copy ad hoc again (the
build signs ad hoc, and the identifier edit breaks that seal). Copy the
release build from its own derived data: a debug app in `.build/xcode` that
a test build has touched embeds the unsigned `RunPlayStudioTests.xctest`,
and `codesign` then rejects the copy. Do not pass
`PRODUCT_BUNDLE_IDENTIFIER` to `xcodebuild`: a command-line setting reaches
every target, the package's resource bundles too. For example, a release
build at `/tmp/dev/RunPlayStudio.app` with identifier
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

Use the warning-clean SwiftPM and Xcode commands in
[verification](verification.md#validation) and live CI for
automated status. The accessibility conventions are in
[accessibility-audit.md](accessibility-audit.md).

## Running a check against a throwaway library

Set `RUNPLAY_LIBRARY_ROOT` to point the app at a scratch library instead of
`~/Library/Application Support/RunPlayStudio`:

```bash
RUNPLAY_LIBRARY_ROOT=/tmp/runplay-check .build/xcode/Build/Products/Debug/RunPlayStudio.app/Contents/MacOS/RunPlayStudio
```

`HOME` does not do this: Application Support resolves through the OS, not the
environment, so a launch without the override opens the real library — and on
an analysis-version bump migrates and rewrites every workout in it. Use the
override for any check that imports, deletes, or migrates.
