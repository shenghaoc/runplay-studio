#!/usr/bin/env bash
# Shared helpers for RunPlay Studio packaging and release tooling. The app is
# built by `xcodebuild archive` of RunPlayStudio.xcodeproj; these helpers
# validate, sign, zip and describe the app taken from the archive.
# Source this file; do not execute it directly.
#
# Safe to source multiple times. Never prints secrets.

if [[ -n "${RUNPLAY_RELEASE_COMMON_LOADED:-}" ]]; then
  return 0 2>/dev/null || exit 0
fi
RUNPLAY_RELEASE_COMMON_LOADED=1

# ---------------------------------------------------------------------------
# Product constants (single source of packaging identity)
# ---------------------------------------------------------------------------
RUNPLAY_PRODUCT_NAME="RunPlayStudio"
RUNPLAY_PRODUCT_DISPLAY_NAME="RunPlay Studio"
RUNPLAY_BUNDLE_IDENTIFIER="com.shenghaoc.runplay-studio"
RUNPLAY_MINIMUM_SYSTEM_VERSION="26.0"
RUNPLAY_SUPPORTED_ARCHITECTURE="arm64"
RUNPLAY_EXECUTABLE_NAME="RunPlayStudio"
# RunPlayStudio is the app target of RunPlayStudio.xcodeproj, so its own
# resources live in the main bundle: the demo workouts under
# Contents/Resources/Resources (the RunPlayStudio/Resources folder, copied as a
# folder) and the compiled Studio catalog in Contents/Resources/<lang>.lproj.
# shellcheck disable=SC2034 # sourced by bundle assembly and verification scripts
RUNPLAY_STUDIO_RESOURCES_DIR="Resources"
# shellcheck disable=SC2034 # sourced by bundle assembly and verification scripts
RUNPLAY_STUDIO_RESOURCE_SAMPLE="Resources/sample_run.json"
# Every SwiftPM resource bundle the app reads at runtime, space-separated (bash
# 3.2 has no portable way to export arrays through `source`). Xcode builds them
# from the local package, named <package>_<target>: the Core and Platform
# bundles carry those modules' String Catalogs. SwiftPM's generated
# `Bundle.module` traps on first use when its bundle is missing, so assembly
# and verification both require the whole set.
# shellcheck disable=SC2034 # sourced by bundle assembly and verification scripts
RUNPLAY_RESOURCE_BUNDLE_NAMES="RunPlayStudio_RunPlayCore.bundle RunPlayStudio_RunPlayPlatform.bundle"
# Languages the app ships, in CFBundleLocalizations order; English is the
# development language. Must match RunPlayStudio/Info.plist.
# shellcheck disable=SC2034 # sourced by bundle assembly and verification scripts
RUNPLAY_LOCALIZATIONS="en zh-Hans zh-Hant"

# The one build setting every xcodebuild call passes. Xcode 26.6 builds the
# local package's targets with -suppress-warnings (SWIFT_SUPPRESS_WARNINGS=YES),
# which clashes with the -warnings-as-errors that Package.swift's
# .treatAllWarnings(as: .error) adds ("conflicting options '-warnings-as-errors'
# and '-suppress-warnings'"); Xcode 27.2 does not suppress them. Turning the
# suppression off lets both build. It lowers no warning level: our targets keep
# warnings as errors, and ZIPFoundation's warnings become visible.
# shellcheck disable=SC2034 # sourced by the scripts that run xcodebuild
RUNPLAY_XCODEBUILD_PACKAGE_WARNINGS="SWIFT_SUPPRESS_WARNINGS=NO"

# Max practical CFBundleVersion digit length (prevents absurd values).
RUNPLAY_MAX_BUILD_NUMBER_DIGITS=9

# ---------------------------------------------------------------------------
# Logging
# ---------------------------------------------------------------------------
release_log() {
  printf '==> %s\n' "$*"
}

release_warn() {
  printf 'WARNING: %s\n' "$*" >&2
}

release_die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

# ---------------------------------------------------------------------------
# Version / build-number validation
# ---------------------------------------------------------------------------

