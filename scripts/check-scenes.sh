#!/usr/bin/env bash
set -euo pipefail
if [[ $# -lt 1 || $# -gt 2 || "${1:-}" == -h || "${1:-}" == --help ]]; then
  echo "Usage: bash scripts/check-scenes.sh <bin-dir> [fresh-output-dir]" >&2
  [[ "${1:-}" == -h || "${1:-}" == --help ]] && exit 0 || exit 2
fi
[[ -d "$1" ]] || { echo "error: bin-dir not found: $1" >&2; exit 2; }
work="$(mktemp -d "${TMPDIR:-/tmp}/serena-scenes.XXXXXX")"
trap 'rm -rf "$work"' EXIT
out="$work/out"
if [[ $# -eq 2 ]]; then
  out="${2%/}"
  [[ -n "$out" && ! -e "$out" && ! -L "$out" ]] || {
    echo "error: output dir must be a fresh non-existent path: $2" >&2; exit 2
  }
fi
mkdir "$out"
if [[ $# -eq 2 ]]; then echo "Evidence: $out"; fi
checker="$work/check-scenes"
swiftc -swift-version 6 -warnings-as-errors -strict-memory-safety \
  "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/check-scenes.swift" -o "$checker"
apps=(serena-agent-workspace serena-beat serena-hub-reference serena-launcher
  serena-mail serena-press serena-settings serena-showcase serena-studio serena-trail
  serena-voice-hud)
fail=0; cap_errs=(); records=(); i=0
for app in "${apps[@]}"; do
  i=$((i + 1))
  exe="$1/$app"
  cat_file="$work/cat-$i.json"
  [[ -f "$exe" && -x "$exe" ]] || { echo "error: missing executable: $exe" >&2; exit 2; }
  if ! SERENA_HEADLESS=1 "$exe" --list-scenes </dev/null > "$cat_file"; then
    echo "ERR [catalog] $app: --list-scenes failed" >&2; fail=1; continue
  fi
  if ! listed="$("$checker" scenes "$app" "$cat_file")"; then
    printf '%s\n' "$listed" >&2; fail=1; continue
  fi
  j=0
  while IFS= read -r scene; do
    j=$((j + 1))
    stem="$(printf 's%02d-%03d' "$i" "$j")"
    png="$out/$stem.png"; json="$out/$stem.json"
    if [[ $# -eq 2 ]]; then printf '%s -> %s / %s\n' "$stem" "$app" "$scene"; fi
    if ! SERENA_HEADLESS=1 "$exe" --headless --scene "$scene" --settle \
      --snap "$png" --tree "$json" </dev/null >/dev/null; then
      echo "ERR [capture] $app / $scene" >&2; cap_errs+=("$app:$scene"); fail=1; continue
    fi
    records+=("$app" "$scene" "$png" "$json")
  done <<< "$listed"
done
if [[ ${#cap_errs[@]} -gt 0 ]]; then echo "ERR [capture-summary] ${cap_errs[*]}" >&2; fi
[[ ${#records[@]} -gt 0 ]] || { echo "ERR: zero scenes captured" >&2; exit 1; }
"$checker" audit "${records[@]}" || fail=1
exit "$fail"
