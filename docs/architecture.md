# Architecture

## Layering

- **`Takt.Engine`** — public value types (`TTaktQuestionKind`, `TTaktOption`, `TTaktQuestion`, `TTaktAnswer`, `TTaktBatchResult`, `TTaktBatchItem`, `TTaktUsage`, `TTaktModelInfo`), interfaces (`ITaktModel`, `IDecisionEngine`), and pure validation/serialization helpers. Zero third-party or GPU dependencies. `ActProbability` is optional (`< 0` omits `act_probability` in JSON for checkpoints without an act head, such as `Laya-GGUF`).
- **`Takt.ModelPaths`** — deterministic local lookup for model files (`TAKT_MODEL_PATH`, macOS `.app/Contents/Resources`, `~/.cache/takt/`) with zero network access.
- **`Takt.Reference`** — minimal pure-FPC CPU reference backend and deterministic test engine so every unit test and CI job runs without Metal hardware.
- **`Takt.Quant`** — IEEE-754 `F16`/`BF16` scalar conversions, GGML tensor byte-sizing, and `Q8_0` block dequantization.
- **`Takt.GGUF`** — clean-room GGUF v2/v3 reader (KV metadata, tensor directory, `F32`/`F16`/`BF16`/`Q8_0` loading).
- **`Takt.Tokenizer.Unicode`, `Takt.Tokenizer.Pre` & `Takt.Tokenizer`** — pure-FPC Unicode character-class tables, GPT-2 pre-tokenizer, and thread-safe byte-level BPE tokenizer loaded directly from GGUF metadata (including longest-first user-defined added token matching and locked per-chunk caching).
- **`Takt.Laya.Prompt`** — `Laya` sequence builder (`[CLS] <type> question: ... [SEP] ([MASK] <option>)* [SEP] <state> [SEP]`), `[MASK]` sanitization, and option-budget truncation.
- **`Takt.Laya.Weights` & `Takt.Laya.CPU`** — `Laya` GGUF configuration/temperature-table loader, tensor-shape & input validation, and pure-FPC FP32 CPU reference forward pass.
- **`Takt.Metal` & `Takt.Metal.Shaders`** — Objective-C runtime (`objc_msgSend`) bindings for `Metal` and `MetalPerformanceShaders` (`MPSMatrixMultiplication`) plus embedded MSL compute kernels (LayerNorm, GeGLU, RoPE, online-softmax attention with local sliding window, `Q8_0 -> FP16` per-layer scratch dequantization, residual/bias/ReLU).
- **`Takt.Laya.Metal` & `Takt.Laya`** — specialised `Laya` (`ModernBERT` encoder + 2-layer `DecisionHead` + FP32 CPU `scorer` + temperature calibration) GPU runtime (`A+` scratch dequantization) and unified `ITaktModel` / `IDecisionEngine` implementation (`tlbAuto`, `tlbMetal`, `tlbCPU`).
- **`source/apps/takt.pas`** — CLI (`info`, `decide`, `bench`, `verify`, `fetch`).
- **`source/units/Takt.CABI.pas` + `source/apps/libtakt.pas` + `include/takt.h`** — C ABI dynamic library (`libtakt.dylib` on macOS with `@rpath/libtakt.dylib` install name, `libtakt.so` on Linux) exposing opaque handles, thread-local `takt_last_error()`, and UTF-8 JSON request/response (`Decide` + `DecideBatch`).
- **`packages/goccia/`** — optional `lwpt` subpackage (`Takt.Goccia.Budget`, `Takt.Goccia.Marshaling`, `Takt.Goccia`) exposing a host-injected `IDecisionEngine` to `GocciaScript` (`Goccia.Embed`) as a `'host:takt'` native module and/or frozen `'takt'` global under explicit call and payload budgets.

## Ownership & concurrency

`ITaktModel` owns immutable loaded weights (Metal GPU buffers and a shared `MTLCommandQueue` on Apple Silicon; FP32 CPU arrays in reference mode). Hosts create lightweight `IDecisionEngine` contexts against a shared `ITaktModel` (or use one-call convenience factories). Each context owns its reusable scratch buffers and serialises execution with its own lock while submitting one `MTLCommandBuffer` per forward pass to the model's shared command queue, enabling one process to share resident weights across multiple modules or threads without duplicating model memory.

## Metal execution strategy

1. **Single command buffer per pass:** the full 30-layer forward pass encodes into one `MTLCommandBuffer` with a single `commit` + `waitUntilCompleted` (and verifies `MTLCommandBufferStatusCompleted`).
2. **Per-layer `Q8_0 -> FP16` scratch dequant (`A+`):** `Q8_0` weights remain compressed in GPU shared buffers (~426 MiB for `Laya-Q8_0`). Before each projection, an MSL compute kernel dequantizes the weight matrix into a single per-engine reused FP16 scratch buffer (~10.25 MiB for `Laya-Q8_0`) consumed by `MPSMatrixMultiplication`. `F16` matrices skip the dequant step; `F32`/`BF16` layer matrices convert to FP16 on load.
3. **Online-softmax attention + local sliding window:** one threadgroup per `(query, head)` streams keys in FP32 online softmax; global layers cover the full sequence, while local layers skip outside the inclusive `±64` window.
4. **FP32 math where it matters:** `LayerNorm` mean/variance reductions (including FP32 embedding decode in `embed_and_norm`), `RoPE` rotations, attention softmax accumulation, and the final CPU `scorer` (`cls.norm` -> `cls.weight` -> `GELU` -> `cls.output`) run in `float32`, while GEMMs and inter-kernel activations run in `float16`.
5. **Descending-length `DecideBatch`:** `DecideBatch` executes items sequentially in descending state byte length so GPU scratch buffers typically allocate once for the longest prompt in the batch while returning results in original input order.
6. **Numerical parity bar:** synthetic fixtures require Metal MPS to match the pure-FPC CPU reference within `1e-2` probability difference (`lwpt test`); real-model runs against `llama-server` `/v1/systemone` via `tests/parity-llama-server.py` target the same `1e-2` probability bar (`2e-2` for expected ordinal `score`) and 100% choice agreement.
