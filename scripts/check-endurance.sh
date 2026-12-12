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
case "$(uname -s)" in
  Darwin) sw_vers; sysctl -n machdep.cpu.brand_string ;;
  Linux) awk -F': ' '/model name|Hardware/ { print $2; exit }' /proc/cpuinfo ;;
  *) printf 'cpu=%s\n' "${PROCESSOR_IDENTIFIER:-unknown}" ;;
esac

args=(-j 2 --configuration "$configuration")
if [[ -n "${SERENA_ENDURANCE_SCRATCH:-}" ]]; then
  args+=(--scratch-path "$SERENA_ENDURANCE_SCRATCH")
fi
# Build only the probe product. Swift Build generates a separate runner on Linux and Windows.
if [[ $(uname -s) != Darwin ]]; then
  # The explicit runner build needs @testable access to SerenaCore even with release optimizations.
  swift build "${args[@]}" -Xswiftc -enable-testing --target SerenaSpikeTests-test-runner
  args+=(--skip-build)
fi
# SwiftPM can return success for a filter matching no tests. Require the post-teardown marker too.
swift test "${args[@]}" --test-product SerenaSpikeTests --no-parallel \
  --filter EnduranceTests/desktopEndurance | awk '
  { print; fflush() }
  /^endurance closed initialLogicalGPU=/ { closed = 1 }
  END { if (!closed) { print "Missing endurance completion marker" > "/dev/stderr"; exit 1 } }
'
