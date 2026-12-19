program goccia_integration_smoke;

{$mode delphiunicode}
{$H+}

uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  SysUtils,

  Goccia.Embed,

  Takt.Engine,
  Takt.Goccia,
  Takt.Goccia.Budget,
  Takt.Laya,
  Takt.Reference;

procedure Check(const ACondition: Boolean; const AMessage: UnicodeString);
begin
  if not ACondition then
  begin
    WriteLn(ErrOutput, 'FAIL: ', UTF8Encode(AMessage));
    Halt(1);
  end;
end;

procedure RunReferenceSuite;
var
  Model: ITaktModel;
  DecisionEngine: IDecisionEngine;
  Limits: TTaktGocciaLimits;
  Host: TTaktGocciaHost;
  Engine: TGocciaEngine;
  Err: UnicodeString;
  RunResult: TGocciaRunResult;
begin
  Model := TTaktReferenceModel.Create;
  DecisionEngine := Model.CreateEngine;

  // 1. Native module mode (Bare engine — zero filesystem or runtime surface).
  Limits := TTaktGocciaLimits.Default;
  Limits.MaxCalls := 4;
  Limits.MaxStateBytes := 128;
  Limits.MaxBatchItems := 2;

  Host := TTaktGocciaHost.Create(DecisionEngine, Limits);
  try
    Engine := TGocciaEngine.Create;
    try
      Engine.Bare := True;
      Engine.SourceKind := gskModule;
      Engine.ResultForm := grfString;
      Check(Host.RegisterModule(Engine, Err), 'RegisterModule failed: ' + Err);

      RunResult := Engine.Run('smoke.mjs',
        'import * as takt from "host:takt";' + LineEnding +
        'import { decide, decideBatch, modelInfo, limits, remainingCalls, callsUsed, version } from "host:takt";' + LineEnding +
        'const exportedKeys = Object.keys(takt).sort().join(",");' + LineEnding +
        'if (exportedKeys !== "callsUsed,decide,decideBatch,limits,modelInfo,remainingCalls,version") throw new Error("unexpected keys: " + exportedKeys);' + LineEnding +
        'if (version !== "0.1.0") throw new Error("unexpected version: " + version);' + LineEnding +
        'if (modelInfo().name !== "takt-reference") throw new Error("unexpected model name");' + LineEnding +
        'if (limits().maxCalls !== 4 || remainingCalls() !== 4 || callsUsed() !== 0) throw new Error("unexpected initial budget");' + LineEnding +
        'const r1 = decide("Überweisung Steuer Rechnung 2026 €", {' + LineEnding +
        '  category: { type: "choice", instructions: "Classify document.", options: { finance: "Steuer Rechnung €", personal: "Urlaub Fotos" } },' + LineEnding +
        '  priority: { type: "score", instructions: "Urgency", levels: ["low", "medium", "high"] },' + LineEnding +
        '  archive: { type: "noul", instructions: "Archive directly?" }' + LineEnding +
        '});' + LineEnding +
        'if (!r1.ok || r1.answers.category.choice !== "finance") throw new Error("bad choice: " + r1.answers.category.choice);' + LineEnding +
        'if (typeof r1.answers.priority.score !== "number") throw new Error("missing score");' + LineEnding +
        'if (typeof r1.answers.archive.value !== "boolean" || typeof r1.answers.archive.probability !== "number") throw new Error("missing noul");' + LineEnding +
        'if (callsUsed() !== 1 || remainingCalls() !== 3) throw new Error("bad call count after r1");' + LineEnding +
        'const b = decideBatch([' + LineEnding +
        '  { state: "invoice receipt", questions: [{ id: "cat", type: "choice", instructions: "Pick", options: ["finance", "personal"] }] },' + LineEnding +
        '  { state: "family holiday", questions: [{ id: "cat", type: "choice", instructions: "Pick", options: ["finance", "personal"] }] }' + LineEnding +
        ']);' + LineEnding +
        'if (!b.ok || b.results.length !== 2 || callsUsed() !== 3 || remainingCalls() !== 1) throw new Error("bad batch accounting");' + LineEnding +
        'let typeErr = ""; try { decide(123, {}); } catch (e) { typeErr = e.name; }' + LineEnding +
        'if (typeErr !== "TypeError" || remainingCalls() !== 1) throw new Error("expected TypeError without burning call: " + typeErr);' + LineEnding +
        'let rangeErr = ""; try { decide("x".repeat(200), [{ type: "choice", instructions: "Pick", options: ["a", "b"] }]); } catch (e) { rangeErr = e.name; }' + LineEnding +
        'if (rangeErr !== "RangeError" || remainingCalls() !== 1) throw new Error("expected RangeError on oversized state: " + rangeErr);' + LineEnding +
        'let batchOverflow = ""; try { decideBatch([{ state: "a", questions: [{ type: "choice", instructions: "Pick", options: ["a", "b"] }] }, { state: "b", questions: [{ type: "choice", instructions: "Pick", options: ["a", "b"] }] }]); } catch (e) { batchOverflow = e.name; }' + LineEnding +
        'if (batchOverflow !== "RangeError" || remainingCalls() !== 1) throw new Error("expected RangeError on batch budget overflow");' + LineEnding +
        'decide("final call", [{ id: "cat", type: "choice", instructions: "Pick", options: ["finance", "personal"] }]);' + LineEnding +
        'let exhausted = ""; try { decide("over limit", [{ id: "cat", type: "choice", instructions: "Pick", options: ["finance", "personal"] }]); } catch (e) { exhausted = e.name; }' + LineEnding +
        'if (exhausted !== "RangeError" || remainingCalls() !== 0) throw new Error("expected RangeError when exhausted");' + LineEnding +
        '"MODULE_OK";');
      Check(RunResult.Ok, 'Module run failed: ' + RunResult.ErrorMessage);
      Check(RunResult.ResultText = 'MODULE_OK',
        'Unexpected module result: ' + RunResult.ResultText);
    finally
      Engine.Free;
    end;
  finally
    Host.Free;
  end;

  // 2. Script mode with frozen global `takt`, Strict preset, and ResetCallCount.
  Limits := TTaktGocciaLimits.Strict;
  Limits.MaxCalls := 1;
  Host := TTaktGocciaHost.Create(DecisionEngine, Limits);
  try
    Engine := TGocciaEngine.Create;
    try
      Engine.Bare := True;
      Engine.SourceKind := gskScript;
      Engine.ResultForm := grfString;
      Check(Host.RegisterGlobal(Engine, Err), 'RegisterGlobal failed: ' + Err);

      RunResult := Engine.Run('rules-1.js',
        '"use strict";' + LineEnding +
        'if (!Object.isFrozen(takt)) throw new Error("takt global must be frozen");' + LineEnding +
        'let tamperErr = ""; try { takt.decide = () => null; } catch (e) { tamperErr = e.name; }' + LineEnding +
        'if (tamperErr !== "TypeError") throw new Error("expected TypeError mutating frozen takt: " + tamperErr);' + LineEnding +
        'let batchErr = ""; try { takt.decideBatch([{ state: "a", questions: [{ type: "choice", instructions: "Pick", options: ["a", "b"] }] }]); } catch (e) { batchErr = e.name; }' + LineEnding +
        'if (batchErr !== "RangeError") throw new Error("strict preset must disable decideBatch: " + batchErr);' + LineEnding +
        'const r = takt.decide("tax invoice", [{ id: "cat", type: "choice", instructions: "Pick", options: ["finance", "personal"] }]);' + LineEnding +
        'r.answers.cat.choice + ":" + String(takt.remainingCalls());');
      Check(RunResult.Ok, 'Script turn 1 failed: ' + RunResult.ErrorMessage);
      Check(RunResult.ResultText = 'finance:0',
        'Unexpected script turn 1 result: ' + RunResult.ResultText);

      Host.ResetCallCount;
      RunResult := Engine.Run('rules-2.js',
        'const r2 = takt.decide("tax invoice", [{ id: "cat", type: "choice", instructions: "Pick", options: ["finance", "personal"] }]);' + LineEnding +
        'r2.answers.cat.choice + ":" + String(takt.callsUsed());');
      Check(RunResult.Ok, 'Script turn 2 failed: ' + RunResult.ErrorMessage);
      Check(RunResult.ResultText = 'finance:1',
        'Unexpected script turn 2 result: ' + RunResult.ResultText);
    finally
      Engine.Free;
    end;
  finally
    Host.Free;
  end;

  WriteLn('GocciaScript reference integration PASS (host:takt module + frozen global)');
