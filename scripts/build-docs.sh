#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
exec swift run --quiet --package-path "$root/Tools/Docs" Docs "$root" "$PWD" "$@"
