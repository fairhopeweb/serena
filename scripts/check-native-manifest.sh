#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
unset SERENA_BUNDLED_WGPU SERENA_ALL_PLATFORMS_DEPS SERENA_DISABLE_BUNDLED_DEPS SERENA_BUNDLED_HARFBUZZ
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
swift package dump-package > "$out/default.json"
SERENA_BUNDLED_WGPU=1 swift package dump-package > "$out/parity.json"
SERENA_ALL_PLATFORMS_DEPS=1 swift package dump-package > "$out/all.json"
SERENA_DISABLE_BUNDLED_DEPS=1 swift package dump-package > "$out/off.json"
SERENA_DISABLE_BUNDLED_DEPS=1 SERENA_ALL_PLATFORMS_DEPS=1 SERENA_BUNDLED_WGPU=1 \
  swift package dump-package > "$out/override.json"
swiftc scripts/check-native-manifest.swift -o "$out/check.exe"
"$out/check.exe" "$out"
