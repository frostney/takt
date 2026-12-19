#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FPC_BIN=""
FPC_VERSION="$(sed -n '/^\[compiler\.profiles\.pinned\]/,/^\[/s/^[[:space:]]*version[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "${ROOT_DIR}/lwpt.toml" | head -n 1)"

if [[ -n "${FPC_VERSION}" && -x "${HOME}/.lwpt/toolchains/fpc/${FPC_VERSION}/bin/fpc" ]]; then
  FPC_BIN="${HOME}/.lwpt/toolchains/fpc/${FPC_VERSION}/bin/fpc"
elif command -v fpc >/dev/null 2>&1; then
  FPC_BIN="$(command -v fpc)"
else
  echo "error: fpc not found (checked ~/.lwpt/toolchains/fpc/${FPC_VERSION:-<unpinned>} and PATH)" >&2
  exit 1
fi

TESTING_DIR="${ROOT_DIR}/.lwpt/modules/testing/packages/testing/source"
if [[ ! -d "${TESTING_DIR}" ]]; then
  echo "error: TestingPascalLibrary not installed at ${TESTING_DIR}; run 'lwpt install' first" >&2
  exit 1
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/takt-goccia-budget.XXXXXX")"
trap 'rm -rf "${TMP_DIR}"' EXIT

mkdir -p "${TMP_DIR}/units"
OUT_BIN="${TMP_DIR}/Takt.Goccia.Budget.Test"

"${FPC_BIN}" \
  -B \
  -O1 \
  -g \
  -Fu"${ROOT_DIR}/source/units" \
  -Fu"${ROOT_DIR}/packages/goccia/source/units" \
  -Fu"${TESTING_DIR}" \
  -Fi"${ROOT_DIR}/source/units" \
  -Fi"${ROOT_DIR}/packages/goccia/source/units" \
  -Fi"${TESTING_DIR}" \
  -FU"${TMP_DIR}/units" \
  -o"${OUT_BIN}" \
  "${ROOT_DIR}/packages/goccia/source/units/Takt.Goccia.Budget.Test.pas"

"${OUT_BIN}"
