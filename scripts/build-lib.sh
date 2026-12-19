#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

REQUIRED_FPC="$(awk '
  /^\[compiler\.profiles\.pinned\]/ { in_sec = 1; next }
  /^\[/ { in_sec = 0 }
  in_sec && /^version[[:space:]]*=/ {
    gsub(/.*=[[:space:]]*"|".*/, "")
    print
    exit
  }
' lwpt.toml)"

if [ -z "$REQUIRED_FPC" ]; then
  echo "build-lib: could not read pinned compiler version from lwpt.toml" >&2
  exit 1
fi

ACTUAL_FPC="$(fpc -iV | tr -d '\r')"
if [ "$ACTUAL_FPC" != "$REQUIRED_FPC" ]; then
  echo "build-lib: expected FPC ${REQUIRED_FPC} (from lwpt.toml), got ${ACTUAL_FPC}" >&2
  exit 1
fi

MODE="${1:-dev}"
if [ "$MODE" != "dev" ] && [ "$MODE" != "release" ]; then
  echo "build-lib: invalid mode '${MODE}' (expected dev or release)" >&2
  exit 2
fi

UNAME_S="$(uname -s)"
mkdir -p build/lib-units
trap 'rm -rf build/lib-units' EXIT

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
echo "built $OUTPUT_PATH ($MODE)"
