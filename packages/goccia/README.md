# takt-goccia

Optional [GocciaScript](https://github.com/frostney/GocciaScript) host-capability adapter for `takt` (verified against GocciaScript `main` commit `4d644a2d`, targeting the `Goccia.Embed` / `Goccia.Core` / `Goccia.VM` engine API).

Core `takt` stays free of third-party runtime dependencies; hosts that embed GocciaScript can opt into this subpackage to expose a host-injected `IDecisionEngine` to scripts under explicit call and payload budgets.

## Capability Model

- **Host-injected only:** The Pascal host loads the `ITaktModel`, creates an `IDecisionEngine`, configures `TTaktGocciaLimits`, creates a `TTaktGocciaHost`, and attaches it to a `TGocciaEngine` (`Goccia.Embed`) via `RegisterModule` (`'host:takt'`) and/or `RegisterGlobal` (`'takt'`).
- **No filesystem or model-loading surface:** Scripts never receive file paths, model loaders, or unload handles. Works cleanly even on `Engine.Bare := True` engines. The exposed surface is a frozen seven-member allowlist (both the global namespace object and every exported method object are frozen via `SetIntegrityLevel`; note that `InjectGlobalBinding` binds `takt` as a `const` global lexical binding with a non-enumerable mirror on `globalThis`):
  - `version` — `takt` library version string
  - `decide(state, questions)` — runs one decision call (consumes 1 call from budget)
  - `decideBatch(items)` — runs a batch of `{ state, questions }` items when `allowBatch` is enabled (validates all items atomically and consumes `items.length` calls)
  - `modelInfo()` — returns read-only metadata for the host-loaded model
  - `limits()` — returns the active host budget configuration
  - `remainingCalls()` — remaining calls in the current budget window
  - `callsUsed()` — calls consumed since creation or the host's last `ResetCallCount()`
- **Question schema:** Uses `Takt.JSON` question keys (`type`/`kind`, required string `instructions`, required string `id` on array-form questions, `options`/`criteria`), plus JS conveniences: `levels` as an alias for `score` options, and optional `falseDescription`/`trueDescription` for `noul` questions. Unlike `Takt.JSON`, non-string `instructions` are rejected with `TypeError`.
- **Explicit budgets & charging:**
  - `TTaktGocciaLimits.Default`: `32` calls, `8192` state bytes, `8` questions, `16` options per question, `512` instruction bytes, `256` option bytes (`key + description` combined UTF-8 bytes), `16` batch items (`allowBatch = true`).
  - `TTaktGocciaLimits.Strict`: `8` calls, `4096` state bytes, `4` questions, `8` options per question, `256` instruction bytes, `128` option bytes (`key + description` combined UTF-8 bytes), `0` batch items (`allowBatch = false`).
  - Requests rejected by input validation or budget checks do **not** burn quota. Calls that pass admission and invoke the inner `IDecisionEngine` **do** count toward `MaxCalls`, even if the backend returns an error or raises, so failing calls cannot spin indefinitely.
  - `TTaktGocciaBudgetedEngine` guards call accounting with a `TCriticalSection` and is safe to use standalone across threads.
- **Thread ownership & teardown safety:** `TTaktGocciaHost` must be created and registered on the engine's owning thread (matching GocciaScript's one-engine-per-thread model). Keep the host alive until `TGocciaEngine.Free` destroys the engine when registered as a native module (`DefineNativeModule` holds the factory method pointer). Up to `TAKT_GOCCIA_MAX_LIVE_HOSTS` (`255`) live hosts may coexist process-wide (exceeding that raises `ETaktGocciaHostLimitError`). Each host binds callbacks with a 24-bit handle encoding an 8-bit slot index and a 16-bit non-zero generation counter (cycling after 65,535 allocations of the same slot). `Destroy` clears the slot and bumps the generation under a lock so later calls fail with `TypeError`, while any in-flight callback retains a refcounted `ITaktGocciaBudgetedEngine` reference until it returns.
- **Clean JS errors:** Invalid argument types and question schema errors throw `TypeError`; budget and range violations throw `RangeError`; backend errors throw `Error`. Every `TNativeFn`, native module factory, and `RegisterGlobal` guard wraps its body in `try..except` and re-raises GocciaScript engine faults (`Goccia.EngineFault.IsEngineFault`) so memory or VM faults are never swallowed. Every `TValue` held across an allocation is rooted with `PushRoot`/`RootAt`/`PopRoots`.

## Host Attachment Example

