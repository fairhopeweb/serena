#!/usr/bin/env bash
set -euo pipefail

# Fetches pinned, SHA-256-verified prebuilt `wgpu-native` binaries into `.serena-deps/webgpu/`
# for real GPU shader compilation and Metal/Vulkan execution (Phase 5+).

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="v29.0.1.1"
DEST_DIR="${SERENA_DEPS_DIR:-$ROOT_DIR/.serena-deps}/webgpu"

OS="$(uname -s)"
ARCH="$(uname -m)"

case "${OS}-${ARCH}" in
  Darwin-arm64)
    ASSET="wgpu-macos-aarch64-release.zip"
    EXPECTED_SHA="a5797a37b1adf720bcd5dcffb291edbbd5b7b14be0a3874c28e6393a655a7a3e"
    LIB_NAME="libwgpu_native.dylib"
    ;;
  Darwin-x86_64)
    ASSET="wgpu-macos-x86_64-release.zip"
    EXPECTED_SHA="8e2f7378548ddd0e2cf21e7d864dda46e953f0af724855a33778b85ead206d41"
    LIB_NAME="libwgpu_native.dylib"
    ;;
  Linux-x86_64)
    ASSET="wgpu-linux-x86_64-release.zip"
    EXPECTED_SHA="95a4d90c071005a98d03eab348beaa6b07e16eb00d1dcdb9f8348f75eb97ec5a"
    LIB_NAME="libwgpu_native.so"
    ;;
  Linux-aarch64|Linux-arm64)
    ASSET="wgpu-linux-aarch64-release.zip"
    EXPECTED_SHA="015fcdf1dbae82e614a783cc38017e5399ae0927a889fe9b69c9b664bc61b47a"
    LIB_NAME="libwgpu_native.so"
    ;;
  *)
    echo "Unsupported host platform: ${OS}-${ARCH}" >&2
    exit 1
    ;;
esac

if [[ -f "$DEST_DIR/.version" ]] && [[ "$(cat "$DEST_DIR/.version")" == "$VERSION-$ASSET" ]] && [[ -f "$DEST_DIR/lib/$LIB_NAME" ]]; then
  echo "wgpu-native $VERSION ($ASSET) already present at $DEST_DIR/lib/$LIB_NAME"
  exit 0
fi

URL="https://github.com/gfx-rs/wgpu-native/releases/download/${VERSION}/${ASSET}"
TMP_ZIP="$(mktemp "${TMPDIR:-/tmp}/wgpu-native.XXXXXX.zip")"
trap 'rm -f "$TMP_ZIP"' EXIT

echo "Fetching $URL ..."
curl -fsSL "$URL" -o "$TMP_ZIP"

if command -v sha256sum >/dev/null 2>&1; then
  ACTUAL_SHA="$(sha256sum "$TMP_ZIP" | awk '{print $1}')"
else
  ACTUAL_SHA="$(shasum -a 256 "$TMP_ZIP" | awk '{print $1}')"
fi

if [[ "$ACTUAL_SHA" != "$EXPECTED_SHA" ]]; then
  echo "SHA-256 mismatch for $ASSET!" >&2
  echo "  expected: $EXPECTED_SHA" >&2
  echo "  actual:   $ACTUAL_SHA" >&2
  exit 1
fi

rm -rf "$DEST_DIR"
mkdir -p "$DEST_DIR"
unzip -q "$TMP_ZIP" -d "$DEST_DIR"
echo "$VERSION-$ASSET" > "$DEST_DIR/.version"

echo "Installed wgpu-native $VERSION to $DEST_DIR/lib/$LIB_NAME"
