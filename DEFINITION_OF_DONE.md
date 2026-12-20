# Definition of Done

Every applicable item below is a gate, not a suggestion.

A change is shippable when:

1. `lwpt format --check` and `(cd packages/goccia && lwpt format --check)` exit 0.
2. `lwpt build`, `lwpt test` (including `packages/goccia/source/units/Takt.Goccia.Budget.Test.pas`), `lwpt run build-lib`, `lwpt run build-lib-release`, and `lwpt run test-ffi` pass on the pinned FPC 3.3.1 toolchain.
3. `lwpt health`, `lwpt duplication`, and `(cd packages/goccia && lwpt health && lwpt duplication)` stay within the manifest ceilings.
4. `lwpt agents --check` exits 0.
5. Any numerical or model-loader change passes both the synthetic CPU reference tests and, on Apple Silicon, the Metal parity suite within declared tolerances.
6. Public docs (`README.md`, `docs/*`, `include/takt.h`) match the implemented behavior.
7. Independent code review and specification checks are completed on the final head with all valid findings resolved, and the pull request description accurately reflects the final diff.

## Live verifier

The live verifier exercises `build/takt`, `build/libtakt.*`, and `packages/goccia/` against the real `Laya-Q8_0.gguf` checkpoint (rather than synthetic reference fixtures alone) on Apple Silicon macOS (Metal/MPS), alongside `.github/workflows/ci.yml` on Linux and macOS. It runs before handoff and, for a `merged` delivery, again on the merge commit on `main`.

### Before handoff

- **Engine, loader, Metal/MPS, CLI, C ABI, or `packages/goccia/` changes**:
  1. Pass items 1 to 5 above and confirm `.github/workflows/ci.yml` passes on both `linux-x64` and `macos-arm64`.
  2. Ensure the real `Laya-Q8_0.gguf` checkpoint is cached (`./build/takt fetch` if absent), verify it with `./build/takt verify "${XDG_CACHE_HOME:-$HOME/.cache}/takt/Laya-Q8_0.gguf" --sha256 ac6a51fd7a7907bc9dd61e85f7e6b989f57a635e2232a8f0345f5c51ca6cb3ea`, and exercise `./build/takt info` and `./build/takt decide --stdin` against the real weights on Apple Silicon when runtime, loader, tokenizer, or CLI behavior changed.
  3. When numerical, tokenizer, Metal/MPS, or model-loader behavior changed, run the upstream numerical parity suite against a local `llama-server` (`/v1/systemone`) loaded with the same `Laya-Q8_0.gguf` file: `python3 tests/parity-llama-server.py --takt ./build/takt --model "${XDG_CACHE_HOME:-$HOME/.cache}/takt/Laya-Q8_0.gguf" --endpoint http://127.0.0.1:8080/v1/systemone` (passing its default `1e-2` probability tolerance, `2e-2` expected ordinal score tolerance, and 100% choice agreement, as `VISION.md` and `docs/architecture.md` require).
  4. Exercise the C ABI library with the real model in both build modes (since `scripts/build-lib.sh` writes to the same `build/libtakt.*` path for dev and release): run `lwpt run build-lib` followed by `python3 tests/ffi-smoke.py --model "${XDG_CACHE_HOME:-$HOME/.cache}/takt/Laya-Q8_0.gguf"`, then `lwpt run build-lib-release` followed by `python3 tests/ffi-smoke.py --model "${XDG_CACHE_HOME:-$HOME/.cache}/takt/Laya-Q8_0.gguf"` (and `bun run tests/ffi-smoke.ts --model "${XDG_CACHE_HOME:-$HOME/.cache}/takt/Laya-Q8_0.gguf"` when C ABI or Bun FFI behavior changed).
  5. When `packages/goccia/` or shared engine/budget contracts changed, run the live GocciaScript integration smoke in both modes: `bash packages/goccia/scripts/test-goccia.sh --goccia-dir <path-to-GocciaScript> --mode both` (adding `--model "${XDG_CACHE_HOME:-$HOME/.cache}/takt/Laya-Q8_0.gguf"` when live weights are affected).
  6. Because CI runs synthetic fixtures without downloaded model weights, a local `llama-server`, or a `GocciaScript` checkout, record the Apple Silicon real-model `takt verify`/parity/FFI/`test-goccia.sh` results and exact head SHA in the pull request review note.
- **Docs- or CI-only changes** that do not alter `source/`, `include/`, `packages/`, `scripts/`, `tests/`, or `lwpt.toml`: confirm `.github/workflows/ci.yml` passes and referenced commands and paths match the repository; real-model inference runs are not required.

### After merge (`merged` delivery)

- Wait for `.github/workflows/ci.yml` (`linux-x64` and `macos-arm64`) to pass on the merge commit on `main`.
- **Engine, loader, Metal/MPS, CLI, C ABI, or `packages/goccia/` changes**: confirm the merged revision on `main`. When concurrent commits landed before the merge, check out the exact merge commit on `main`, rebuild (`lwpt build`, `lwpt run build-lib` before the dev FFI smoke, and `lwpt run build-lib-release` before the release FFI smoke), and re-run the applicable real-model checks (`./build/takt verify` / `decide`, `python3 tests/parity-llama-server.py ...` for numerical/tokenizer/Metal/loader changes, `python3 tests/ffi-smoke.py --model ...`, and `bash packages/goccia/scripts/test-goccia.sh --goccia-dir <path-to-GocciaScript> --mode both`) on an Apple Silicon macOS host (or confirm the merged tree matches the verified PR head verbatim when no concurrent commit landed).
- **Docs- or CI-only changes**: confirm the merged files and passing `ci.yml` on `main`.
