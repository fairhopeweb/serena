#!/usr/bin/env bash
# Run with `bash scripts/check-starters.sh` on macOS or Linux. Set JOBS to limit SwiftPM.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
root="$(pwd -P)"
work="$(mktemp -d "${TMPDIR:-/tmp}/serena-starters.XXXXXX")"
trap 'rm -rf "$work"' EXIT

# Share dependency builds, but give each starter its own package, targets and outputs.
flags=(--scratch-path "$work/build" -j "${JOBS:-4}" --quiet)
swift build "${flags[@]}" --product serena-cli
bin="$(swift build "${flags[@]}" --show-bin-path)"

check_starter() {
  local name="$1" template="$2" app="$work/$1"
  shift 2
  echo "Checking $name: $template${1:+ $1}"
  "$bin/serena-cli" init "$name" --template "$template" --serena-path "$root" \
    --output "$app" "$@" >/dev/null
  cmp "$root/.swift-version" "$app/.swift-version"

  # The generated test target depends on the executable, so this builds both.
  swift test "${flags[@]}" --package-path "$app"
  [[ -x "$bin/$name" ]]
  if [[ "${1:-}" == --slim ]]; then return; fi

  "$bin/$name" --headless --settle --snap "$app/frame.png" --tree "$app/tree.json"
  if ! [[ "$(wc -c < "$app/frame.png")" -gt 1000 ]] ||
    ! head -c 8 "$app/frame.png" | cmp -s - <(printf '\211PNG\r\n\032\n') ||
    ! grep -Fq "\"${template%-hud}-root\"" "$app/tree.json"; then
    echo "Invalid capture for $name" >&2
    exit 1
  fi
}

check_starter CounterDemo counter
check_starter WorkspaceDemo workspace
check_starter SettingsDemo settings
check_starter ThreePaneDemo three-pane
check_starter SpotlightDemo spotlight-hud
check_starter SlimDemo counter --slim
echo "Starter checks passed."