# Read VERSION file (first non-empty line). Allow one trailing newline only
# in the file content after trim of the single line.
release_read_version_file() {
  local version_file="${1:-}"
  [[ -n "$version_file" ]] || release_die "release_read_version_file: path required"
  [[ -f "$version_file" ]] || release_die "VERSION file not found: $version_file"

  local raw
  raw="$(tr -d '\r' <"$version_file")"
  # Reject if more than one trailing newline or interior newlines after strip.
  local line_count
  line_count="$(printf '%s' "$raw" | wc -l | tr -d ' ')"
  # If file is "0.1.0\n", printf of raw has 0 newlines when we strip trailing...
  # Count actual lines in file:
  line_count="$(wc -l <"$version_file" | tr -d ' ')"
  if [[ "$line_count" -gt 1 ]]; then
    release_die "VERSION file must contain a single line (found $line_count lines): $version_file"
  fi

  local version
  version="$(printf '%s' "$raw" | tr -d '\n')"
  release_validate_version "$version"
  printf '%s' "$version"
}

# Semantic version: exactly three nonnegative integer components, no v prefix,
# no prerelease, no whitespace.
release_validate_version() {
  local version="${1:-}"
  if [[ -z "$version" ]]; then
    release_die "version must not be blank"
  fi
  if [[ "$version" =~ [[:space:]] ]]; then
    release_die "version must not contain whitespace: '$version'"
  fi
  if [[ "$version" == v* ]]; then
    release_die "version must not include a leading 'v' (got '$version'); use x.y.z"
  fi
  if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    release_die "version must be exactly three nonnegative integer components (x.y.z); got '$version'"
  fi
  # Reject leading-zero multi-digit components? Product allows 0.1.0; reject only negatives (regex already).
  # Explicitly reject empty components already covered by regex.
  return 0
}

