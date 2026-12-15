#!/usr/bin/env bash
# Run a fresh process per signal. No timer in the event loop can hide a missed wake.
set -euo pipefail
probe=${1:?Expected path to serena-lifecycle}
driver=${SERENA_LIFECYCLE_VIDEO_DRIVER:-dummy}
cleanup() {
  if [[ -n ${child:-} ]]; then
    kill -KILL "$child" 2>/dev/null || true
    wait "$child" 2>/dev/null || true
  fi
  cat "$log" >&2
  rm "$log"
}
for signal in TERM INT; do
  log=$(mktemp)
  trap cleanup EXIT
  # A shell background job can inherit SIG_IGN for SIGINT. Restore defaults before SDL starts.
  env --default-signal=INT --default-signal=TERM SERENA_LIFECYCLE_VIDEO_DRIVER="$driver" \
    stdbuf -oL "$probe" --idle-stop >"$log" 2>&1 &
  child=$!
  for _ in {1..150}; do
    grep -q 'Waiting for termination signal' "$log" && break
    kill -0 "$child"
    sleep 0.04
  done
  grep -q 'Waiting for termination signal' "$log"
  sleep 0.3
  kill -s "$signal" "$child"
  result=0
  wait "$child" || result=$?
  child=
  ((result == 0))
  grep -Fq "Idle stop verified on $driver" "$log"
  echo "Idle $driver desktop handled SIG$signal"
  trap - EXIT
  rm "$log"
done