end;

procedure RunLiveLayaSmoke(const AModelPath: UTF8String);
var
  Model: ITaktModel;
  DecisionEngine: IDecisionEngine;
  Host: TTaktGocciaHost;
  Engine: TGocciaEngine;
  Err: UnicodeString;
  RunResult: TGocciaRunResult;
begin
  Model := TTaktLayaModel.CreateFromFile(AnsiString(AModelPath), tlbAuto);
  DecisionEngine := Model.CreateEngine;
  Host := TTaktGocciaHost.Create(DecisionEngine, TTaktGocciaLimits.Default);
  try
    Engine := TGocciaEngine.Create;
    try
      Engine.Bare := True;
      Engine.SourceKind := gskModule;
      Engine.ResultForm := grfString;
      Check(Host.RegisterModule(Engine, Err), 'RegisterModule failed: ' + Err);

      RunResult := Engine.Run('live-laya.mjs',
        'import { decide, modelInfo } from "host:takt";' + LineEnding +
        'const info = modelInfo();' + LineEnding +
        'const res = decide("Invoice #2026-0419. Total due: $1,420.00. Payment terms: Net 30. Vendor: Acme Cloud Ltd.", {' + LineEnding +
        '  category: {' + LineEnding +
        '    type: "choice",' + LineEnding +
        '    instructions: "Choose the folder for this document.",' + LineEnding +
        '    options: {' + LineEnding +
        '      finance: "invoices, receipts, bank statements, tax documents",' + LineEnding +
        '      personal: "family photos, personal notes, travel itineraries",' + LineEnding +
        '      work: "engineering specs, meeting notes, source code"' + LineEnding +
        '    }' + LineEnding +
        '  }' + LineEnding +
        '});' + LineEnding +
        'const ans = res.answers.category;' + LineEnding +
        'if (!res.ok || ans.choice !== "finance") throw new Error("unexpected live choice: " + ans.choice);' + LineEnding +
        'if (ans.probabilities.finance <= 0.8) throw new Error("unexpected low finance prob: " + String(ans.probabilities.finance));' + LineEnding +
        'info.backend + ":" + ans.choice + ":" + ans.probabilities.finance.toFixed(4);');
      Check(RunResult.Ok, 'Live Laya run failed: ' + RunResult.ErrorMessage);
      WriteLn('GocciaScript live Laya integration PASS (',
        UTF8Encode(RunResult.ResultText), ')');
    finally
      Engine.Free;
    end;
  finally
    Host.Free;
  end;
end;

var
  ModelPath: UTF8String;
  I: Integer;
begin
  ModelPath := '';
  I := 1;
  while I <= ParamCount do
  begin
    if (ParamStr(I) = '--model') and (I < ParamCount) then
    begin
      ModelPath := UTF8Encode(ParamStr(I + 1));
      Inc(I, 2);
    end
    else
    begin
      WriteLn(ErrOutput, 'Usage: goccia_integration_smoke [--model <path.gguf>]');
      Halt(2);
    end;
  end;

  RunReferenceSuite;
  if ModelPath <> '' then
    RunLiveLayaSmoke(ModelPath);
end.