# Positive integer build number: digits only, > 0, bounded length.
release_validate_build_number() {
  local build="${1:-}"
  if [[ -z "$build" ]]; then
    release_die "build number must not be blank"
  fi
  if [[ "$build" =~ [[:space:]] ]]; then
    release_die "build number must not contain whitespace: '$build'"
  fi
  if [[ ! "$build" =~ ^[0-9]+$ ]]; then
    release_die "build number must contain digits only: '$build'"
  fi
  if [[ "$build" =~ ^0 ]]; then
    # Allow only if the whole value is not zero — reject 0, 00, 01, etc.
    if [[ "$build" == "0" ]] || [[ "$build" =~ ^0[0-9] ]]; then
      release_die "build number must be a positive integer without leading zeros: '$build'"
    fi
  fi
  # Positive: reject 0 already; any other all-digit string starting without 0 is >= 1.
  if (( 10#$build < 1 )); then
    release_die "build number must be greater than zero: '$build'"
  fi
  if (( ${#build} > RUNPLAY_MAX_BUILD_NUMBER_DIGITS )); then
    release_die "build number exceeds maximum length of $RUNPLAY_MAX_BUILD_NUMBER_DIGITS digits: '$build'"
  fi
  return 0
}

# Tag form: v<VERSION contents>
release_validate_release_tag() {
  local tag="${1:-}"
  local expected_version="${2:-}"
  if [[ -z "$tag" ]]; then
    release_die "release tag must not be blank"
  fi
  if [[ ! "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    release_die "release tag must match vX.Y.Z; got '$tag'"
  fi
  local tag_version="${tag#v}"
  release_validate_version "$tag_version"
  if [[ -n "$expected_version" && "$tag_version" != "$expected_version" ]]; then
    release_die "release tag '$tag' does not match VERSION '$expected_version'"
  fi
  return 0
}

release_validate_architecture() {
  local arch="${1:-}"
  if [[ "$arch" != "$RUNPLAY_SUPPORTED_ARCHITECTURE" ]]; then
    release_die "unsupported architecture '$arch' (only $RUNPLAY_SUPPORTED_ARCHITECTURE is supported)"
  fi
}

release_validate_bundle_identifier() {
  local identifier="${1:-}"
  if [[ -z "$identifier" ]]; then
    release_die "bundle identifier must not be blank"
  fi
  if [[ "$identifier" != *.* ]] || [[ "$identifier" == *..* ]] || \
      [[ ! "$identifier" =~ ^[A-Za-z0-9][A-Za-z0-9.-]*[A-Za-z0-9]$ ]]; then
    release_die "invalid bundle identifier: '$identifier'"
  fi
}

# Validate that a production tag is an annotated tag whose peeled commit is
# exactly the current checkout. The tag's version syntax is validated
# separately by release_validate_release_tag.
release_validate_annotated_tag_at_head() {
  local repo_root="${1:?}"
  local tag="${2:?}"
  local tag_ref="refs/tags/$tag"
  local object_type
  object_type="$(git -C "$repo_root" cat-file -t "$tag_ref" 2>/dev/null || true)"
  if [[ "$object_type" != "tag" ]]; then
    release_die "release tag '$tag' must exist locally as an annotated tag"
  fi

  local tag_commit head_commit
  tag_commit="$(git -C "$repo_root" rev-list -n 1 "$tag_ref")"
  head_commit="$(git -C "$repo_root" rev-parse HEAD)"
  if [[ "$tag_commit" != "$head_commit" ]]; then
    release_die "release tag '$tag' points to $tag_commit, not current HEAD $head_commit"
  fi
}

# ---------------------------------------------------------------------------
# Paths / artifacts
# ---------------------------------------------------------------------------

release_versioned_stem() {
  local version="${1:?}"
  local arch="${2:-$RUNPLAY_SUPPORTED_ARCHITECTURE}"
  printf 'RunPlayStudio-%s-macos-%s' "$version" "$arch"
}

release_artifact_app_name() {
  # Outer directory name for versioned app placement (optional).
  # Internal bundle remains RunPlayStudio.app.
  release_versioned_stem "$@"
}

release_artifact_zip_name() {
  printf '%s.zip' "$(release_versioned_stem "$@")"
}

release_artifact_manifest_name() {
  local version="${1:?}"
  printf 'RunPlayStudio-%s-release.json' "$version"
}

# ---------------------------------------------------------------------------
# Building the app: xcodebuild archive of RunPlayStudio.xcodeproj
# ---------------------------------------------------------------------------

# The app inside an archive.
release_archived_app() {
  local archive="${1:?}"
  printf '%s/Products/Applications/%s.app' "$archive" "$RUNPLAY_PRODUCT_NAME"
}

# Archive the RunPlayStudio scheme in Release: arm64, this release's version
# and build number from build settings. Code signing is off here
# (CODE_SIGNING_ALLOWED=NO), so the archived app carries only the linker's
# signature on its executable, as a SwiftPM build did; packaging then signs
# the copy for its mode (release_codesign_bundle: ad hoc, or Developer ID with
# the hardened runtime), and an unsigned demo stays unsigned. A development
# build (⌘R, xcodebuild build) is signed ad hoc by the project's settings.
# The archive itself is never distributed.
release_xcode_archive() {
  local repo_root="${1:?}"
  local archive="${2:?}"
  local version="${3:?}"
  local build_number="${4:?}"
  local derived_data="${5:-$repo_root/.build/xcode-archive}"

  release_validate_version "$version"
  release_validate_build_number "$build_number"
  rm -rf "$archive"
  release_log "Archiving $RUNPLAY_PRODUCT_NAME (Release, version=$version build=$build_number)..."
  xcodebuild archive \
    -project "$repo_root/$RUNPLAY_PRODUCT_NAME.xcodeproj" \
    -scheme "$RUNPLAY_PRODUCT_NAME" \
    -configuration Release \
    -destination 'generic/platform=macOS' \
    -archivePath "$archive" \
    -derivedDataPath "$derived_data" \
    -disableAutomaticPackageResolution \
    "$RUNPLAY_XCODEBUILD_PACKAGE_WARNINGS" \
    MARKETING_VERSION="$version" \
    CURRENT_PROJECT_VERSION="$build_number" \
    CODE_SIGNING_ALLOWED=NO \
    || release_die "xcodebuild archive failed"
  [[ -d "$(release_archived_app "$archive")" ]] || \
    release_die "archive has no $RUNPLAY_PRODUCT_NAME.app: $archive"
}

# Refuse an app that lacks what the runtime needs: the executable, Studio's
# demo resources, every package resource bundle (their generated Bundle.module
# traps when one is missing), and the compiled strings of every shipped
# language in the main bundle. Also refuse an app whose version, build number
# or identifier is not this release's. verify-app-bundle.sh checks the
# finished bundle again after signing.
release_validate_built_app() {
  local app="${1:?}"
  local version="${2:?}"
  local build_number="${3:?}"
  local resources="$app/Contents/Resources"
  local plist="$app/Contents/Info.plist"

  [[ -d "$app" ]] || release_die "built app not found: $app"
  [[ -f "$app/Contents/MacOS/$RUNPLAY_EXECUTABLE_NAME" ]] || \
    release_die "release binary not found at $app/Contents/MacOS/$RUNPLAY_EXECUTABLE_NAME"
  [[ -f "$resources/$RUNPLAY_STUDIO_RESOURCE_SAMPLE" ]] || \
    release_die "Studio resources not found at $resources/$RUNPLAY_STUDIO_RESOURCE_SAMPLE (demo resources required)"
  local bundle_name language
  for bundle_name in $RUNPLAY_RESOURCE_BUNDLE_NAMES; do
    [[ -d "$resources/$bundle_name" ]] || \
      release_die "SwiftPM resource bundle not found at $resources/$bundle_name (localized strings required)"
  done
  for language in $RUNPLAY_LOCALIZATIONS; do
    [[ "$language" == "en" ]] && continue
    [[ -f "$resources/$language.lproj/Localizable.strings" ]] || \
      release_die "compiled $language strings missing from $app (String Catalog not compiled?)"
  done
  [[ -f "$plist" ]] || release_die "Info.plist missing from $app"
  local got_version got_build got_identifier
  got_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist" 2>/dev/null || true)"
  got_build="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist" 2>/dev/null || true)"
  got_identifier="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist" 2>/dev/null || true)"
  [[ "$got_version" == "$version" ]] || \
    release_die "built app has version '$got_version', expected $version"
  [[ "$got_build" == "$build_number" ]] || \
    release_die "built app has build number '$got_build', expected $build_number"
  [[ "$got_identifier" == "$RUNPLAY_BUNDLE_IDENTIFIER" ]] || \
    release_die "built app has bundle identifier '$got_identifier', expected $RUNPLAY_BUNDLE_IDENTIFIER"
}

# ---------------------------------------------------------------------------
# SHA-256 helpers (portable macOS)
# ---------------------------------------------------------------------------

release_sha256_file() {
  local path="${1:?}"
  [[ -f "$path" ]] || release_die "file for checksum not found: $path"
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$path" | awk '{print $1}'
  elif command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$path" | awk '{print $1}'
  else
    release_die "neither shasum nor sha256sum is available"
  fi
}

# Write SHA256SUMS in standard "hash  filename" form (two spaces).
release_write_sha256sums() {
  local output_file="${1:?}"
  shift
  local path base hash
  : >"$output_file"
  for path in "$@"; do
    [[ -f "$path" ]] || release_die "missing artifact for SHA256SUMS: $path"
    base="$(basename "$path")"
    hash="$(release_sha256_file "$path")"
    printf '%s  %s\n' "$hash" "$base" >>"$output_file"
  done
}

release_validate_sha256sums() {
  local sums_file="${1:?}"
  local dir
  dir="$(cd "$(dirname "$sums_file")" && pwd)"
  [[ -f "$sums_file" ]] || release_die "SHA256SUMS not found: $sums_file"
  (
    cd "$dir" || release_die "cannot enter checksum directory: $dir"
    if command -v shasum >/dev/null 2>&1; then
      shasum -a 256 -c "$(basename "$sums_file")"
    else
      sha256sum -c "$(basename "$sums_file")"
    fi
  )
}

# ---------------------------------------------------------------------------
# Git metadata (best-effort; never fails hard for dirty when not required)
# ---------------------------------------------------------------------------

release_git_commit_sha() {
  local repo_root="${1:-.}"
  if git -C "$repo_root" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    git -C "$repo_root" rev-parse HEAD
  else
    printf 'unknown'
  fi
}

release_require_clean_worktree() {
  local repo_root="${1:-.}"
  if [[ -n "$(git -C "$repo_root" status --porcelain 2>/dev/null)" ]]; then
    release_die "working tree is dirty; commit or stash changes before production release packaging"
  fi
}

# ---------------------------------------------------------------------------
# JSON string escape (minimal)
# ---------------------------------------------------------------------------

release_json_escape() {
  local s="${1-}"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  s="${s//$'\n'/\\n}"
  s="${s//$'\r'/\\r}"
  s="${s//$'\t'/\\t}"
  printf '%s' "$s"
}

# ---------------------------------------------------------------------------
# Toolchain versions (best-effort)
# ---------------------------------------------------------------------------

# Each helper captures the tool's whole output before it parses it. A pipeline
# such as `xcodebuild -version | head -n 1` fails under `set -o pipefail` when
# `head` exits early and the producer dies of SIGPIPE; a `|| printf unknown`
# fallback then appends "unknown" to the real value. Each helper prints exactly
# one line-free token: the version, or `unknown`.

release_swift_version() {
  local out
  if command -v swift >/dev/null 2>&1 && out="$(swift --version 2>/dev/null)" &&
    [[ "$out" =~ Swift\ version\ ([0-9]+\.[0-9]+(\.[0-9]+)?) ]]; then
    printf '%s' "${BASH_REMATCH[1]}"
  else
    printf 'unknown'
  fi
}

release_xcode_version() {
  local out
  if command -v xcodebuild >/dev/null 2>&1 && out="$(xcodebuild -version 2>/dev/null)" &&
    [[ "${out%%$'\n'*}" =~ ^Xcode\ ([^[:space:]]+) ]]; then
    printf '%s' "${BASH_REMATCH[1]}"
  else
    printf 'unknown'
  fi
}

# ---------------------------------------------------------------------------
# Find Mach-O code objects under a bundle (not ordinary resources).
# Prints absolute paths, one per line.
# ---------------------------------------------------------------------------

release_find_macho_code_objects() {
  # Bash 3.2 compatible (macOS /bin/bash). No associative arrays.
  local app_path="${1:?}"
  [[ -d "$app_path" ]] || release_die "app bundle not found: $app_path"

  local tmp_list
  tmp_list="$(mktemp "${TMPDIR:-/tmp}/runplay-macho.XXXXXX")"
  # Structured locations plus any executable-bit files under Contents.
  {
    find "$app_path/Contents" \( \
      -path '*/MacOS/*' -o \
      -path '*/Frameworks/*' -o \
      -path '*/PlugIns/*' -o \
      -path '*/XPCServices/*' -o \
      -path '*/Helpers/*' -o \
      -path '*/Library/*' \
      \) -type f 2>/dev/null || true
    find "$app_path/Contents" -type f -perm -111 2>/dev/null || true
  } | LC_ALL=C sort -u >"$tmp_list"

  local path
  while IFS= read -r path; do
    [[ -n "$path" ]] || continue
    if file -b "$path" 2>/dev/null | grep -q 'Mach-O'; then
      printf '%s\n' "$path"
    fi
  done <"$tmp_list"
  rm -f "$tmp_list"
}

# Sign code objects inside-out: nested first, then outer bundle.
# identity: "-" for ad-hoc, or a Developer ID Application identity string.
release_codesign_bundle() {
  local app_path="${1:?}"
  local identity="${2:?}"
  local mode="${3:?}" # adhoc | developer-id

  local -a nested=()
  local path
  while IFS= read -r path; do
    [[ -n "$path" ]] || continue
    # Skip the main executable; it is signed with the outer bundle.
    if [[ "$path" == "$app_path/Contents/MacOS/$RUNPLAY_EXECUTABLE_NAME" ]]; then
      continue
    fi
    nested+=("$path")
  done < <(release_find_macho_code_objects "$app_path")

  local obj
  for obj in "${nested[@]+"${nested[@]}"}"; do
    release_log "Signing nested code: $obj"
    if [[ "$mode" == "developer-id" ]]; then
      codesign --force --options runtime --timestamp --sign "$identity" "$obj"
    else
      codesign --force --sign "$identity" "$obj"
    fi
  done

  release_log "Signing outer bundle: $app_path"
  if [[ "$mode" == "developer-id" ]]; then
    codesign --force --options runtime --timestamp --sign "$identity" "$app_path"
  else
    codesign --force --sign "$identity" "$app_path"
  fi
}

# ---------------------------------------------------------------------------
# Dependency summary for manifest (ZIPFoundation vendored)
# ---------------------------------------------------------------------------

release_dependency_summary() {
  printf 'ZIPFoundation 0.9.20 (vendored MIT, ThirdParty/ZIPFoundation)'
}
