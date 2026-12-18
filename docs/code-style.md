# Code Style

`takt` follows Delphi mode (`{$mode delphi} {$H+}`) via `{$I Takt.Shared.inc}` in every unit:

- Prefixes: `T` for classes and records, `I` for interfaces, `E` for exceptions, `F` for private fields, `A` for parameters.
- Full-word PascalCase names (`Index`, `Context`, `Position`, `Length`), no numeric suffixes, single-letter identifiers only for loop counters (`I`, `J`, `K`).
- Preserve standard uppercase initialisms everywhere (`GGUF`, `MPS`, `FPC`, `ABI`, `JSON`, `UTF8`, `CPU`, `GPU`, `MSL`, `SHA256`).
- One unit per `uses` line, alphabetized within system, third-party, and project groups.
- Keep public interfaces minimal and move internal dependencies to `implementation uses`.
- Format with `lwpt format` and verify with `lwpt format --check`.
