# takt

Embeddable FreePascal decision engine and specialised single-architecture local model loaders.

`takt` provides a clean, value-typed `IDecisionEngine` interface backed by specialised pure-FreePascal model loaders (starting with `Laya`: `ModernBERT` encoder + 2-layer `DecisionHead` + `scorer` + per-type temperature calibration, loaded from a single `.gguf` file and accelerated via macOS `Metal` + `MetalPerformanceShaders`).

## Features

- **Zero runtime dependencies** in core units (`Takt.*`): FPC RTL + macOS `Metal` / `MetalPerformanceShaders` (`MPSMatrixMultiplication` + embedded MSL shaders compiled via `newLibraryWithSource:`, no sidecar `.metallib`).
- **Split weight/context ownership:** load immutable GPU weights once (`ITaktModel`) and create lightweight per-caller `IDecisionEngine` contexts (`Decide` and descending-length `DecideBatch`).
- **Single-file GGUF (`F16` + `Q8_0`)** with per-layer `Q8_0 -> FP16` GPU scratch dequantization (~426 MiB GPU weight buffers for `Laya-Q8_0`).
- **Multiple embedding surfaces:**
  - Native FreePascal (`lwpt` package)
  - C ABI dynamic library (`libtakt.dylib`/`.so` + `include/takt.h`)
  - Optional `GocciaScript` adapter (`packages/goccia/`) with host-injected engine and call/size budgets
- **Pure-FPC CPU reference backend** for synthetic unit tests and cross-platform CI.

## Quick start

See [docs/quick-start.md](docs/quick-start.md) and [docs/architecture.md](docs/architecture.md).

```sh
lwpt install
lwpt build
lwpt test
```

## License

[MIT](LICENSE)
