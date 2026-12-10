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

sha256_file() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  elif command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    echo "Neither shasum nor sha256sum found in PATH" >&2
    exit 1
  fi
}

if [[ -n "$INPUT_MSL" ]]; then
  if [[ ! -f "$INPUT_MSL" ]]; then
    echo "Input MSL file not found: $INPUT_MSL" >&2
    exit 1
  fi
  cp "$INPUT_MSL" "$MSL_OUT"
else
  swift - "$ROOT_DIR" "$MSL_OUT" <<'SWIFTEOF'
import Foundation

let rootDir = CommandLine.arguments[1]
let outPath = CommandLine.arguments[2]

let segments: [(String, String)] = [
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

func extractRawMultiline(filePath: String, varName: String) throws -> String {
  let text = try String(contentsOfFile: filePath, encoding: .utf8)
  let decls = ["private static let \(varName) = #\"\"\"\n", "static let \(varName) = #\"\"\"\n"]
  var startIdx: String.Index?
  for marker in decls {
    if let range = text.range(of: marker) {
      startIdx = range.upperBound
      break
    }
  }
  guard let bodyStart = startIdx else {
    fputs("Failed to locate raw multiline string \(varName) in \(filePath)\n", stderr)
    exit(1)
  }
  guard let closeRange = text.range(of: "\"\"\"#", range: bodyStart..<text.endIndex) else {
    fputs("Failed to locate closing delimiter for \(varName) in \(filePath)\n", stderr)
    exit(1)
  }
  var lineStart = closeRange.lowerBound
  while lineStart > bodyStart && text[text.index(before: lineStart)] != "\n" {
    lineStart = text.index(before: lineStart)
  }
  let indent = String(text[lineStart..<closeRange.lowerBound])
  let bodyEnd = lineStart > bodyStart ? text.index(before: lineStart) : lineStart
  let body = String(text[bodyStart..<bodyEnd])
  let stripped = body.split(separator: "\n", omittingEmptySubsequences: false).map { raw -> String in
    let line = String(raw)
    if line.trimmingCharacters(in: .whitespaces).isEmpty { return "" }
    if !indent.isEmpty && line.hasPrefix(indent) { return String(line.dropFirst(indent.count)) }
    return line
  }
  return stripped.joined(separator: "\n")
}

let parts = try segments.map { rel, name in
  try extractRawMultiline(filePath: "\(rootDir)/\(rel)", varName: name)
}
let unified = parts.joined(separator: "\n")
try Data(unified.utf8).write(to: URL(fileURLWithPath: outPath), options: .atomic)
SWIFTEOF
fi

FNV1A64="$(
  swift - "$MSL_OUT" <<'SWIFTEOF'
import Foundation

let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
var hash: UInt64 = 14_695_981_039_346_656_037
for byte in data {
  hash ^= UInt64(byte)
  hash &*= 1_099_511_628_211
}
let hex = String(hash, radix: 16, uppercase: false)
print(String(repeating: "0", count: max(0, 16 - hex.count)) + hex)
SWIFTEOF
)"
MSL_SHA256="$(sha256_file "$MSL_OUT")"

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

METALLIB_SHA256="$(sha256_file "$METALLIB_OUT")"

cat > "$SIDECAR_OUT" <<EOF
fnv1a64=$FNV1A64
msl_sha256=$MSL_SHA256
metallib_sha256=$METALLIB_SHA256
EOF

echo "Compiled $METALLIB_OUT"
echo "Wrote sidecar $SIDECAR_OUT (fnv1a64=$FNV1A64)"
