#!/usr/bin/env bash
# Run one SwiftPM command and, only when SwiftPM itself died of the known
# upstream libdispatch crash before its build completed, run it once more
# (#199). Every SwiftPM build in the Linux CI lane goes through this, including
# the `swift test` inside scripts/linux-container-verify.sh:
#
#   ./scripts/retry-swiftpm-libdispatch-crash.sh swift build --package-path Tests/PackageConsumerSmoke
#
# The crash: since Swift 6.4, SwiftPM builds through swift-build, which spawns
# tool-discovery processes (`clang -v` and the like) in parallel while
# pre-planning and reads their output through DispatchIO. libdispatch's Linux
# epoll backend can free a muxnote that epoll still delivers events for; the
# manager thread then segfaults in `_dispatch_event_loop_drain`, decoding the
# reused memory as a source's owner. It is SwiftPM that crashes, at
# `[Pre-planning 1 / N]` before anything compiles, whatever the package.
# Upstream: swiftlang/swift#87033 (this frame and register state, in
# swift-package) and swiftlang/swift-corelibs-libdispatch#949 (root cause and
# reproducer). When this was added, on Swift 6.4.0, no toolchain had a fix:
# src/event/event_epoll.c was unchanged on libdispatch main and on every
# release/6.4 branch, and 6.5-dev still crashed. The Swift 6.3 lane never hit
# it because its SwiftPM used the native build system.
#
# A command is retried only when all three hold; any other outcome is final.
#   1. It exited 139. For `swift build` and `swift test` that is the SwiftPM
#      process itself dying of SIGSEGV: a crashing test binary makes `swift
#      test` exit 1 ("exited with unexpected signal code N"). Under `swift
#      run` it can also be the product's own status; condition 3 excludes it.
#   2. The Swift runtime backtrace names `_dispatch_event_loop_drain` in
#      libdispatch.so as frame 0 of the crashed thread. Anywhere else it
#      proves nothing: an idle dispatch manager thread is parked one frame
#      below it in ordinary crash reports.
#   3. SwiftPM had reported no error and not finished the build: the output
#      has no `error:` diagnostic and no `Build complete!` line (`Build of
#      <subset> complete!` from the native build system). SwiftPM prints that
#      line before `swift test` runs a test and before `swift run` starts the
#      product, so a retry never re-runs anything that already ran, and a
#      reported build error or any test result is final.
#
# `-q`/`--quiet` and `--skip-build` stop SwiftPM printing that line, which
# would leave condition 3 blind, so a command carrying either runs once with
# the retry off. Only arguments after the `swift` word count: those before it
# belong to a wrapper such as `docker run`, and those after `--` to the
# product.
#
# One retry, never more. A retry posts a warning annotation (a plain `==>`
# line outside GitHub Actions) right after the first attempt's backtrace,
# which stays in the log, so how often this fires can be counted from run
# annotations. Delete this script and its call sites once the pinned image
# ships a libdispatch with #949 fixed; do not widen it to other failures.
set -euo pipefail

UPSTREAM="swiftlang/swift#87033, swiftlang/swift-corelibs-libdispatch#949"

# known_crash LOG -- 0 when LOG shows conditions 2 and 3 above, 1 otherwise.
# Plain POSIX awk: it runs on the image's mawk, and on the host's awk (BSD awk
# on a Mac) under the docker and podman modes of linux-container-verify.sh.
# A thread header starts a section, and only a crashed thread's section, up to
# the report's Registers or Images, is searched for frame 0, which may sit
# below lines another writer interleaved. With several reports the last
# crashed thread decides: the wrapped SwiftPM process normally reports last.
known_crash() {
  awk '
    { sub(/\r$/, "") }
    /Build (of [^!]* )?complete!/ { built = 1 }
    /(^|: )error: / { failed = 1 }
    /^Thread [0-9]+[ :]/ { crashed = ($0 ~ /crashed:$/); if (crashed) frame0 = ""; next }
    /^(Registers|Images)[ :(]/ { crashed = 0 }
    crashed && $1 == "0" { frame0 = $0; crashed = 0 }
    END {
      if (!built && !failed && frame0 ~ /[ \t]_dispatch_event_loop_drain [+] [0-9]+ in libdispatch[.]so([ \t]|$)/) exit 0
      exit 1
    }
  ' "$1"
}

# blind_flag COMMAND... -- print the SwiftPM argument that would leave
# condition 3 blind, if any (see above for which arguments count).
blind_flag() {
  local arg in_swift=0
  for arg in "$@"; do
    if [ "${in_swift}" -eq 0 ]; then
      case "${arg##*/}" in
        swift|swift-build|swift-test|swift-run|swift-package) in_swift=1 ;;
      esac
      continue
    fi
    case "${arg}" in
      --) return 1 ;;
      -q|--quiet|--skip-build) printf '%s' "${arg}"; return 0 ;;
    esac
  done
  return 1
}

# annotate LEVEL TITLE MESSAGE -- a GitHub Actions annotation, with MESSAGE
# escaped per the workflow-command rules (TITLE is a fixed string that needs
# none); a plain line elsewhere.
annotate() {
  local message="$3"
  if [ "${GITHUB_ACTIONS:-}" = true ]; then
    message="${message//\%/%25}"
    message="${message//$'\r'/%0D}"
    message="${message//$'\n'/%0A}"
    echo "::$1 title=$2::${message}"
  else
    echo "==> $2: ${message}"
  fi
}

# run_with_retry LOG COMMAND... -- run COMMAND with stderr merged into stdout,
# streamed through and captured in LOG, and run it once more if it died of the
# known crash. Returns the final attempt's exit status.
run_with_retry() {
  local log="$1" attempt status
  shift
  for attempt in 1 2; do
    set +e
    "$@" 2>&1 | tee "${log}"
    status="${PIPESTATUS[0]}"
    set -e
    if [ "${status}" -ne 139 ] || ! known_crash "${log}"; then
      return "${status}"
    fi
    if [ "${attempt}" -eq 1 ]; then
      annotate warning "Known SwiftPM crash retried" \
        "SwiftPM segfaulted in libdispatch _dispatch_event_loop_drain before the build completed (upstream ${UPSTREAM}); running it once more: $*"
    fi
  done
  annotate error "Known SwiftPM crash twice" \
    "SwiftPM hit the same libdispatch crash on its retry too; not retrying again (upstream ${UPSTREAM}): $*"
  return "${status}"
}

# run_guarded LOG COMMAND... -- run_with_retry, or a single plain run when
# blind_flag finds an argument that would leave condition 3 blind.
run_guarded() {
  local log="$1" flag
  shift
  if flag="$(blind_flag "$@")"; then
    echo "==> ${flag} hides SwiftPM's \`Build complete!\` line, so the crash retry is off for this run" >&2
    "$@"
    return
  fi
  run_with_retry "${log}" "$@"
}

if [ "$#" -eq 0 ]; then
  echo "usage: $0 COMMAND [ARGUMENT...]   (a command that runs swift build, test or run)" >&2
  exit 2
fi

LOG="$(mktemp "${TMPDIR:-/tmp}/retry-swiftpm.XXXXXX")"
trap 'rm -f "${LOG}"' EXIT
STATUS=0
run_guarded "${LOG}" "$@" || STATUS=$?
exit "${STATUS}"
