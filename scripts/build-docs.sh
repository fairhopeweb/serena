#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

OUT_DIR="${REPO_ROOT}/.serena-docs-site"
SCRATCH_PATH="${REPO_ROOT}/.build/docc-scratch"
HOSTING_BASE_PATH="docs"
STRICT_MODE=0
VERCEL_PREBUILT=0
SKIP_BUILD=0
EXTERNAL_SG_DIR=""

usage() {
  cat <<'EOF'
Usage: scripts/build-docs.sh [options]

Builds a combined static DocC site for the documentation targets in .spi.yml
and bundles root llms.txt and llms-full.txt alongside /docs.

Options:
  --out-dir <dir>             Output site directory (default: .serena-docs-site)
  --scratch-path <dir>        SwiftPM scratch path (default: .build/docc-scratch)
  --hosting-base-path <path>  Static hosting base path (default: docs)
  --strict                    Treat DocC warnings as errors for every module
  --vercel-prebuilt           Also emit Build Output API v3 into .vercel/output
  --symbol-graph-dir <dir>    Use or write symbol graphs in <dir>
  --skip-build                Reuse existing symbol graphs in --symbol-graph-dir
  -h, --help                  Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --out-dir)
      OUT_DIR="$2"
      shift 2
      ;;
    --scratch-path)
      SCRATCH_PATH="$2"
      shift 2
      ;;
    --hosting-base-path)
      HOSTING_BASE_PATH="${2#/}"
      HOSTING_BASE_PATH="${HOSTING_BASE_PATH%/}"
      shift 2
      ;;
    --strict)
      STRICT_MODE=1
      shift
      ;;
    --vercel-prebuilt)
      VERCEL_PREBUILT=1
      shift
      ;;
    --symbol-graph-dir)
      EXTERNAL_SG_DIR="$2"
      shift 2
      ;;
    --skip-build)
      SKIP_BUILD=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "ERROR: Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

# The base is both a relative output directory and a literal URL prefix.
if [[ ! "${HOSTING_BASE_PATH}" =~ ^[a-zA-Z0-9_-][a-zA-Z0-9._-]*(/[a-zA-Z0-9_-][a-zA-Z0-9._-]*)*$ ]]; then
  echo "ERROR: Invalid hosting base path: ${HOSTING_BASE_PATH}" >&2
  exit 1
fi

# Keep unrelated output-directory contents intact. Record the three generated files so a
# subsequent build can distinguish them from unrelated files with the same names.
SITE_PATH="${OUT_DIR}/${HOSTING_BASE_PATH}"
SIDECARS=(llms.txt llms-full.txt vercel.json)
sidecar_checksums() {
  (cd "$1" && cksum "${SIDECARS[@]}")
}
check_output() {
  local name path part="${OUT_DIR}"
  local components=()
  IFS=/ read -r -a components <<< "${HOSTING_BASE_PATH}"
  [[ -n "${OUT_DIR}" && ! -L "${OUT_DIR}" ]] || return 1
  for name in "${components[@]}"; do
    part="${part}/${name}"
    [[ ! -L "${part}" ]] || return 1
  done
  if [[ -e "${SITE_PATH}" ]]; then
    [[ -f "${SITE_PATH}/linkable-entities.json" && -f "${SITE_PATH}/.serena-outputs" ]] || return 1
  fi
  for name in "${SIDECARS[@]}"; do
    path="${OUT_DIR}/${name}"
    [[ "${components[0]}" != "${name}" && ! -L "${path}" ]] || return 1
    if [[ -e "${path}" ]]; then
      [[ -f "${path}" && -f "${SITE_PATH}/.serena-outputs" ]] || return 1
    fi
  done
  if [[ -f "${SITE_PATH}/.serena-outputs" ]]; then
    sidecar_checksums "${OUT_DIR}" | cmp -s - "${SITE_PATH}/.serena-outputs" || return 1
  fi
}
if ! check_output; then
  echo "ERROR: Unrecognized or modified output in ${OUT_DIR}; use a fresh --out-dir" >&2
  exit 1
fi

# .spi.yml uses a single flow sequence of unquoted Swift target names.
targets="$(sed -n 's/^ *- documentation_targets: *\[\(.*\)\] *$/\1/p' "${REPO_ROOT}/.spi.yml")"
IFS=', ' read -r -a MODULES <<< "${targets}"
if [[ "${MODULES[0]:-}" != Serena || "${#MODULES[@]}" -lt 2 ]]; then
  echo "ERROR: Expected Serena and supporting documentation_targets in .spi.yml" >&2
  exit 1
fi

