#!/usr/bin/env bash
# check-localization.sh — Fail when a String Catalog is out of step with the
# source, or when a live key lacks a zh-Hans or zh-Hant translation.
#
# Usage:
#   ./scripts/check-localization.sh             # build, then check
#   ./scripts/check-localization.sh --update    # sync catalogs: add new keys,
#                                               # drop stale ones, then report
#                                               # untranslated keys
#   ./scripts/check-localization.sh --skip-build [--derived-data <dir>] [--update]
#                                               # read a build you already made
#
# One xcodebuild build of the RunPlayStudio scheme, in the workspace, extracts
# the strings of both modules. With SWIFT_EMIT_LOC_STRINGS=YES the Swift
# compiler writes every localizable literal (SwiftUI LocalizedStringKey
# arguments, String(localized:), and the module helpers coreLocalized and
# studioLocalized, whose parameters are String.LocalizationValue) into one
# .stringsdata file per source file, under the derived data folder. The project
# sets that flag for the app; the command line sets it for the package.
# scripts/check-localization.py then merges the files into a temporary copy of
# each module catalog with `xcrun xcstringstool sync`, exactly as Xcode would,
# and compares.
#
# The default derived data folder is .build/xcode. CI builds the app and its
# tests there with the same flag, so CI passes --skip-build and does not build
# again. The checker reads only sources under each module's Sources directory,
# so the test targets of such a build do not matter.
#
# macOS only: xcstringstool ships with Xcode.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
DERIVED_DATA="$REPO_ROOT/.build/xcode"
SKIP_BUILD=0
UPDATE_ARGS=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    --update) UPDATE_ARGS=(--update); shift ;;
    --skip-build) SKIP_BUILD=1; shift ;;
    --derived-data)
      [[ $# -ge 2 ]] || { printf '%s needs a value\n' "$1" >&2; exit 2; }
      DERIVED_DATA="$2"
      shift 2
      ;;
    -h|--help)
      sed -n '2,29p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      printf 'unknown option: %s (use --help)\n' "$1" >&2
      exit 2
      ;;
  esac
done

if ! xcrun --find xcstringstool >/dev/null 2>&1; then
  printf 'xcstringstool not found; check-localization.sh needs Xcode\n' >&2
  exit 2
fi

if [[ "$SKIP_BUILD" -eq 0 ]]; then
  xcodebuild build \
    -workspace "$REPO_ROOT/RunPlayStudio.xcworkspace" \
    -scheme RunPlayStudio \
    -configuration Debug \
    -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath "$DERIVED_DATA" \
    -disableAutomaticPackageResolution \
    SWIFT_SUPPRESS_WARNINGS=NO \
    SWIFT_EMIT_LOC_STRINGS=YES
fi

INTERMEDIATES="$DERIVED_DATA/Build/Intermediates.noindex"
if [[ -z "$(find "$INTERMEDIATES" -name '*.stringsdata' -print -quit 2>/dev/null)" ]]; then
  printf 'no .stringsdata under %s; build the RunPlayStudio scheme with SWIFT_EMIT_LOC_STRINGS=YES first\n' \
    "$DERIVED_DATA" >&2
  exit 2
fi

python3 "$SCRIPT_DIR/check-localization.py" \
  --repo-root "$REPO_ROOT" \
  --stringsdata-root "$INTERMEDIATES" \
  "${UPDATE_ARGS[@]+"${UPDATE_ARGS[@]}"}"
