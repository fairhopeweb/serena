#!/usr/bin/env bash
# Assemble one native SE-0482 variant in a private scratch directory.
set -euo pipefail

version=$1
triple=$2
bundle=CHarfBuzzBin.artifactbundle
archive=libharfbuzz.a
if [[ $triple == *-windows-msvc ]]; then archive=harfbuzz.lib; fi
mkdir -p "$bundle/include" "$bundle/$triple" "$bundle/licenses"
cp COPYING "$bundle/licenses/HarfBuzz.txt"
cp src/ms-use/COPYING "$bundle/licenses/Microsoft-USE.txt"
cp src/hb-version.h "$bundle/include/"
# Use the pinned release's core C headers, excluding optional library integrations.
sed -n '/^hb_base_headers = files(/,/^)/p' src/meson.build \
  | sed -n "s/^  '\(hb[^']*\.h\)',/\1/p" \
  | while read -r header; do cp "src/$header" "$bundle/include/"; done
printf '%s\n' 'module CHarfBuzzBin [system] {' '  header "hb.h"' '  header "hb-ot.h"' \
  '  export *' '}' > "$bundle/include/module.modulemap"
cat > "$bundle/info.json" <<EOF
{
  "schemaVersion": "1.2",
  "artifacts": {
    "CHarfBuzzBin": {
      "version": "$version",
      "type": "staticLibrary",
      "variants": [{
        "path": "$triple/$archive",
        "supportedTriples": ["$triple"],
        "staticLibraryMetadata": {
          "headerPaths": ["include"],
          "moduleMapPath": "include/module.modulemap"
        }
      }]
    }
  }
}
EOF
if [[ $triple == *-apple-macosx ]] && ! command -v llvm-ar >/dev/null; then
  ZERO_AR_DATE=1 xcrun libtool -static -D -o "$bundle/$triple/$archive" harfbuzz.o
else
  llvm-ar rcsD "$bundle/$triple/$archive" harfbuzz.o
fi
