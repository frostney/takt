# AGENTS.md

`takt` is an MIT-licensed, clean-room FreePascal decision engine library (`Takt.*`) with specialised single-architecture model loaders (`Takt.Laya`), a C ABI dynamic library (`libtakt.dylib`/`.so`), and an optional `GocciaScript` adapter (`packages/goccia/`).

## Hard constraints

- **Toolchain:** FPC `3.3.1` (pinned in `lwpt.toml`) and `lwpt`. Every unit includes `{$I Takt.Shared.inc}`, except `GocciaScript` bridge units under `packages/goccia/` (`Takt.Goccia.pas`, `Takt.Goccia.Marshaling.pas`), which compile in `{$mode delphiunicode}` to match `Goccia.Embed`/`Goccia.Core`/`Goccia.VM`.
- **Clean-room MIT:** never copy or translate GPL/copyleft code into this repository.
- **No `objcclass` declarations** in macOS Metal/MPS bindings — call Apple frameworks through `objc_msgSend` (matching `lantaarn`) so modern macOS links cleanly without `-ld_classic`.
- **Zero-network core library:** units under `source/units/` must never open sockets or download model weights; network fetch belongs only in `source/apps/takt.pas`.
- **Embedded shaders:** keep MSL compute shader sources embedded in Pascal units (`newLibraryWithSource:`) so `lwpt` hosts and `libtakt.dylib` remain single-artifact embeddable with no sidecar `.metallib`.
- **Policy stays in the host:** `IDecisionEngine` returns raw calibrated probabilities, entropy confidence, optional `act_probability` (when the loaded checkpoint includes an act head; omitted by `Laya-GGUF`), and token usage; never bake application-specific `auto`/`review` routing into the engine.
- **Code style:** follow [docs/code-style.md](docs/code-style.md) (`T`/`I`/`E`/`F`/`A` prefixes, full-word PascalCase, preserve uppercase initialisms like `GGUF`, `MPS`, `FPC`, `ABI`, `JSON`).

## Governance & docs

- [VISION.md](VISION.md) — direction and explicit non-goals
- [DEFINITION_OF_READY.md](DEFINITION_OF_READY.md) / [DEFINITION_OF_DONE.md](DEFINITION_OF_DONE.md)
- [docs/architecture.md](docs/architecture.md) — unit layout, ownership model, Metal/MPS execution strategy
- [docs/quick-start.md](docs/quick-start.md) — setup and verification commands
- [docs/tooling.md](docs/tooling.md) — `lwpt` gates, hooks, and CI
- `lwpt --help` and `lwpt <command> --help` describe the commands; `lwpt run` lists the project's tasks.
