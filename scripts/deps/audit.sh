#!/usr/bin/env bash
set -euo pipefail

cd "$1"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for file in *.artifactbundle.zip; do
  digest=$(swift package compute-checksum "$file")
  grep -Fq "\"$file\": \"$digest\"" checksums.json
  unzip -tq "$file"
done

# SwiftPM audits the static libraries compatible with its current host.
for file in *-linux.artifactbundle.zip; do
  unzip -q "$file" -d "$tmp"
  swift package experimental-audit-binary-artifact "$tmp/${file%.zip}"
done
