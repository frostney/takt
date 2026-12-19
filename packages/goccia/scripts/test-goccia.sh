#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
GOCCIA_DIR="${GOCCIA_DIR:-}"
MODEL_PATH=""
FPC_BIN="${FPC_BIN:-}"
MODE="both"

usage() {
  echo "Usage: test-goccia.sh --goccia-dir <path> [--model <path.gguf>] [--fpc <path>] [--mode dev|prod|both]" >&2
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --goccia-dir)
      if [[ $# -lt 2 ]]; then usage; exit 2; fi
      GOCCIA_DIR="$2"
      shift 2
      ;;
    --model)
      if [[ $# -lt 2 ]]; then usage; exit 2; fi
      MODEL_PATH="$2"
      shift 2
      ;;
    --fpc)
      if [[ $# -lt 2 ]]; then usage; exit 2; fi
      FPC_BIN="$2"
      shift 2
      ;;
    --mode)
      if [[ $# -lt 2 ]]; then usage; exit 2; fi
      MODE="$2"
      shift 2
      ;;
    *)
      usage
      exit 2
      ;;
  esac
done

if [[ "${MODE}" != "dev" && "${MODE}" != "prod" && "${MODE}" != "both" ]]; then
  usage
  exit 2
fi

if [[ -z "${GOCCIA_DIR}" || ! -d "${GOCCIA_DIR}/source/engine" ]]; then
  echo "error: set GOCCIA_DIR or pass --goccia-dir pointing to a GocciaScript checkout with source/engine/" >&2
  exit 1
fi

GEN_DIR="${GOCCIA_DIR}/build/engine/gen"
if [[ ! -d "${GEN_DIR}" ]]; then
  echo "error: ${GEN_DIR} not found; run './build.pas engine' in ${GOCCIA_DIR} once to generate prelude includes" >&2
  exit 1
fi

if [[ -z "${FPC_BIN}" ]]; then
  LOCK_IDENTITY=""
  if [[ -f "${GOCCIA_DIR}/toolchain.lock" ]]; then
    LOCK_IDENTITY="$(sed -n 's/^[[:space:]]*identity[[:space:]]*=[[:space:]]*\([^[:space:]]*\).*/\1/p' "${GOCCIA_DIR}/toolchain.lock" | head -n 1)"
  fi
  if [[ -n "${LOCK_IDENTITY}" && -x "${HOME}/.local/share/fpc-toolchains/toolchains/${LOCK_IDENTITY}/bin/fpc" ]]; then
    FPC_BIN="${HOME}/.local/share/fpc-toolchains/toolchains/${LOCK_IDENTITY}/bin/fpc"
  elif command -v fpc >/dev/null 2>&1; then
    FPC_BIN="$(command -v fpc)"
  else
    echo "error: fpc not found" >&2
    exit 1
  fi
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/takt-goccia-smoke.XXXXXX")"
trap 'rm -rf "${TMP_DIR}"' EXIT

mkdir -p "${TMP_DIR}/snapshot"
cat > "${TMP_DIR}/snapshot/Goccia.PreludeSnapshot.inc" <<'EOF'
const
  GocciaPreludeSnapshotSize = 0;
  GocciaPreludeSnapshot: array[0..0] of Byte = (0);
EOF

run_build_mode() {
  local build_mode="$1"
  local units_dir="${TMP_DIR}/units-${build_mode}"
  local out_bin="${TMP_DIR}/goccia_integration_smoke_${build_mode}"
  local mode_flags=()

  mkdir -p "${units_dir}"
  cp "${GOCCIA_DIR}"/source/generated/*.res "${units_dir}/"

  if [[ "${build_mode}" == "prod" ]]; then
    mode_flags=(-O2 -OoNOFASTMATH -dPRODUCTION)
  else
    mode_flags=(-O- -OoNOFASTMATH -gl)
  fi

  "${FPC_BIN}" \
    "${mode_flags[@]}" \
    -Fu"${ROOT_DIR}/source/units" \
    -Fu"${ROOT_DIR}/packages/goccia/source/units" \
    -Fu"${GOCCIA_DIR}/source/engine" \
    -Fu"${GOCCIA_DIR}/source/units" \
    -Fu"${GOCCIA_DIR}/source/shared" \
    -Fu"${GOCCIA_DIR}/source/generated" \
    -Fi"${ROOT_DIR}/source/units" \
    -Fi"${ROOT_DIR}/packages/goccia/source/units" \
    -Fi"${TMP_DIR}/snapshot" \
    -Fi"${GEN_DIR}" \
    -Fi"${GOCCIA_DIR}/source/engine" \
    -Fi"${GOCCIA_DIR}/source/units" \
    -Fi"${GOCCIA_DIR}/source/shared" \
    -Fi"${GOCCIA_DIR}/source/generated" \
    -Fi"${GOCCIA_DIR}/source" \
    -FU"${units_dir}" \
    -vw-n-h-i-l-d-u-t-p-c-x- \
    -o"${out_bin}" \
    "${ROOT_DIR}/packages/goccia/tests/goccia_integration_smoke.pas"

  echo "=== GocciaScript integration smoke (${build_mode}) ==="
  if [[ -n "${MODEL_PATH}" ]]; then
    "${out_bin}" --model "${MODEL_PATH}"
  else
    "${out_bin}"
  fi
}

if [[ "${MODE}" == "dev" || "${MODE}" == "both" ]]; then
  run_build_mode dev
fi
if [[ "${MODE}" == "prod" || "${MODE}" == "both" ]]; then
  run_build_mode prod
fi
