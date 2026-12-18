# Vision

`takt` is an embeddable FreePascal decision engine and a home for specialised, single-architecture local model loaders.

## Core principles

1. **Specialised loaders, never a general multi-model framework.** Each model architecture gets one focused, clean-room FreePascal unit (starting with `Takt.Laya` for `ModernBERT` + `DecisionHead`), with no dynamic compute-graph engine or generic tensor DSL.
2. **General-purpose embeddability first.** Core `Takt.*` units depend only on the FPC RTL and macOS system frameworks (`Metal` + `MetalPerformanceShaders`), exposing:
   - a pure-Pascal `lwpt` package (`ITaktModel` + `IDecisionEngine`),
   - a small C ABI dynamic library (`libtakt.dylib` + `include/takt.h`), and
   - an optional subpackage (`packages/goccia/`) for host-injected, budget-capped `GocciaScript` embedding.
3. **Policy stays in the host.** `IDecisionEngine` accepts plain UTF-8 state (text or JSON) and questions (`choice`, `score`, `noul`), returning raw calibrated probabilities, entropy confidence, optional `act_probability` (populated when the loaded checkpoint includes an act head; omitted when absent, as in `Laya-GGUF`), and token usage. Host applications (such as a file organiser or command launcher) own their own routing thresholds and safety rules.
4. **Zero-surprise library I/O.** Core library calls never touch the network, never download weights implicitly, and never require sidecar `.metallib` files.
5. **Strict numerical verification.** Every loader is verified against a pure-FPC CPU reference backend on synthetic fixtures and against an external upstream reference (`llama-server` `/v1/systemone`) on real GGUF weights.

## Explicit non-goals

- General-purpose multi-architecture inference or autoregressive LLM chat generation.
- Bundling third-party C++ inference runtimes (`libllama`, `libmlx`, ONNX Runtime) inside core `takt`.
- Hardcoded application policies (file-move thresholds, destructive-action routing, UI concerns).
- Reusing copyleft/GPL inference units: all source in `takt` is clean-room MIT-licensed Pascal and MSL.