resolve_docc() {
  if [[ -n "${DOCC_BIN:-}" ]]; then
    if "${DOCC_BIN}" convert --help >/dev/null 2>&1; then
      printf '%s\n' "${DOCC_BIN}"
      return 0
    fi
    echo "ERROR: DOCC_BIN='${DOCC_BIN}' is not executable" >&2
    return 1
  fi

  local candidate
  if command -v docc >/dev/null 2>&1; then
    candidate="$(command -v docc)"
    if "${candidate}" convert --help >/dev/null 2>&1; then
      printf '%s\n' "${candidate}"
      return 0
    fi
  fi

  if [[ "$(uname -s)" == "Darwin" ]]; then
    local candidates=(
      "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/docc"
      "/Applications/Xcode_27.2.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/docc"
    )
    for candidate in "${candidates[@]}"; do
      if [[ -x "${candidate}" ]] && "${candidate}" convert --help >/dev/null 2>&1; then
        printf '%s\n' "${candidate}"
        return 0
      fi
    done
    if command -v xcrun >/dev/null 2>&1; then
      candidate="$(xcrun --find docc 2>/dev/null || true)"
      if [[ -n "${candidate}" && -x "${candidate}" ]] && "${candidate}" convert --help >/dev/null 2>&1; then
        printf '%s\n' "${candidate}"
        return 0
      fi
    fi
  fi

  echo "ERROR: Could not locate a runnable 'docc' binary (set DOCC_BIN to override)." >&2
  return 1
}

DOCC="$(resolve_docc)"
echo "Using docc: ${DOCC}"

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/serena-docc-work.XXXXXX")"
cleanup() {
  rm -rf "${WORK_DIR}"
}
trap cleanup EXIT

if [[ "${SKIP_BUILD}" -eq 1 ]]; then
  if [[ -z "${EXTERNAL_SG_DIR}" || ! -d "${EXTERNAL_SG_DIR}" ]]; then
    echo "ERROR: --skip-build needs an existing --symbol-graph-dir" >&2
    exit 1
  fi
  RAW_SG_DIR="${EXTERNAL_SG_DIR}"
else
  # SwiftPM can skip unchanged modules even if their emitted graphs have been deleted.
  # A fresh output path changes the compiler invocation and keeps partial builds private.
  RAW_SG_DIR="${WORK_DIR}/symbol-graphs"
  mkdir -p "${RAW_SG_DIR}"
  echo "Extracting symbol graphs for ${MODULES[*]}..."
  for target in "${MODULES[@]}"; do
    echo "  -> swift build --target ${target}"
    swift build \
      --package-path "${REPO_ROOT}" \
      --scratch-path "${SCRATCH_PATH}" \
      --target "${target}" \
      -Xswiftc -emit-symbol-graph \
      -Xswiftc -emit-symbol-graph-dir -Xswiftc "${RAW_SG_DIR}"
  done
  if [[ -n "${EXTERNAL_SG_DIR}" ]]; then
    mkdir -p "${EXTERNAL_SG_DIR}"
    for target in "${MODULES[@]}"; do
      rm -f "${EXTERNAL_SG_DIR}/${target}.symbols.json" "${EXTERNAL_SG_DIR}/${target}"@*.symbols.json
      for graph in "${RAW_SG_DIR}/${target}.symbols.json" "${RAW_SG_DIR}/${target}"@*.symbols.json; do
        if [[ -f "${graph}" ]]; then cp "${graph}" "${EXTERNAL_SG_DIR}/"; fi
      done
    done
  fi
fi

ARCHIVES_DIR="${WORK_DIR}/archives"
MOD_SG_ROOT="${WORK_DIR}/module-sg"
mkdir -p "${ARCHIVES_DIR}" "${MOD_SG_ROOT}"

copy_module_graphs() {
  local module="$1"
  local dest="${MOD_SG_ROOT}/${module}"
  mkdir -p "${dest}"
  local found=0
  if [[ -f "${RAW_SG_DIR}/${module}.symbols.json" ]]; then
    cp "${RAW_SG_DIR}/${module}.symbols.json" "${dest}/"
    found=1
  fi
  shopt -s nullglob
  for ext_file in "${RAW_SG_DIR}/${module}"@*.symbols.json; do
    cp "${ext_file}" "${dest}/"
    found=1
  done
  shopt -u nullglob
  if [[ "${found}" -eq 0 ]]; then
    echo "ERROR: Missing symbol graph for module '${module}' in '${RAW_SG_DIR}'" >&2
    return 1
  fi
}

