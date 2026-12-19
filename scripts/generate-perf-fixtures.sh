#!/usr/bin/env bash
# generate-perf-fixtures.sh — write the synthetic performance fixtures:
# a marathon-length GPX route (15,000 points at 1 Hz, about 42 km) and a
# synthetic library of 500 workouts that contains it, selected.
#
#   ./scripts/generate-perf-fixtures.sh --output-dir <dir> [--workouts <n>]
#
# <dir> receives gpx/ (marathon.gpx and run-NNN.gpx), library/ (a library
# root) and batch-import.zip (a Strava-style export of run-001 to run-100, for
# the batch-import measurement). Open the app on the library with
# RUNPLAY_LIBRARY_ROOT=<dir>/library. The directory must not already hold a
# library/. The script deletes the GPX files and the archive that an earlier
# run left there; it deletes nothing else. Keep <dir> outside the repository or
# under .build/: the library is large (several hundred MB).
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
  sed -n '2,21p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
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
# A smaller library than last time must not archive the earlier run's files.
if [[ -d "$OUTPUT_DIR/gpx" ]]; then
  find -E "$OUTPUT_DIR/gpx" -maxdepth 1 -type f \
    -regex '.*/(marathon|run-[0-9]{3,})\.gpx' -delete
fi
rm -f "$OUTPUT_DIR/batch-import.zip"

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

# A fixed slice of the runs as a Strava bulk export. Import it into an empty
# library: the fixture library already holds these files, so there they would
# all be skipped as duplicates.
SLICE="$(mktemp -d)"
trap 'rm -rf "$LOG" "$SLICE"' EXIT
mkdir "$SLICE/activities"
echo "Activity ID,Activity Name,Activity Type,Activity Date,Filename" >"$SLICE/activities.csv"
COUNT=0
for index in $(seq 1 100); do
  name="$(printf 'run-%03d.gpx' "$index")"
  [[ -f "$OUTPUT_DIR/gpx/$name" ]] || break
  cp "$OUTPUT_DIR/gpx/$name" "$SLICE/activities/$name"
  date="$(sed -n 's/.*<metadata>.*<time>\([^<]*\)<\/time>.*/\1/p' "$SLICE/activities/$name")"
  echo "$index,Synthetic Run $index,Run,\"$date\",activities/$name" >>"$SLICE/activities.csv"
  COUNT="$index"
done
(cd "$SLICE" && zip -q -r -X "$OUTPUT_DIR/batch-import.zip" activities.csv activities)
echo "batch import: $OUTPUT_DIR/batch-import.zip ($COUNT runs)"
