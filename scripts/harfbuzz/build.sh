#!/usr/bin/env bash
# Internal entry point: stage.sh supplies verified sources, fixtures and a clean working tree.
set -euo pipefail
export LC_ALL=C
version=$1
bundle=CHarfBuzzBin.artifactbundle
triple=$(swiftc -print-target-info | sed -n 's/.*"unversionedTriple": "\([^"]*\)".*/\1/p')
flags=(-std=c++17 -Os -DNDEBUG -DHB_NO_GETENV -fno-rtti -fno-exceptions -fvisibility=hidden
       -ffunction-sections -fdata-sections)
case "$triple" in
  arm64-apple-macosx|x86_64-apple-macosx)
    flags+=(-fPIC -mmacosx-version-min=27.0) ;;
  aarch64-unknown-linux-gnu|x86_64-unknown-linux-gnu)
    flags+=(-fPIC -DHAVE_PTHREAD) ;;
  x86_64-unknown-windows-msvc)
    flags+=(-fms-runtime-lib=dll -D_CRT_SECURE_NO_WARNINGS -Wa,-mbig-obj) ;;
  *) echo "Unsupported Swift target: $triple" >&2; exit 1 ;;
esac
swift --version
clang++ --version
clang++ -target "$triple" "${flags[@]}" -c src/harfbuzz.cc -o harfbuzz.o
bash package.sh "$version" "$triple"

# SwiftPM must consume the actual binary target (headers and static archive).
swift build -c release -j 2
bin=$(swift build --show-bin-path -c release | tr -d '\r')
proof=$bin/Proof
case "$triple" in
  *-apple-macosx) imports=$(otool -L "$proof" | sed '1d') ;;
  *-linux-gnu) imports=$(readelf -d "$proof" | sed -n '/NEEDED/p') ;;
  *-windows-msvc)
    proof=$(cygpath -u "$bin")/Proof.exe
    imports=$(MSYS2_ARG_CONV_EXCL='/dependents' dumpbin /dependents "$proof" | grep -i '\.dll') ;;
esac
printf '%s\n' "$imports"
if [[ -z $imports ]] || grep -Eiq 'harfbuzz|freetype|graphite2|glib-2' <<< "$imports"; then
  echo 'Cannot verify standalone static linkage' >&2
  exit 1
fi
"$proof" | tr -d '\r' > actual.txt
diff -u expected.txt actual.txt
printf 'Matched all shaping vectors for %s\n' "$triple"
wc -c "$bundle/$triple/"* "$proof"