```pascal
uses
  SysUtils,
  Goccia.Embed,
  Takt.Engine,
  Takt.Goccia,
  Takt.Goccia.Budget,
  Takt.Laya;

var
  Model: ITaktModel;
  DecisionEngine: IDecisionEngine;
  Host: TTaktGocciaHost;
  Engine: TGocciaEngine;
  ErrorMessage: UnicodeString;
  RunResult: TGocciaRunResult;
begin
  Model := TTaktLayaModel.CreateFromFile('/path/to/Laya-Q8_0.gguf', tlbAuto);
  DecisionEngine := Model.CreateEngine;

  Host := TTaktGocciaHost.Create(DecisionEngine, TTaktGocciaLimits.Strict);
  try
    Engine := TGocciaEngine.Create;
    try
      Engine.Bare := True;
      Engine.SourceKind := gskModule;
      Engine.ResultForm := grfString;
      if not Host.RegisterModule(Engine, ErrorMessage) then
        raise Exception.Create(UTF8Encode(ErrorMessage));

      RunResult := Engine.Run('rule.mjs',
        'import { decide } from "host:takt";' + LineEnding +
        'const res = decide("Invoice #42 total due $120", {' + LineEnding +
        '  category: { type: "choice", instructions: "Classify", options: ["finance", "personal"] }' + LineEnding +
        '});' + LineEnding +
        'res.answers.category.choice;');
      WriteLn(UTF8Encode(RunResult.ResultText));
    finally
      Engine.Free;
    end;
  finally
    Host.Free;
  end;
end;
```

## Testing

- **Budget unit suite (no GocciaScript checkout required; discovered and run automatically by root `lwpt test` in CI):**
  ```sh
  lwpt test packages/goccia/source/units/Takt.Goccia.Budget.Test.pas
  ```
- **Subpackage formatting, complexity, and duplication gates:** see [docs/tooling.md](../../docs/tooling.md).
- **Live GocciaScript integration smoke test (runs both dev and prod builds, `host:takt` module, frozen global + frozen methods, detached-host generation check, deterministic per-allocation `GCStress` + `GCVerify`, and optional live GGUF model):**
  First run `./build.pas engine` once inside your GocciaScript checkout (commit `4d644a2d` or newer with `source/engine/`) to generate `build/engine/gen/*.inc`, then run:
  ```sh
  bash packages/goccia/scripts/test-goccia.sh --goccia-dir /path/to/GocciaScript
  bash packages/goccia/scripts/test-goccia.sh --goccia-dir /path/to/GocciaScript --model ~/.cache/takt/Laya-Q8_0.gguf
  ```

## Packaging Notes (`lwpt` Compatibility)

Until `GocciaScript` ships its own `lwpt.toml` manifest, hosts consuming `takt-goccia` pass `takt`'s `source/units` (unit + include path), `packages/goccia/source/units` (unit + include path), and `GocciaScript`'s unit/include roots directly (see `packages/goccia/scripts/test-goccia.sh`). Key packaging constraints observed while integrating against `Goccia.Embed`:

1. **Generated prelude includes (`build/engine/gen/*.inc`) and `Goccia.PreludeSnapshot.inc`:** `Goccia.Embed` includes generated JS preludes and a per-target snapshot include (an empty snapshot stub works for embedders that compile preludes at engine startup).
2. **Compiled `.res` resources (`source/generated/*.res`):** FPC resolves `{$R ...}` resources from the `-FU` unit output directory, so build scripts copy `source/generated/*.res` into `-FU`.
3. **Compiler mode boundary (`delphiunicode` vs `delphi`) and `-OoNOFASTMATH`:** `GocciaScript` compiles in `{$mode delphiunicode}` (`string` = `UnicodeString`) with `-OoNOFASTMATH`, while core `takt` uses `{$mode delphi}` (`UTF8String`). `Takt.Goccia.pas` and `Takt.Goccia.Marshaling.pas` share `Takt.Goccia.Shared.inc` (`{$mode delphiunicode}`) and convert explicitly at the `Takt.Engine` boundary.
4. **Compiler build alignment (`toolchain.lock`):** `GocciaScript` pins an exact `fpc-toolchain` build identity (`toolchain.lock`), which `test-goccia.sh` resolves automatically when installed.
5. **Multi-root layout and shared-unit overlap:** `GocciaScript` uses four library roots (`source/engine`, `source/units`, `source/shared`, `source/generated`), and `source/shared/` currently carries its own `Shared.inc`, `TestingPascalLibrary.pas`, `HTTPClient.pas`, and `OrderedStringMap.pas`, which overlap with `lwpt`'s canonical packages until `GocciaScript` migrates to `lwpt` package dependencies.
