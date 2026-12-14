#!/usr/bin/env bash
# Isolate the probe so unrelated renderers and workers cannot pollute idle limits.
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
  echo 'usage: bash scripts/check-endurance.sh [--timed SECONDS]' >&2
  echo '  default: deterministic smoke; --timed 5..43200: real-time release soak (300s protocol)' >&2
}

unset SERENA_ENDURANCE_PROBE SERENA_ENDURANCE_SECONDS
seconds=0
configuration=debug
if [[ $# -eq 2 && $1 == --timed && $2 =~ ^[1-9][0-9]{0,4}$ ]] && (( $2 >= 5 && $2 <= 43200 )); then
  seconds=$2
  configuration=release
elif [[ $# -eq 1 && $1 == --help ]]; then
  usage
  exit 0
elif [[ $# -ne 0 ]]; then
  usage
  exit 64
fi

printf 'endurance platform=%s profile=%s seconds=%s\n' "$(uname -srm)" "$configuration" \
  "${2:-fixed}"
platform=$(uname -s)
case "$platform" in
  Darwin) sw_vers; sysctl -n machdep.cpu.brand_string ;;
  Linux) awk -F': ' '/model name|Hardware/ { print $2; exit }' /proc/cpuinfo ;;
  *) printf 'cpu=%s\n' "${PROCESSOR_IDENTIFIER:-unknown}" ;;
esac

args=(-j 2 -c "$configuration")
if [[ -n "${SERENA_ENDURANCE_SCRATCH:-}" ]]; then
  args+=(--scratch-path "$SERENA_ENDURANCE_SCRATCH")
fi
if (( seconds )); then
  export SERENA_ENDURANCE_PROBE=1 SERENA_ENDURANCE_SECONDS="$seconds"
  probe=(swift run "${args[@]}" serena-endurance)
else
  # Swift Build emits a separate test runner on Linux and Windows.
  if [[ $platform != Darwin ]]; then
    swift build "${args[@]}" --target SerenaSpikeTests-test-runner
    args+=(--skip-build)
  fi
  # A bare function name avoids Git Bash path conversion.
  args+=(--test-product SerenaSpikeTests --no-parallel --filter desktopEndurance)
  probe=(swift test "${args[@]}")
fi

# Check the probe clock (not build or warm-up time) and require teardown even for smoke tests.
"${probe[@]}" | LC_ALL=C awk -v seconds="$seconds" '
  BEGIN { measured = -1 }
  { print; fflush(); sub(/\r$/, "") }
  /^endurance measuredSeconds=[0-9]+([.][0-9]+)? / {
    split($2, field, "=")
    measured = field[2] + 0
  }
  /^endurance closed initialLogicalGPU=[0-9]+ finalLogicalGPU=[0-9]+[[:space:]]*$/ {
    closed = 1
    # Keep the equals sign to force exact string comparison even above 2^53.
    if (seconds && substr($3, index($3, "=")) != substr($4, index($4, "="))) mismatch = 1
  }
  END {
    if (!closed) print "Missing endurance completion marker" > "/dev/stderr"
    if (mismatch) print "Logical GPU bytes changed after timed run" > "/dev/stderr"
    if (measured < 0) {
      print "Missing endurance measurement" > "/dev/stderr"
    } else if (measured < seconds) {
      print "Expected at least " seconds " measured endurance seconds" > "/dev/stderr"
    }
    if (!closed || mismatch || measured < seconds) exit 1
  }
' || {
  # Preserve Swift's exit status even if an early failure also left the output incomplete.
  statuses=("${PIPESTATUS[@]}")
  if (( statuses[0] )); then exit "${statuses[0]}"; fi
  exit "${statuses[1]}"
}
