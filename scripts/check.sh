#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

echo "==> Swift toolchain"
if command -v swiftly >/dev/null 2>&1; then
  swiftly use
fi
swift --version

echo "==> Guard: zero legacy Apple framework imports in Sources/ and Examples/"
LEGACY_PATTERN='^[[:space:]]*(@preconcurrency[[:space:]]+)?(public[[:space:]]+|internal[[:space:]]+|private[[:space:]]+)?import[[:space:]]+(AppKit|UIKit|CoreGraphics|CoreText|CoreAnimation|QuartzCore|Combine|SwiftUI|Foundation|Dispatch|ObjectiveC)\b'
if grep -rnE "$LEGACY_PATTERN" Sources/ Examples/; then
  echo "ERROR: Forbidden legacy Apple framework import detected in Sources/ or Examples/." >&2
  exit 1
fi
echo "OK: no legacy Apple framework imports."

echo "==> swift format lint --strict"
swift format lint --strict --recursive Sources Tests Examples Package.swift

if command -v swiftlint >/dev/null 2>&1; then
  echo "==> swiftlint --strict"
  swiftlint lint --strict
else
  echo "==> swiftlint not installed locally (skipping; enforced in CI when available)"
fi

echo "==> swift build"
swift build

echo "==> swift test"
swift test

echo "==> All Serena checks passed."
