#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: scripts/check-api.sh snapshot <directory> [package-root]
       scripts/check-api.sh diff <baseline-directory> <candidate-directory>

Snapshot all root and Macros library products with default traits on this host.
Writes <directory>/api.txt without overwriting an existing inventory.
Diff exits 0 for identical inventories, 1 for drift, and 2 for errors.

SERENA_API_JOBS          SwiftPM parallelism (default: 2)
SERENA_API_SCRATCH_PATH  Parent of temporary builds (default: .build/api)
SERENA_API_SKIP_MACROS   Set to 1 for an explicit root-only comparison (default: 0)
EOF
}

case "${1:-}" in
  -h|--help) usage; exit 0 ;;
  snapshot) [[ $# -eq 2 || $# -eq 3 ]] || { usage >&2; exit 2; } ;;
  diff) [[ $# -eq 3 ]] || { usage >&2; exit 2; } ;;
  *) usage >&2; exit 2 ;;
esac

# Reserve status 1 for a successful comparison that found drift.
trap 'exit 2' ERR
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
scratch="${SERENA_API_SCRATCH_PATH:-$root/.build/api}"
jobs="${SERENA_API_JOBS:-2}"
skip_macros="${SERENA_API_SKIP_MACROS:-0}"
if [[ ! $jobs =~ ^[1-9][0-9]*$ || ! $skip_macros =~ ^[01]$ ]]; then
  usage >&2
  exit 2
fi
mkdir -p "$scratch"
scratch="$(cd "$scratch" && pwd)"
tool=(--package-path "$root/Tools/API" --scratch-path "$scratch/tool" -j "$jobs")
swift build "${tool[@]}" >&2
api="$(swift build "${tool[@]}" --show-bin-path)/API"
if [[ $1 == diff ]]; then
  exec "$api" diff "$2" "$3"
fi

if [[ -e $2/api.txt ]]; then
  echo "Refusing to overwrite $2/api.txt; choose a fresh output directory" >&2
  exit 2
fi
# SwiftPM can retain stale Module@Dependency graphs when the last extension disappears.
work="$(mktemp -d "$scratch/graphs.XXXXXX")"
trap 'rm -rf "$work"' EXIT
args=(snapshot "$2")
package="$(cd "${3:-$root}" && pwd)"
packages=(root)
if [[ $skip_macros == 0 ]]; then packages+=(Macros); fi
for name in "${packages[@]}"; do
  path="$package"
  if [[ $name == Macros ]]; then path="$package/Macros"; fi
  options=(--package-path "$path" --scratch-path "$work/$name" -j "$jobs")
  swift package "${options[@]}" describe --type json > "$work/$name.json"
  swift package "${options[@]}" dump-symbol-graph --skip-synthesized-members >&2
  # Swift Build writes out/symbolgraph; native SwiftPM uses a target triple instead of out.
  graphs=("$work/$name"/*/symbolgraph)
  if [[ ${#graphs[@]} != 1 || ! -d ${graphs[0]} ]]; then
    echo "Expected one symbol graph directory under $work/$name" >&2
    exit 2
  fi
  args+=("$work/$name.json" "${graphs[0]}")
done
"$api" "${args[@]}"
