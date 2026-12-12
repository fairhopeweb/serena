#!/usr/bin/env bash
# Filter to one test process so that unrelated renderers and workers cannot pollute idle limits.
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
  echo 'usage: bash scripts/check-endurance.sh [--timed SECONDS]' >&2
  echo '  default: deterministic smoke; --timed 5..600: real-time release soak' >&2
}

unset SERENA_ENDURANCE_SECONDS
configuration=debug
if [[ $# -eq 2 && $1 == --timed && $2 =~ ^[1-9][0-9]{0,2}$ ]] && (( $2 >= 5 && $2 <= 600 )); then
  export SERENA_ENDURANCE_SECONDS="$2"
  configuration=release
elif [[ $# -eq 1 && $1 == --help ]]; then
  usage
  exit 0
elif [[ $# -ne 0 ]]; then
  usage
  exit 64
fi

printf 'endurance platform=%s profile=%s seconds=%s\n' "$(uname -srm)" "$configuration" \
  "${SERENA_ENDURANCE_SECONDS:-fixed}"
platform=$(uname -s)
windows=0
case "$platform" in MINGW*|MSYS*|CYGWIN*) windows=1 ;; esac
case "$platform" in
  Darwin) sw_vers; sysctl -n machdep.cpu.brand_string ;;
  Linux) awk -F': ' '/model name|Hardware/ { print $2; exit }' /proc/cpuinfo ;;
  *) printf 'cpu=%s\n' "${PROCESSOR_IDENTIFIER:-unknown}" ;;
esac

args=(-j 2 --configuration "$configuration")
if [[ -n "${SERENA_ENDURANCE_SCRATCH:-}" ]]; then
  args+=(--scratch-path "$SERENA_ENDURANCE_SCRATCH")
fi
# Build only the probe product. Swift Build generates a separate runner on Linux and Windows.
if [[ $platform != Darwin ]]; then
  # The explicit runner build needs @testable access to SerenaCore even with release optimizations.
  build=("${args[@]}" -Xswiftc -enable-testing)
  if (( windows )) && [[ $configuration == release ]]; then
    # Retain Swift Testing discovery records in optimized COFF images. Exclude the linker
    # switch from MSYS path conversion unless the caller has disabled all conversion.
    if [[ ${MSYS2_ARG_CONV_EXCL:-} != '*' ]]; then
      export MSYS2_ARG_CONV_EXCL="${MSYS2_ARG_CONV_EXCL:+$MSYS2_ARG_CONV_EXCL;}/OPT:NOREF"
    fi
    build+=(--disable-dead-strip -Xlinker /OPT:NOREF)
  fi
  swift build "${build[@]}" --target SerenaSpikeTests-test-runner
  args+=(--skip-build)
fi

# Use the unique function name, not a slash-separated path passed through Git Bash.
filter=desktopEndurance
args+=(--test-product SerenaSpikeTests)
if (( windows )); then
  args+=(--disable-xctest --enable-swift-testing)
  # Distinguish missing discovery records from a filter that fails to select a listed test.
  swift test list "${args[@]}" | awk -v filter="$filter" '
    index($0, filter) { print "endurance discovered=" $0; matches++ }
    END {
      printf "endurance discovery lines=%d filter=%s matches=%d\n", NR, filter, matches
      if (matches != 1) exit 1
    }
  '
fi

# SwiftPM can succeed without running tests. Check the probe clock (not build or warm-up time)
# and the post-teardown marker, and propagate test failures through pipefail.
swift test "${args[@]}" --no-parallel --filter "$filter" | \
  LC_ALL=C awk -v seconds="${SERENA_ENDURANCE_SECONDS:-0}" '
  { print; fflush() }
  /^endurance measuredSeconds=[0-9]+([.][0-9]+)? / {
    split($2, field, "=")
    measured = field[2] + 0
  }
  /^endurance closed initialLogicalGPU=[0-9]+ finalLogicalGPU=[0-9]+[[:space:]]*$/ { closed = 1 }
  END {
    if (!closed) print "Missing endurance completion marker" > "/dev/stderr"
    if (measured < seconds) {
      print "Expected at least " seconds " measured endurance seconds" > "/dev/stderr"
    }
    if (!closed || measured < seconds) exit 1
  }
'
