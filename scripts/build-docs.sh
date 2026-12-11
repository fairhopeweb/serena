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

Builds a combined multi-target static DocC documentation site for Serena
(Serena umbrella + re-exported core modules, SerenaTesting, SerenaAppTooling,
SerenaInspector, and SerenaPerf) and bundles root llms.txt and llms-full.txt alongside /docs.

Options:
  --out-dir <dir>             Output site directory (default: .serena-docs-site)
  --scratch-path <dir>        SwiftPM scratch path (default: .build/docc-scratch)
  --hosting-base-path <path>  Static hosting base path (default: docs)
  --strict                    Pass --warnings-as-errors to DocC for Serena.docc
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

if [[ -n "${EXTERNAL_SG_DIR}" ]]; then
  RAW_SG_DIR="${EXTERNAL_SG_DIR}"
  mkdir -p "${RAW_SG_DIR}"
else
  RAW_SG_DIR="${WORK_DIR}/symbol-graphs"
  mkdir -p "${RAW_SG_DIR}"
fi

if [[ "${SKIP_BUILD}" -eq 0 ]]; then
  echo "Extracting symbol graphs for Serena, SerenaTesting, SerenaAppTooling, SerenaInspector, and SerenaPerf..."
  rm -f "${RAW_SG_DIR}"/*.symbols.json
  for target in Serena SerenaTesting SerenaAppTooling SerenaInspector SerenaPerf; do
    echo "  -> swift build --target ${target}"
    swift build \
      --package-path "${REPO_ROOT}" \
      --scratch-path "${SCRATCH_PATH}" \
      --target "${target}" \
      -Xswiftc -emit-symbol-graph \
      -Xswiftc -emit-symbol-graph-dir -Xswiftc "${RAW_SG_DIR}"
  done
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
  shift
  copy_module_graphs "${module}"
  local cmd=(
    "${DOCC}" convert
    --fallback-display-name "${module}"
    --fallback-bundle-identifier "dev.serena.${module}"
    --additional-symbol-graph-dir "${MOD_SG_ROOT}/${module}"
    --enable-experimental-external-link-support
    --no-transform-for-static-hosting
    --output-path "${ARCHIVES_DIR}/${module}.doccarchive"
  )
  while [[ $# -gt 0 ]]; do
    cmd+=(--dependency "$1")
    shift
  done
  echo "Building DocC archive for ${module}..."
  "${cmd[@]}"
}

build_module_archive SerenaInspector
build_module_archive SerenaTesting
build_module_archive SerenaAppTooling \
  "${ARCHIVES_DIR}/SerenaTesting.doccarchive" \
  "${ARCHIVES_DIR}/SerenaInspector.doccarchive"
build_module_archive SerenaPerf

copy_module_graphs Serena
SERENA_CMD=(
  "${DOCC}" convert
  "${REPO_ROOT}/Sources/Serena/Serena.docc"
  --fallback-display-name Serena
  --fallback-bundle-identifier dev.serena.Serena
  --additional-symbol-graph-dir "${MOD_SG_ROOT}/Serena"
  --dependency "${ARCHIVES_DIR}/SerenaInspector.doccarchive"
  --dependency "${ARCHIVES_DIR}/SerenaTesting.doccarchive"
  --dependency "${ARCHIVES_DIR}/SerenaAppTooling.doccarchive"
  --dependency "${ARCHIVES_DIR}/SerenaPerf.doccarchive"
  --enable-experimental-external-link-support
  --no-transform-for-static-hosting
  --output-path "${ARCHIVES_DIR}/Serena.doccarchive"
)
if [[ "${STRICT_MODE}" -eq 1 ]]; then
  SERENA_CMD+=(--warnings-as-errors)
fi

echo "Building DocC archive for Serena (catalog: Sources/Serena/Serena.docc, strict=${STRICT_MODE})..."
"${SERENA_CMD[@]}"

echo "Merging combined documentation archive..."
"${DOCC}" merge \
  "${ARCHIVES_DIR}/Serena.doccarchive" \
  "${ARCHIVES_DIR}/SerenaTesting.doccarchive" \
  "${ARCHIVES_DIR}/SerenaAppTooling.doccarchive" \
  "${ARCHIVES_DIR}/SerenaInspector.doccarchive" \
  "${ARCHIVES_DIR}/SerenaPerf.doccarchive" \
  --synthesized-landing-page-name Serena \
  --synthesized-landing-page-kind Package \
  --output-path "${ARCHIVES_DIR}/Combined.doccarchive"

rm -rf "${OUT_DIR}"
mkdir -p "${OUT_DIR}"

echo "Transforming combined archive for static hosting at /${HOSTING_BASE_PATH}..."
"${DOCC}" process-archive transform-for-static-hosting \
  "${ARCHIVES_DIR}/Combined.doccarchive" \
  --hosting-base-path "${HOSTING_BASE_PATH}" \
  --output-path "${OUT_DIR}/${HOSTING_BASE_PATH}"

cp "${REPO_ROOT}/llms.txt" "${OUT_DIR}/llms.txt"
cp "${REPO_ROOT}/llms-full.txt" "${OUT_DIR}/llms-full.txt"
cp "${REPO_ROOT}/vercel.json" "${OUT_DIR}/vercel.json"

if [[ "${VERCEL_PREBUILT}" -eq 1 ]]; then
  VERCEL_OUT="${REPO_ROOT}/.vercel/output"
  rm -rf "${VERCEL_OUT}"
  mkdir -p "${VERCEL_OUT}/static"
  cp -R "${OUT_DIR}/${HOSTING_BASE_PATH}" "${VERCEL_OUT}/static/${HOSTING_BASE_PATH}"
  cp "${OUT_DIR}/llms.txt" "${VERCEL_OUT}/static/llms.txt"
  cp "${OUT_DIR}/llms-full.txt" "${VERCEL_OUT}/static/llms-full.txt"
  cat > "${VERCEL_OUT}/config.json" <<EOF
{
  "version": 3,
  "routes": [
    {
      "src": "^/llms\\.txt$",
      "headers": {
        "Content-Type": "text/plain; charset=utf-8",
        "Cache-Control": "public, max-age=300, s-maxage=3600"
      },
      "continue": true
    },
    {
      "src": "^/llms-full\\.txt$",
      "headers": {
        "Content-Type": "text/plain; charset=utf-8",
        "Cache-Control": "public, max-age=300, s-maxage=3600"
      },
      "continue": true
    },
    {
      "src": "^/${HOSTING_BASE_PATH}/(css|js|img|images|downloads)/(.+)$",
      "headers": {
        "Cache-Control": "public, max-age=31536000, immutable"
      },
      "continue": true
    },
    {
      "src": "^/${HOSTING_BASE_PATH}/data/(.+)$",
      "headers": {
        "Cache-Control": "public, max-age=300, s-maxage=3600"
      },
      "continue": true
    },
    {
      "handle": "filesystem"
    },
    {
      "src": "^/${HOSTING_BASE_PATH}/?$",
      "dest": "/${HOSTING_BASE_PATH}/index.html"
    },
    {
      "src": "^/${HOSTING_BASE_PATH}/index$",
      "dest": "/${HOSTING_BASE_PATH}/index.html"
    },
    {
      "src": "^/${HOSTING_BASE_PATH}/documentation(?:/.*)?$",
      "dest": "/${HOSTING_BASE_PATH}/index.html"
    },
    {
      "src": "^/${HOSTING_BASE_PATH}/tutorials(?:/.*)?$",
      "dest": "/${HOSTING_BASE_PATH}/index.html"
    }
  ]
}
EOF
  echo "Generated Vercel Build Output API v3 bundle at ${VERCEL_OUT}"
fi

echo "Documentation site built successfully at ${OUT_DIR}"
