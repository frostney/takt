# Tooling

All build, test, format, and codebase-health commands run through `lwpt` against `lwpt.toml`:

- `lwpt build` — builds declared executables under `build/` (pass `--mode release` for production flags).
- `lwpt test` — discovers and runs co-located `*.Test.pas` suites.
- `lwpt format` / `lwpt format --check` — canonical Pascal formatter.
- `lwpt health` — per-file and per-routine cyclomatic/cognitive complexity ceilings (configured under `[health]` in `lwpt.toml`).
- `lwpt duplication` — token clone ceiling (`[duplication]` in `lwpt.toml`).
- `lwpt agents` / `lwpt agents --check` — keeps the command block in `AGENTS.md` in sync with `lwpt.toml`.

GitHub Actions (`.github/workflows/ci.yml`) runs these gates on both Linux (`ubuntu-24.04`) and macOS (`macos-latest`) using `frostney/fpc-toolchain` (`3.3.1-b17`).
