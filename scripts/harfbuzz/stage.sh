#!/usr/bin/env bash
# Pin all inputs before extraction. Only --fetch permits network access.
set -euo pipefail
export LC_ALL=C
scripts=$(cd "$(dirname "$0")" && pwd)
version=15.2.0
archive=harfbuzz-$version.tar.xz
noto=ffebf8c1ee449e544955a7e813c54f9b73848eac
bundle=CHarfBuzzBin.artifactbundle
if ! command -v sha256sum >/dev/null; then
  sha256sum() { shasum -a 256 "$@"; }
fi
fetch=false
docker=false
fetch_only=false
if [[ $# -eq 2 && $1 == --fetch-only ]]; then
  fetch_only=true
  fetch=true
  set -- "$2" "$2"
else
  if [[ ${1:-} == --fetch ]]; then fetch=true; shift; fi
  if [[ ${1:-} == --docker ]]; then docker=true; shift; fi
  if [[ $# -ne 2 || $1 == --* ]]; then
    echo 'usage: stage.sh --fetch-only CACHE | [--fetch] [--docker] CACHE OUTPUT' >&2
    exit 2
  fi
fi
mkdir -p "$1" "$2"
cache=$(cd "$1" && pwd)
output=$(cd "$2" && pwd)
if ! $fetch_only && [[ -e $output/$bundle || -L $output/$bundle ]]; then
  echo "Won't overwrite $output/$bundle; choose a fresh output directory" >&2
  exit 1
fi
work=$(mktemp -d "$output/.hb.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
cd "$work"

fetch_input() {
  local file=$1 path=LICENSE
  if [[ $file == "$archive" ]]; then
    gh release download "$version" -R harfbuzz/harfbuzz --pattern "$archive"
  else
    if [[ $file == *.ttf ]]; then path="hinted/ttf/${file%-Regular.ttf}/$file"; fi
    gh api "repos/notofonts/noto-fonts/contents/$path?ref=$noto" --jq .content \
      | tr -d '\r\n' | openssl base64 -d -A > "$file"
  fi
}

while read -r hash file; do
  if [[ $file == Inter-Regular.ttf ]]; then
    cp "$scripts/../../Sources/CSerenaFonts/fonts/$file" .
  elif [[ -f $cache/$file ]]; then
    cp "$cache/$file" .
  elif $fetch; then
    fetch_input "$file"
  else
    echo "Missing $cache/$file; populate the cache with --fetch" >&2
    exit 1
  fi
  printf '%s  %s\n' "$hash" "$file" | sha256sum -c -
  if $fetch && [[ $file != Inter-Regular.ttf && ! -e $cache/$file ]]; then
    cp "$file" "$cache/$file"
  fi
done < "$scripts/inputs.sha256"
if $fetch_only; then exit 0; fi
unset GH_TOKEN GITHUB_TOKEN

tar -xf "$archive" --strip-components=1 "harfbuzz-$version/src" "harfbuzz-$version/COPYING"
mkdir -p Sources/Proof
cp "$scripts/smoke.c" Sources/Proof/main.c
cp "$scripts/"{build.sh,package.sh,Package.swift,expected.txt} .
if $docker; then
  docker run --rm --pull never --network none --cpus=2 \
    --user "$(id -u):$(id -g)" -e HOME=/tmp -v "$work:/proof" -w /proof \
    swift:6.4.4 bash build.sh "$version"
else
  bash build.sh "$version"
fi
(
  cd "$bundle"
  sha256sum info.json include/* licenses/* *-*/* > SHA256SUMS
  sha256sum SHA256SUMS *-*/*
)
mv "$bundle" "$output/"
printf 'Staged %s/%s\n' "$output" "$bundle"