build_module_archive() {
  local module="$1"
  copy_module_graphs "${module}"
  local cmd=("${DOCC}" convert)
  if [[ "${module}" == Serena ]]; then
    cmd+=("${REPO_ROOT}/Sources/Serena/Serena.docc")
  fi
  if [[ "${STRICT_MODE}" -eq 1 ]]; then
    cmd+=(--warnings-as-errors)
  fi
  cmd+=(
    --fallback-display-name "${module}"
    --fallback-bundle-identifier "dev.serena.${module}"
    --additional-symbol-graph-dir "${MOD_SG_ROOT}/${module}"
    --enable-experimental-external-link-support
    --no-transform-for-static-hosting
    --output-path "${ARCHIVES_DIR}/${module}.doccarchive"
  )
  local dependency
  for dependency in "${ARCHIVES[@]:1}"; do
    cmd+=(--dependency "${dependency}")
  done
  echo "Building DocC archive for ${module}..."
  "${cmd[@]}"
}

# Resolve links to supporting modules before converting the umbrella catalog.
ARCHIVES=("${ARCHIVES_DIR}/Serena.doccarchive")
for module in "${MODULES[@]:1}"; do
  build_module_archive "${module}"
  ARCHIVES+=("${ARCHIVES_DIR}/${module}.doccarchive")
done
build_module_archive Serena

echo "Merging combined documentation archive..."
"${DOCC}" merge "${ARCHIVES[@]}" \
  --synthesized-landing-page-name Serena \
  --synthesized-landing-page-kind Package \
  --output-path "${ARCHIVES_DIR}/Combined.doccarchive"

echo "Transforming combined archive for static hosting at /${HOSTING_BASE_PATH}..."
"${DOCC}" process-archive transform-for-static-hosting \
  "${ARCHIVES_DIR}/Combined.doccarchive" \
  --hosting-base-path "${HOSTING_BASE_PATH}" \
  --output-path "${WORK_DIR}/site"

cp "${REPO_ROOT}/llms.txt" "${REPO_ROOT}/llms-full.txt" "${WORK_DIR}/"
sed "s|\"/docs|\"/${HOSTING_BASE_PATH}|g" "${REPO_ROOT}/vercel.json" > "${WORK_DIR}/vercel.json"
sidecar_checksums "${WORK_DIR}" > "${WORK_DIR}/site/.serena-outputs"
check_output
mkdir -p "$(dirname "${SITE_PATH}")"
if [[ -d "${SITE_PATH}" ]]; then mv "${SITE_PATH}" "${WORK_DIR}/previous"; fi
mv "${WORK_DIR}/site" "${SITE_PATH}"
for name in "${SIDECARS[@]}"; do mv -f "${WORK_DIR}/${name}" "${OUT_DIR}/${name}"; done

if [[ "${VERCEL_PREBUILT}" -eq 1 ]]; then
  VERCEL_OUT="${REPO_ROOT}/.vercel/output"
  rm -rf "${VERCEL_OUT}"
  mkdir -p "$(dirname "${VERCEL_OUT}/static/${HOSTING_BASE_PATH}")"
  cp -R "${OUT_DIR}/${HOSTING_BASE_PATH}" "${VERCEL_OUT}/static/${HOSTING_BASE_PATH}"
  cp "${OUT_DIR}/llms.txt" "${OUT_DIR}/llms-full.txt" "${VERCEL_OUT}/static/"

  # Build Output API v3 expects regex routes, not project-level headers and rewrites.
  swift - "${OUT_DIR}/vercel.json" > "${VERCEL_OUT}/config.json" <<'SWIFT'
#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

struct Project: Decodable {
  struct Header: Decodable { let key, value: String }
  struct Rule: Decodable {
    let source: String
    let headers: [Header]
  }
  struct Rewrite: Decodable { let source, destination: String }
  let headers: [Rule]
  let rewrites: [Rewrite]
}

struct Output: Encodable {
  struct Route: Encodable {
    var src, dest, handle: String?
    var headers: [String: String]?
    var `continue`: Bool?
  }
  let version = 3
  var routes: [Route] = []
}

// Preserve asset groups, escape literal dots, and allow an empty :path* suffix.
func pattern(_ source: String) -> String {
  let path = source.replacing(".", with: "\\.").replacing("/:path*", with: "(?:/.*)?")
  return "^\(path)/?$"
}

let url = URL(fileURLWithPath: CommandLine.arguments[1])
let project = try JSONDecoder().decode(Project.self, from: Data(contentsOf: url))
var output = Output()
for rule in project.headers {
  let fields = Dictionary(uniqueKeysWithValues: rule.headers.map { ($0.key, $0.value) })
  output.routes.append(.init(src: pattern(rule.source), headers: fields, continue: true))
}
output.routes.append(.init(handle: "filesystem"))
for rule in project.rewrites {
  output.routes.append(.init(src: pattern(rule.source), dest: rule.destination))
}
let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
print(String(decoding: try encoder.encode(output), as: UTF8.self))
SWIFT
  echo "Generated Vercel Build Output API v3 bundle at ${VERCEL_OUT}"
fi

echo "Documentation site built successfully at ${OUT_DIR}"
