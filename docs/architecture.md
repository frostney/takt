# Architecture

## Layering

- **`Takt.Engine`** — public value types (`TTaktQuestionKind`, `TTaktOption`, `TTaktQuestion`, `TTaktAnswer`, `TTaktBatchResult`, `TTaktBatchItem`, `TTaktUsage`, `TTaktModelInfo`), interfaces (`ITaktModel`, `IDecisionEngine`), and pure validation/serialization helpers. Zero third-party or GPU dependencies.
- **`Takt.ModelPaths`** — deterministic local lookup for model files (`TAKT_MODEL_PATH`, macOS `.app/Contents/Resources`, `~/.cache/takt/`) with zero network access.
- **`Takt.Reference`** — minimal pure-FPC CPU reference backend and deterministic test engine so every unit test and CI job runs without Metal hardware.
- **`Takt.Quant`** — IEEE-754 `F16`/`BF16` scalar conversions, GGML tensor byte-sizing, and `Q8_0` block dequantization.
- **`Takt.GGUF`** — clean-room GGUF v2/v3 reader (KV metadata, tensor directory, `F32`/`F16`/`BF16`/`Q8_0` loading).
- **`Takt.Tokenizer.Unicode`, `Takt.Tokenizer.Pre` & `Takt.Tokenizer`** — pure-FPC Unicode character-class tables, GPT-2 pre-tokenizer, and thread-safe byte-level BPE tokenizer loaded directly from GGUF metadata (including longest-first user-defined added token matching and locked per-chunk caching).
- **`Takt.Laya.Prompt`** — `Laya` sequence builder (`[CLS] <type> question: ... [SEP] ([MASK] <option>)* [SEP] <state> [SEP]`), `[MASK]` sanitization, and option-budget truncation.
- **`Takt.Laya.Weights` & `Takt.Laya.CPU`** — `Laya` GGUF configuration/temperature-table loader and pure-FPC FP32 CPU reference forward pass.
- **`Takt.Metal` & `Takt.Metal.Shaders`** — Objective-C runtime (`objc_msgSend`) bindings for `Metal` and `MetalPerformanceShaders` (`MPSMatrixMultiplication`) plus embedded MSL compute kernels (LayerNorm, GeGLU, RoPE, tiled FlashAttention with sliding window, `Q8_0 -> FP16` per-layer scratch dequantization, residual/bias/ReLU).
- **`Takt.Laya.Metal` & `Takt.Laya`** — specialised `Laya` (`ModernBERT` encoder + 2-layer `DecisionHead` + `scorer` + temperature calibration) GPU runtime (`A+` scratch dequantization) and unified `ITaktModel` / `IDecisionEngine` implementation (`tlbAuto`, `tlbMetal`, `tlbCPU`).
- **`source/apps/takt.pas`** — CLI (`info`, `decide`, `bench`, `verify`, `fetch`).
- **`source/apps/libtakt.pas` + `include/takt.h`** — C ABI dynamic library (`libtakt.dylib`) exposing opaque handles and JSON request/response.
- **`packages/goccia/`** — optional `lwpt` subpackage providing a host-injected, budget-capped `GocciaScript` adapter.

## Ownership & concurrency

`ITaktModel` owns immutable loaded weights (GPU buffers on Apple Silicon, CPU arrays in reference mode). Hosts create lightweight `IDecisionEngine` contexts against a shared `ITaktModel` (or use one-call convenience factories). Each context owns its scratch buffers and serialises execution against its own Metal command queue / buffer, enabling one process to share resident weights across multiple modules or threads without duplicating model memory.

## Metal execution strategy

1. **Single command buffer per pass:** the full 30-layer forward pass encodes into one `MTLCommandBuffer` with a single `commit` + `waitUntilCompleted`.
2. **Per-layer `Q8_0 -> FP16` scratch dequant (`A+`):** `Q8_0` weights remain compressed in GPU memory (~430 MiB for `Laya-Q8_0`). Before each projection, a small MSL compute kernel dequantizes the weight matrix into a reused FP16 scratch buffer (~25 MiB) consumed by `MPSMatrixMultiplication`. `F16` GGUFs skip the dequant step.
3. **Tiled attention + local sliding window:** global layers run tiled online-softmax attention; local layers skip outside the `±64` window.
4. **FP32 reductions:** `LayerNorm`, `RoPE`, `Softmax`, `scorer`, and `act_head` accumulate in `float32` while GEMMs run in `float16`.
5. **Length bucketing:** `DecideBatch` groups items by sequence length to avoid worst-case rectangular padding.
