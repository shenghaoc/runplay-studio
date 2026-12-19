#!/usr/bin/env bash
# ci-select-lanes.sh — choose which CI lanes and test targets a pull request
# needs, from the paths it changes.
#
#   git diff --name-only --no-renames BASE HEAD \
#     | ./scripts/ci-select-lanes.sh --event pull_request >> "$GITHUB_OUTPUT"
#
# Prints four key=value lines:
#   linux=true|false                run the RunPlayCore (Linux) lane
#   macos=true|false                run the macOS verification lane; it
#                                   always runs the Studio tests (xcodebuild)
#   macos_package_tests=true|false  run package tests (swift test) there too
#   macos_test_filter=<regex>       their `swift test --filter` value; empty
#                                   means every package test target
#
# Module graph: RunPlayEngine -> RunPlayCore -> RunPlayPlatform ->
# RunPlayStudio. The first three are SwiftPM targets; RunPlayStudio is the
# app target of RunPlayStudio.xcodeproj, and its tests run through
# xcodebuild. A change can reach only its own module and the modules
# downstream of it. Every path is classified and the widest result wins:
#
#   *.md outside RunPlay*/** and Tests/**, docs/**, LICENSE,
#   .github/ISSUE_TEMPLATE/** (no job reads them), pyproject.toml,
#   uv.lock, uv.toml, .python-version (the Lizard tool files: only the
#   lint job reads them)
#                                            nothing (lint still runs)
#   RunPlayStudio/**  (any file, *.md too; the xcconfigs and Info.plist
#   live there), RunPlayStudio.xcodeproj/** (the project, its scheme and
#   its Package.resolved), scripts/build-app.sh (the macOS job runs it)
#                                            macOS, Studio tests
#   RunPlayStudio/Resources/sample_run.json,
#   RunPlayStudio/Resources/fixtures/**      everything (Core tests read them)
#   RunPlayPlatform/**                       macOS, Platform + Studio tests
#   RunPlayCore/**, RunPlayEngine/**, any other
#   RunPlay*/**, Tests/**
#   (Package.swift, Package.resolved, scripts/**, .github/**,
#   and every path not listed above)
#                                            everything
#
# The selector fails open: an unlisted path, an empty or unreadable diff, or
# any event other than pull_request (the nightly reaches ci.yml through
# workflow_call) selects everything. Adding a module, or a test that reads a
# file outside its own module, means updating this script in the same PR.
#
# Bash 3.2 safe: no associative arrays, no mapfile, no case modification.
set -euo pipefail

FILTER_PLATFORM='^RunPlayPlatformTests\.'

# classify PATH -> 0 nothing, 1 Studio, 2 Platform + Studio, 3 everything.
# The first matching pattern wins, so the module trees come before *.md.
classify() {
  case "$1" in
    # RunPlayCoreTests read these committed fixtures by #filePath.
    RunPlayStudio/Resources/sample_run.json | RunPlayStudio/Resources/fixtures/*) echo 3 ;;
    RunPlayStudio/* | RunPlayStudio.xcodeproj/* | scripts/build-app.sh) echo 1 ;;
    RunPlayPlatform/*) echo 2 ;;
    RunPlayCore/* | RunPlayEngine/*) echo 3 ;;
    RunPlay*/*) echo 3 ;; # a module this script does not know yet
    Tests/*) echo 3 ;;
    *.md | docs/* | LICENSE | .github/ISSUE_TEMPLATE/*) echo 0 ;;
    pyproject.toml | uv.lock | uv.toml | .python-version) echo 0 ;;
    *) echo 3 ;;
  esac
}

emit() {
  case "$1" in
    0) printf 'linux=false\nmacos=false\nmacos_package_tests=false\nmacos_test_filter=\n' ;;
    1) printf 'linux=false\nmacos=true\nmacos_package_tests=false\nmacos_test_filter=\n' ;;
    2) printf 'linux=false\nmacos=true\nmacos_package_tests=true\nmacos_test_filter=%s\n' "${FILTER_PLATFORM}" ;;
    *) printf 'linux=true\nmacos=true\nmacos_package_tests=true\nmacos_test_filter=\n' ;;
  esac
}

# select_lanes EVENT: reads one changed path per line on stdin.
select_lanes() {
  local event="$1" level=0 seen=0 path one
  if [ "${event}" != "pull_request" ]; then
    # Drain stdin so a writer upstream never dies of SIGPIPE under pipefail.
    cat > /dev/null || true
    emit 3
    return 0
  fi
  while IFS= read -r path || [ -n "${path}" ]; do
    # Blank lines carry no path; a diff of only blanks is an empty diff.
    if [ -z "${path//[[:space:]]/}" ]; then
      continue
    fi
    seen=1
    one="$(classify "${path}")"
    if [ "${one}" -gt "${level}" ]; then
      level="${one}"
    fi
  done
  if [ "${seen}" -eq 0 ]; then
    level=3 # empty diff: fail open
  fi
  emit "${level}"
}

usage() {
  echo "usage: $0 [--event NAME] < changed-paths" >&2
  echo "  --event NAME  the GitHub event; anything but pull_request selects everything" >&2
  echo "                (default: pull_request)" >&2
}

main() {
  local event="pull_request"
  while [ $# -gt 0 ]; do
    case "$1" in
      --event)
        if [ $# -lt 2 ]; then
          usage
          return 64
        fi
        event="$2"
        shift 2
        ;;
      -h | --help)
        usage
        return 0
        ;;
      *)
        usage
        return 64
        ;;
    esac
  done
  select_lanes "${event}"
}

main "$@"
