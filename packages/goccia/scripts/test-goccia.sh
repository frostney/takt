#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
GOCCIA_DIR="${GOCCIA_DIR:-}"
MODEL_PATH=""
FPC_BIN="${FPC_BIN:-}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --goccia-dir)
      GOCCIA_DIR="$2"
      shift 2
      ;;
    --model)
      MODEL_PATH="$2"
      shift 2
      ;;
    --fpc)
      FPC_BIN="$2"
      shift 2
      ;;
    *)
      echo "Usage: test-goccia.sh --goccia-dir <path> [--model <path.gguf>] [--fpc <path>]" >&2
      exit 2
      ;;
  esac
done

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

mkdir -p "${TMP_DIR}/units" "${TMP_DIR}/snapshot"
cp "${GOCCIA_DIR}"/source/generated/*.res "${TMP_DIR}/units/"
cat > "${TMP_DIR}/snapshot/Goccia.PreludeSnapshot.inc" <<'EOF'
const
  GocciaPreludeSnapshotSize = 0;
  GocciaPreludeSnapshot: array[0..0] of Byte = (0);
EOF

OUT_BIN="${TMP_DIR}/goccia_integration_smoke"

"${FPC_BIN}" \
  -O2 \
  -OoNOFASTMATH \
  -dPRODUCTION \
  -Fu"${ROOT_DIR}/source/units" \
  -Fu"${ROOT_DIR}/packages/goccia/source/units" \
  -Fu"${GOCCIA_DIR}/source/engine" \
  -Fu"${GOCCIA_DIR}/source/units" \
  -Fu"${GOCCIA_DIR}/source/shared" \
  -Fu"${GOCCIA_DIR}/source/generated" \
  -Fi"${ROOT_DIR}/source/units" \
  -Fi"${TMP_DIR}/snapshot" \
  -Fi"${GEN_DIR}" \
  -Fi"${GOCCIA_DIR}/source/engine" \
  -Fi"${GOCCIA_DIR}/source/units" \
  -Fi"${GOCCIA_DIR}/source/shared" \
  -Fi"${GOCCIA_DIR}/source/generated" \
  -Fi"${GOCCIA_DIR}/source" \
  -FU"${TMP_DIR}/units" \
  -vw-n-h-i-l-d-u-t-p-c-x- \
  -o"${OUT_BIN}" \
  "${ROOT_DIR}/packages/goccia/tests/goccia_integration_smoke.pas"

if [[ -n "${MODEL_PATH}" ]]; then
  "${OUT_BIN}" --model "${MODEL_PATH}"
else
  "${OUT_BIN}"
fi
