#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

REQUIRED_FPC="3.3.1"
ACTUAL_FPC="$(fpc -iV | tr -d '\r')"
if [ "$ACTUAL_FPC" != "$REQUIRED_FPC" ]; then
  echo "build-lib: expected FPC ${REQUIRED_FPC}, got ${ACTUAL_FPC}" >&2
  exit 1
fi

MODE="${1:-dev}"
if [ "$MODE" != "dev" ] && [ "$MODE" != "release" ]; then
  echo "build-lib: invalid mode '${MODE}' (expected dev or release)" >&2
  exit 2
fi

UNAME_S="$(uname -s)"
mkdir -p build/lib-units

FPC_FLAGS=(-Cg -dTAKT_SHARED_LIBRARY -FUbuild/lib-units -FEbuild)
if [ "$MODE" = "release" ]; then
  FPC_FLAGS+=(-O3 -dPRODUCTION)
fi

if [ "$UNAME_S" = "Darwin" ]; then
  OUTPUT_PATH="build/libtakt.dylib"
  FPC_FLAGS+=(-k-install_name -k@rpath/libtakt.dylib)
else
  OUTPUT_PATH="build/libtakt.so"
fi

fpc @lwpt.cfg "${FPC_FLAGS[@]}" -o"$OUTPUT_PATH" source/apps/libtakt.pas
rm -rf build/lib-units

echo "built $OUTPUT_PATH ($MODE)"
