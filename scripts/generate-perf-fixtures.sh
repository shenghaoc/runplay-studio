#!/usr/bin/env bash
# generate-perf-fixtures.sh — write the synthetic performance fixtures:
# a marathon-length GPX route (15,000 points at 1 Hz, about 42 km) and a
# synthetic library of 500 workouts that contains it, selected.
#
#   ./scripts/generate-perf-fixtures.sh --output-dir <dir> [--workouts <n>]
#
# <dir> receives gpx/ (marathon.gpx and run-NNN.gpx) and library/ (a library
# root). Open the app on it with RUNPLAY_LIBRARY_ROOT=<dir>/library. The
# directory must not already hold a library/. Keep <dir> outside the
# repository or under .build/: the library is large (several hundred MB).
#
# The generator is the env-gated PerformanceFixtureGenerator test in
# RunPlayPlatformTests. It imports each GPX file through RunPlayCore's own
# importer and library store, so the library has the current on-disk format.
# GPX values come from a fixed seed; no real workout data is read or written.
# A local tool, never run in CI.
#
# Exit status: 0 success; 1 the generator failed; 64 usage error.

set -euo pipefail

usage() {
  sed -n '2,18p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

OUTPUT_DIR=""
WORKOUTS=500
while (($#)); do
  case "$1" in
    --output-dir) OUTPUT_DIR="${2:-}"; shift 2 ;;
    --workouts) WORKOUTS="${2:-}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 64 ;;
  esac
done
if [[ -z "$OUTPUT_DIR" ]] || ! [[ "$WORKOUTS" =~ ^[1-9][0-9]*$ ]]; then
  usage >&2
  exit 64
fi

mkdir -p "$OUTPUT_DIR"
OUTPUT_DIR="$(cd "$OUTPUT_DIR" && pwd)"
if [[ -e "$OUTPUT_DIR/library" ]]; then
  echo "generate-perf-fixtures: $OUTPUT_DIR/library already exists" >&2
  exit 1
fi

cd "$(dirname "${BASH_SOURCE[0]}")/.."

LOG="$(mktemp)"
trap 'rm -f "$LOG"' EXIT

if ! RUNPLAY_PERF_FIXTURES=1 \
  RUNPLAY_PERF_FIXTURES_DIR="$OUTPUT_DIR" \
  RUNPLAY_PERF_FIXTURES_WORKOUTS="$WORKOUTS" \
  swift test -c release --filter PerformanceFixtureGenerator >"$LOG" 2>&1; then
  tail -n 40 "$LOG" >&2
  echo "generate-perf-fixtures: the generator failed" >&2
  exit 1
fi

# swift test exits 0 when the filter matches nothing; require the report.
if ! grep -q "BEGIN RUNPLAY PERF FIXTURES" "$LOG"; then
  echo "generate-perf-fixtures: no report found in test output" >&2
  exit 1
fi
sed -n '/BEGIN RUNPLAY PERF FIXTURES/,/END RUNPLAY PERF FIXTURES/p' "$LOG"
