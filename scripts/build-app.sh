#!/usr/bin/env bash
# build-app.sh — build RunPlay Studio from source and put the app at
# build/RunPlayStudio.app.
#
#   ./scripts/build-app.sh             build the app
#   ./scripts/build-app.sh --open      build it, then open it
#   ./scripts/build-app.sh --install   build it, then copy it to ~/Applications
#                                      (replaces an older copy)
#
# The script checks the prerequisites first. Then it builds the RunPlayStudio
# scheme of RunPlayStudio.xcodeproj in Release for this Mac's architecture.
# The project signs the app ad hoc, so no Apple ID, team or certificate is
# needed. The only network access is SwiftPM's package resolution, which
# fetches the versions that the committed Package.resolved pins.
#
# Exit status: 0 success; 1 a prerequisite is missing or the build failed;
# 64 usage error.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# Keep these in step with RunPlayStudio/Configuration/Shared.xcconfig
# (MACOSX_DEPLOYMENT_TARGET, ARCHS) and docs/verification.md.
MIN_MACOS="27.0"
# The oldest Xcode that builds the app from the command line (CI's Xcode).
MIN_XCODE="27.2"
ARCH="arm64"

APP_NAME="RunPlayStudio.app"
BUILD_DIR="$REPO_ROOT/build"
DERIVED_DATA="$BUILD_DIR/DerivedData"
APP_PATH="$BUILD_DIR/$APP_NAME"
INSTALL_DIR="$HOME/Applications"

usage() {
  sed -n '2,17p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

fail() {
  printf 'build-app: %s\n' "$1" >&2
  exit 1
}

# version_at_least HAVE WANT: true when dotted version HAVE >= WANT.
version_at_least() {
  local have="$1" want="$2" h w i
  IFS=. read -r -a h <<< "$have"
  IFS=. read -r -a w <<< "$want"
  for i in 0 1 2; do
    if (( 10#${h[i]:-0} > 10#${w[i]:-0} )); then return 0; fi
    if (( 10#${h[i]:-0} < 10#${w[i]:-0} )); then return 1; fi
  done
  return 0
}

OPEN=0
INSTALL=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --open) OPEN=1 ;;
    --install) INSTALL=1 ;;
    -h | --help) usage; exit 0 ;;
    *) printf 'build-app: unknown option %s\n' "$1" >&2; usage >&2; exit 64 ;;
  esac
  shift
done

# --- Prerequisites ----------------------------------------------------------

[[ "$(uname -s)" == "Darwin" ]] || fail "RunPlay Studio builds only on macOS."

macos="$(sw_vers -productVersion)"
version_at_least "$macos" "$MIN_MACOS" \
  || fail "macOS $macos is too old: update to macOS $MIN_MACOS or later in System Settings > General > Software Update."

# hw.optional.arm64 is 1 on Apple silicon, also under Rosetta.
[[ "$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)" == "1" ]] \
  || fail "RunPlay Studio builds only for Apple silicon (arm64) Macs, and this Mac has an Intel processor."

# DEVELOPER_DIR may name the Xcode app (/Applications/Xcode.app) or its
# developer directory (/Applications/Xcode.app/Contents/Developer). Xcode's
# tools accept both forms, so the app form is normalised before the check.
developer_dir="${DEVELOPER_DIR:-$(xcode-select -p 2>/dev/null || true)}"
developer_dir="${developer_dir%/}"
if [[ "$developer_dir" == *.app ]]; then
  developer_dir="$developer_dir/Contents/Developer"
fi
xcode_app="${developer_dir%/Contents/Developer}"
if [[ "$xcode_app" == "$developer_dir" || ! -x "$developer_dir/usr/bin/xcodebuild" ]]; then
  if [[ -n "${DEVELOPER_DIR:-}" ]]; then
    fail "DEVELOPER_DIR is '$DEVELOPER_DIR', which is not an Xcode: unset it, or set it to an Xcode app such as /Applications/Xcode.app, then run this script again."
  fi
  if [[ -d /Applications/Xcode.app ]]; then
    fail "Xcode is installed but not selected: run 'sudo xcode-select -s /Applications/Xcode.app/Contents/Developer', then run this script again."
  fi
  fail "Xcode is not installed: install Xcode $MIN_XCODE or later from the App Store, then run this script again."
fi

xcode="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$xcode_app/Contents/Info.plist" 2>/dev/null || true)"
[[ -n "$xcode" ]] || fail "Cannot read the Xcode version from $xcode_app: reinstall Xcode from the App Store."
version_at_least "$xcode" "$MIN_XCODE" \
  || fail "Xcode $xcode is too old: install Xcode $MIN_XCODE or later from the App Store and select it with 'sudo xcode-select -s'."

xcodebuild -license check >/dev/null 2>&1 \
  || fail "The Xcode licence is not accepted: run 'sudo xcodebuild -license accept', then run this script again."

# --- Build --------------------------------------------------------------------

printf 'build-app: building RunPlay Studio with Xcode %s on macOS %s (%s)...\n' "$xcode" "$macos" "$ARCH"
# -onlyUsePackageVersionsFromResolvedFile resolves exactly what the committed
# Package.resolved pins and never updates it.
xcodebuild build \
  -quiet \
  -project "$REPO_ROOT/RunPlayStudio.xcodeproj" \
  -scheme RunPlayStudio \
  -configuration Release \
  -destination "platform=macOS,arch=$ARCH" \
  -derivedDataPath "$DERIVED_DATA" \
  -onlyUsePackageVersionsFromResolvedFile \
  || fail "The build failed: read the xcodebuild errors above."

built="$DERIVED_DATA/Build/Products/Release/$APP_NAME"
[[ -d "$built" ]] || fail "The build finished but $built does not exist."
rm -rf "$APP_PATH"
ditto "$built" "$APP_PATH"
codesign --verify --deep --strict "$APP_PATH" \
  || fail "The signature of $APP_PATH is not valid: run this script again."
# macOS loads the Quick Look extensions only with their sandbox entitlement.
# The build signs them; a later `codesign --deep` over the app would remove it.
for extension in RunPlayStudioQuickLook RunPlayStudioThumbnail; do
  codesign -d --entitlements - --xml "$APP_PATH/Contents/PlugIns/$extension.appex" 2>/dev/null \
    | grep -q "com.apple.security.app-sandbox" \
    || fail "$extension.appex in $APP_PATH has no sandbox entitlement: run this script again."
done
printf 'build-app: built %s\n' "$APP_PATH"

launch="$APP_PATH"
if [[ "$INSTALL" -eq 1 ]]; then
  mkdir -p "$INSTALL_DIR"
  rm -rf "${INSTALL_DIR:?}/$APP_NAME"
  ditto "$APP_PATH" "$INSTALL_DIR/$APP_NAME"
  launch="$INSTALL_DIR/$APP_NAME"
  printf 'build-app: installed %s\n' "$launch"
fi

if [[ "$OPEN" -eq 1 ]]; then
  open "$launch"
fi
