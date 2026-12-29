# Quick Start

## Prerequisites

- Free Pascal `3.3.1` (pinned in `lwpt.toml`; install via `frostney/fpc-toolchain`)
- `lwpt` (`1.0.0` or newer)
- `curl` (only required for `takt fetch`)
- Optional: `lefthook` for pre-commit formatting

## Build and test

```sh
lwpt install
lwpt build
lwpt test
```

## C ABI shared library (`libtakt`)

Build the C ABI dynamic library (`build/libtakt.dylib` with `@rpath/libtakt.dylib` install name on macOS; `build/libtakt.so` on Linux, compiled with `-Cg` for `takt` units — note that prebuilt non-PIC FPC RTL objects on Linux may emit `DT_TEXTREL` unless linked against a `-Cg`-built RTL) matching [include/takt.h](../include/takt.h) and verify it through FFI:

```sh
lwpt run build-lib
lwpt run test-ffi
# Release build (-O3 -dPRODUCTION):
lwpt run build-lib-release
# Optional Bun FFI smoke test (pass --model to also test live Laya weights):
bun run tests/ffi-smoke.ts --model "${XDG_CACHE_HOME:-$HOME/.cache}/takt/Laya-Q8_0.gguf"
```

## Optional GocciaScript adapter (`packages/goccia/`)

Core `takt` has zero third-party runtime dependencies. Hosts embedding `GocciaScript` can attach a host-injected, budget-capped `IDecisionEngine` via [packages/goccia/README.md](../packages/goccia/README.md):

```sh
# Standalone budget enforcement unit suite (also run by root `lwpt test` in CI):
lwpt test packages/goccia/source/units/Takt.Goccia.Budget.Test.pas
# Live GocciaScript integration smoke test (host:takt module + frozen global + GCStress; also run in CI):
(cd packages/goccia && lwpt install && lwpt build smoke && ./build/goccia-smoke)
# Runnable GocciaScript file-sorting example (uses cached Laya-Q8_0.gguf, or pass --reference):
(cd packages/goccia && lwpt build sort-files && ./build/sort-files)
```

## CLI usage

Fetch the verified `Laya-Q8_0.gguf` checkpoint (SHA-256 checked before saving to `${XDG_CACHE_HOME:-~/.cache}/takt/`):

```sh
./build/takt fetch
./build/takt info
./build/takt bench --runs 20
```

Run a decision from stdin (or pass `--reference` to test without downloading weights):

```sh
printf '%s\n' '{"state":"Invoice #4421 EUR 420.00","questions":{"bucket":{"type":"choice","instructions":"Pick folder","criteria":{"finance":"Invoices and tax receipts","code":"Source code"}}}}' \
  | ./build/takt decide --stdin
```

Print a local model file's SHA-256 digest, or pass `--sha256 <hex>` to verify it against an expected digest (exits 1 on mismatch):

```sh
./build/takt verify "${XDG_CACHE_HOME:-$HOME/.cache}/takt/Laya-Q8_0.gguf" \
  --sha256 ac6a51fd7a7907bc9dd61e85f7e6b989f57a635e2232a8f0345f5c51ca6cb3ea
```

## Upstream numerical parity check

When `llama-server` (with `/v1/systemone`) is running against the same `Laya-Q8_0.gguf` file:

```sh
python3 tests/parity-llama-server.py \
  --takt ./build/takt \
  --model "${XDG_CACHE_HOME:-$HOME/.cache}/takt/Laya-Q8_0.gguf" \
  --endpoint http://127.0.0.1:8080/v1/systemone
```

## Verification gates

See [docs/tooling.md](tooling.md) for the authoritative gate list (root + `packages/goccia`):

```sh
lwpt format --check
lwpt health
lwpt duplication
(cd packages/goccia && lwpt format --check && lwpt health && lwpt duplication)
```

## Pre-commit hooks

```sh
lefthook install
```
