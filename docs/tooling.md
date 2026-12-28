# Tooling

All build, test, format, and codebase-health commands run through `lwpt` against `lwpt.toml`:

- `lwpt build` — builds declared executables under `build/` (pass `--mode release` for production flags).
- `lwpt test` — discovers and runs co-located `*.Test.pas` suites across the repository (including `packages/goccia/source/units/Takt.Goccia.Budget.Test.pas`; the `GocciaScript` integration smoke lives under `packages/goccia/tests/` without the `.Test.pas` suffix).
- `lwpt run build-lib` / `lwpt run build-lib-release` — builds the C ABI shared library (`build/libtakt.dylib` or `build/libtakt.so`) on FPC `3.3.1`.
- `lwpt run test-ffi` — runs the portable `ctypes` FFI smoke test (including multi-threaded FP safety) against the built shared library.
- `(cd packages/goccia && lwpt format --check && lwpt health && lwpt duplication)` — runs formatting, complexity, and duplication gates for the optional `packages/goccia/` subpackage.
- `(cd packages/goccia && lwpt install && lwpt build smoke && ./build/goccia-smoke)` — installs `GocciaScript` as an `lwpt` dependency and runs the adapter's integration smoke against it.
- `lwpt format` / `lwpt format --check` — canonical Pascal formatter.
- `lwpt health` — per-file and per-routine cyclomatic/cognitive complexity ceilings (configured under `[health]` in `lwpt.toml`).
- `lwpt duplication` — token clone ceiling (`[duplication]` in `lwpt.toml`).

GitHub Actions (`.github/workflows/ci.yml`) runs these gates on both Linux (`ubuntu-24.04`) and macOS (`macos-latest`) using `frostney/fpc-toolchain` (`3.3.1-b22`).
