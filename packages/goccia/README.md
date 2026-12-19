# takt-goccia

Optional [GocciaScript](https://github.com/frostney/GocciaScript) host-capability adapter for `takt` (targeting GocciaScript's `Goccia.Embed` / `Goccia.Core` / `Goccia.VM` engine API).

Core `takt` stays free of third-party runtime dependencies; hosts that embed GocciaScript can opt into this subpackage to expose a host-injected `IDecisionEngine` to scripts under explicit call and payload budgets.

## Capability Model

- **Host-injected only:** The Pascal host loads the `ITaktModel`, creates an `IDecisionEngine`, configures `TTaktGocciaLimits`, creates a `TTaktGocciaHost`, and attaches it to a `TGocciaEngine` (`Goccia.Embed`) via `RegisterModule` (`'host:takt'`) and/or `RegisterGlobal` (`'takt'`).
- **No filesystem or model-loading surface:** Scripts never receive file paths, model loaders, or unload handles. Works cleanly even on `Engine.Bare := True` engines. The exposed surface is a frozen seven-member allowlist:
  - `version` — `takt` library version string
  - `decide(state, questions)` — runs one decision call (consumes 1 call from budget)
  - `decideBatch(items)` — runs a batch of `{ state, questions }` items when `allowBatch` is enabled (validates all items atomically and consumes `items.length` calls)
  - `modelInfo()` — returns read-only metadata for the host-loaded model
  - `limits()` — returns the active host budget configuration
  - `remainingCalls()` — remaining calls in the current budget window
  - `callsUsed()` — calls consumed since creation or the host's last `ResetCallCount()`
- **Explicit budgets:** `TTaktGocciaLimits.Default` (32 calls, 8 KiB state, 8 questions, 16 options, batch up to 16) and `TTaktGocciaLimits.Strict` (8 calls, 4 KiB state, 4 questions, 8 options, batch disabled).
- **Clean JS errors:** Invalid argument types throw `TypeError`; budget and range violations throw `RangeError` without burning quota; engine errors throw `Error`. No Pascal exception escapes across `TNativeFn`.
- **GC & teardown safety:** Every `TValue` held across an allocation is rooted with `PushRoot`/`RootAt`/`PopRoots`. Each `TTaktGocciaHost` binds via a 24-bit per-thread slot ID (`NewNativeFunctionData`/`NativeData`) cleared on `Destroy`, so detached callbacks fail cleanly instead of dangling.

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
  Err: UnicodeString;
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
      if not Host.RegisterModule(Engine, Err) then
        raise Exception.Create(UTF8Encode(Err));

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

- **Budget unit suite (no GocciaScript checkout required, runs in CI):**
  ```sh
  lwpt run test-goccia-budget
  ```
- **Live GocciaScript integration smoke test (native `host:takt` module + frozen global, optional live GGUF model):**
  ```sh
  bash packages/goccia/scripts/test-goccia.sh --goccia-dir /path/to/GocciaScript
  bash packages/goccia/scripts/test-goccia.sh --goccia-dir /path/to/GocciaScript --model ~/.cache/takt/Laya-Q8_0.gguf
  ```

## Notes for Upstreaming `lwpt` Support in GocciaScript

Building `takt-goccia` directly against GocciaScript's `Goccia.Embed` engine surfaced five concrete items to address when adding a root `lwpt.toml` to `GocciaScript`:

1. **Build-time generated prelude includes (`build/engine/gen/*.inc`) and `Goccia.PreludeSnapshot.inc`:** `Goccia.Embed` includes 24 generated JS prelude `.inc` files and a per-target `Goccia.PreludeSnapshot.inc`. An `lwpt` package needs a declarative pre-build/generated-asset step (plus a default empty-snapshot fallback include) so consumers do not run `build.pas` out of band.
2. **Compiled `.res` resources (`source/generated/*.res`):** FPC resolves `{$R ...}` resources relative to the `-FU` unit output directory, so `lwpt` needs a way for a package to publish `.res` assets alongside units (or resolve them from the package directory).
3. **Compiler mode boundary (`delphiunicode` vs `delphi`) and `-OoNOFASTMATH`:** `GocciaScript` compiles with `{$mode delphiunicode}` (`string` = `UnicodeString`) and requires `-OoNOFASTMATH` for IEEE-754 correctness, while `takt` and `lwpt` use `{$mode delphi}` (`UTF8String`). Bridge units compile in `{$mode delphiunicode}` and convert explicitly at the `Takt.Engine` boundary.
4. **Exact `fpc-toolchain` build identity pinning:** `GocciaScript` pins an exact `toolchain.lock` build (e.g. `3.3.1+14`) whereas `lwpt.toml` currently pins `version = "3.3.1"`. Matching build-identity pins (or keeping compatibility across `3.3.1+N` builds) avoids `Generics.Defaults` / RTL drift across consumers.
5. **Multi-root units and shared utility overlap:** `GocciaScript` spans four library roots (`source/engine`, `source/units`, `source/shared`, `source/generated`), and `source/shared/` still contains `Shared.inc`, `TestingPascalLibrary.pas`, `HTTPClient.pas`, and `OrderedStringMap.pas`, which collide with `lwpt`'s canonical packages when both appear on `-Fu`/`-Fi`. Completing Path A adoption removes those collisions so `packages/goccia/lwpt.toml` can depend on `gocciascript` cleanly.
