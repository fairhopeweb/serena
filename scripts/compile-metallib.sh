#!/usr/bin/env bash
set -euo pipefail

# Exports Serena's unified MSL shader source (`MetalShaders.unifiedMSLSource`) and, when Xcode's
# Metal Toolchain is installed, compiles `serena_unified.metallib` plus a `.sha` sidecar containing
# the exact FNV-1a-64 hash (`fnv1a64=<hex16>`) and SHA-256 digests for release packaging.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="${SERENA_METALLIB_OUT_DIR:-$ROOT_DIR/.build/metallib}"
SDK="macosx"
DEPLOYMENT_TARGET=""
INPUT_MSL=""
EMIT_MSL_ONLY=0

usage() {
  cat <<'EOF'
Usage: scripts/compile-metallib.sh [options]

Options:
  --out-dir <dir>              Output directory (default: .build/metallib)
  --msl <path>                 Compile an existing .metal file instead of extracting unified MSL
  --sdk <macosx|iphoneos>      Apple SDK name for xcrun (default: macosx)
  --deployment-target <ver>    Optional -mmacosx-version-min / -mios-version-min target
  --emit-msl-only              Only export serena_unified.metal and its .sha sidecar
  -h, --help                   Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --out-dir)
      OUT_DIR="$2"
      shift 2
      ;;
    --msl)
      INPUT_MSL="$2"
      shift 2
      ;;
    --sdk)
      SDK="$2"
      shift 2
      ;;
    --deployment-target)
      DEPLOYMENT_TARGET="$2"
      shift 2
      ;;
    --emit-msl-only)
      EMIT_MSL_ONLY=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

mkdir -p "$OUT_DIR"

MSL_OUT="$OUT_DIR/serena_unified.metal"
AIR_OUT="$OUT_DIR/serena_unified.air"
METALLIB_OUT="$OUT_DIR/serena_unified.metallib"
SIDECAR_OUT="$METALLIB_OUT.sha"

if [[ -n "$INPUT_MSL" ]]; then
  if [[ ! -f "$INPUT_MSL" ]]; then
    echo "Input MSL file not found: $INPUT_MSL" >&2
    exit 1
  fi
  cp "$INPUT_MSL" "$MSL_OUT"
else
  python3 - "$ROOT_DIR" "$MSL_OUT" <<'PYEOF'
import hashlib
import os
import re
import sys

root_dir = sys.argv[1]
out_path = sys.argv[2]

segments = [
    ("Sources/SerenaMetal/MetalShaders.swift", "headerAndTypesMSL"),
    ("Sources/SerenaMetal/MetalShaders.swift", "clipMSL"),
    ("Sources/SerenaMetal/MetalShaders+Outline.swift", "outlineMSL"),
    ("Sources/SerenaMetal/MetalShaders+Uber.swift", "uberVertexAndMathMSL"),
    ("Sources/SerenaMetal/MetalShaders+UberFragment.swift", "uberFragmentBodyMSL"),
    ("Sources/SerenaMetal/MetalShaders+UberFragment.swift", "uberFragmentEntriesMSL"),
    ("Sources/SerenaMetal/MetalShaders+Passes.swift", "passesMSL"),
    ("Sources/SerenaMetal/MetalShaders+Effects.swift", "effectsCoreMSL"),
    ("Sources/SerenaMetal/MetalShaders+Effects.swift", "effectsGlassAndEntryMSL"),
]

def extract_raw_multiline(filepath: str, var_name: str) -> str:
    with open(filepath, "r", encoding="utf-8") as fh:
        text = fh.read()
    pattern = re.compile(
        r"(?:private\s+)?static\s+let\s+"
        + re.escape(var_name)
        + r"\s*=\s*#\"\"\"\n(.*?)\n([ \t]*)\"\"\"#",
        re.DOTALL,
    )
    match = pattern.search(text)
    if not match:
        raise RuntimeError(f"Failed to locate raw multiline string {var_name} in {filepath}")
    body, indent = match.group(1), match.group(2)
    out_lines = []
    for line in body.split("\n"):
        if line == "" or line.strip() == "":
            out_lines.append("")
        elif line.startswith(indent):
            out_lines.append(line[len(indent):])
        else:
            out_lines.append(line)
    return "\n".join(out_lines)

parts = [extract_raw_multiline(os.path.join(root_dir, rel), name) for rel, name in segments]
unified = "\n".join(parts)

with open(out_path, "wb") as out_fh:
    out_fh.write(unified.encode("utf-8"))
PYEOF
fi

read -r FNV1A64 MSL_SHA256 < <(
  python3 - "$MSL_OUT" <<'PYEOF'
import hashlib
import sys

with open(sys.argv[1], "rb") as fh:
    data = fh.read()

h = 14695981039346656037
mask = (1 << 64) - 1
for b in data:
    h ^= b
    h = (h * 1099511628211) & mask

print(f"{h:016x} {hashlib.sha256(data).hexdigest()}")
PYEOF
)

if [[ "$EMIT_MSL_ONLY" -eq 1 ]]; then
  cat > "$MSL_OUT.sha" <<EOF
fnv1a64=$FNV1A64
msl_sha256=$MSL_SHA256
EOF
  echo "Exported unified MSL: $MSL_OUT (fnv1a64=$FNV1A64)"
  exit 0
fi

if ! command -v xcrun >/dev/null 2>&1; then
  echo "xcrun not found; Metal compilation requires macOS with Xcode's Metal Toolchain." >&2
  echo "Unified MSL was exported to $MSL_OUT (fnv1a64=$FNV1A64)." >&2
  exit 1
fi

if ! METAL_BIN="$(xcrun -sdk "$SDK" -f metal 2>/dev/null)" || \
   ! METALLIB_BIN="$(xcrun -sdk "$SDK" -f metallib 2>/dev/null)"; then
  echo "Xcode Metal Toolchain is not installed for SDK '$SDK'." >&2
  echo "Install it via: xcodebuild -downloadComponent MetalToolchain" >&2
  echo "Or pass --emit-msl-only to export $MSL_OUT (fnv1a64=$FNV1A64) without compiling." >&2
  exit 1
fi

METAL_FLAGS=(-c -O2 -ffast-math -std=metal2.4)
if [[ -n "$DEPLOYMENT_TARGET" ]]; then
  if [[ "$SDK" == "iphoneos" ]]; then
    METAL_FLAGS+=("-mios-version-min=$DEPLOYMENT_TARGET")
  else
    METAL_FLAGS+=("-mmacosx-version-min=$DEPLOYMENT_TARGET")
  fi
fi

"$METAL_BIN" "${METAL_FLAGS[@]}" "$MSL_OUT" -o "$AIR_OUT"
"$METALLIB_BIN" "$AIR_OUT" -o "$METALLIB_OUT"
rm -f "$AIR_OUT"

METALLIB_SHA256="$(
  python3 - "$METALLIB_OUT" <<'PYEOF'
import hashlib, sys
with open(sys.argv[1], "rb") as fh:
    print(hashlib.sha256(fh.read()).hexdigest())
PYEOF
)"

cat > "$SIDECAR_OUT" <<EOF
fnv1a64=$FNV1A64
msl_sha256=$MSL_SHA256
metallib_sha256=$METALLIB_SHA256
EOF

echo "Compiled $METALLIB_OUT"
echo "Wrote sidecar $SIDECAR_OUT (fnv1a64=$FNV1A64)"
