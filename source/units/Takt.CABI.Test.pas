program Takt.CABI.Test;

{$I Takt.Shared.inc}

uses
  SysUtils,

  fpjson,
  jsonparser,
  Takt.CABI,
  Takt.FPU,
  Takt.Metal,
  TestingPascalLibrary;

type
  TCABISuite = class(TTestSuite)
  public
    procedure SetupTests; override;
    procedure TestVersionAndReferenceDecideLifecycle;
    procedure TestBatchDecideAndUnloadHandling;
    procedure TestNullAndInvalidArgumentsSetAndClearLastError;
    procedure TestHardwareFPUStatePreservedAcrossCalls;
  end;

function TakeAndFreeCString(const AText: PAnsiChar): string;
begin
  if AText = nil then
    Exit('');
  Result := string(UTF8String(AText));
  TaktCABIFreeString(AText);
end;

function ParseJSONObject(const AText: string): TJSONObject;
var
  Parsed: TJSONData;
begin
  Parsed := GetJSON(AText);
  if (Parsed = nil) or not (Parsed is TJSONObject) then
  begin
    Parsed.Free;
    raise Exception.Create('Expected JSON object response');
  end;
  Result := TJSONObject(Parsed);
end;

procedure TCABISuite.TestVersionAndReferenceDecideLifecycle;
var
  Model: PTaktModelHandle;
  Engine: PTaktEngineHandle;
  InfoObject: TJSONObject;
  ResponseObject: TJSONObject;
  BucketObject: TJSONObject;
  Probabilities: TJSONObject;
  FinanceProbability: Double;
  CodeProbability: Double;
  Request: UTF8String;
begin
  Expect<Boolean>(Length(string(TaktCABIVersion)) >= 5).ToBe(True);

  Model := TaktCABIModelLoadReference;
  Expect<Boolean>(Model <> nil).ToBe(True);
  Expect<string>(string(TaktCABILastError)).ToBe('');
  Expect<Integer>(TaktCABIModelIsLoaded(Model)).ToBe(1);

  InfoObject := ParseJSONObject(TakeAndFreeCString(TaktCABIModelInfoJSON(Model)));
  try
    Expect<string>(InfoObject.Get('architecture', '')).ToBe('reference');
  finally
    InfoObject.Free;
  end;

  Engine := TaktCABIEngineCreate(Model);
  Expect<Boolean>(Engine <> nil).ToBe(True);

  // Freeing the model handle before the engine must remain memory-safe.
  TaktCABIModelFree(Model);

  Request :=
    '{"state":"Quarterly tax invoice EUR 420.00","questions":{"bucket":' +
    '{"type":"choice","instructions":"Pick folder","criteria":' +
    '{"finance":"Invoices and tax receipts","code":"Source code"}}}}';
  ResponseObject := ParseJSONObject(TakeAndFreeCString(
    TaktCABIEngineDecideJSON(Engine, PAnsiChar(Request))));
  try
    Expect<Boolean>(ResponseObject.Get('ok', False)).ToBe(True);
    Expect<string>(string(TaktCABILastError)).ToBe('');
    BucketObject := ResponseObject.Objects['answers'].Objects['bucket'];
    Expect<string>(BucketObject.Get('choice', '')).ToBe('finance');
    Probabilities := BucketObject.Objects['probabilities'];
    FinanceProbability := Probabilities.Get('finance', -1.0);
    CodeProbability := Probabilities.Get('code', -1.0);
    Expect<Boolean>((FinanceProbability >= 0.0) and
      (FinanceProbability <= 1.0)).ToBe(True);
    Expect<Boolean>((CodeProbability >= 0.0) and
      (CodeProbability <= 1.0)).ToBe(True);
    Expect<Boolean>(FinanceProbability > CodeProbability).ToBe(True);
    Expect<Boolean>(
      Abs(FinanceProbability + CodeProbability - 1.0) < 1e-6).ToBe(True);
  finally
    ResponseObject.Free;
  end;

  TaktCABIEngineFree(Engine);
end;

procedure TCABISuite.TestBatchDecideAndUnloadHandling;
var
  Model: PTaktModelHandle;
  Engine: PTaktEngineHandle;
  BatchRequest: UTF8String;
  BatchObject: TJSONObject;
  ResultsArray: TJSONArray;
  AfterUnloadObject: TJSONObject;
  SingleRequest: UTF8String;
begin
  Model := TaktCABIModelLoadReference;
  Engine := TaktCABIEngineCreate(Model);

  BatchRequest :=
    '{"items":[' +
    '{"state":"invoice receipt","questions":{"q":{"type":"noul","instructions":"financial?"}}},' +
    '{"state":"source unit","questions":{"q":{"type":"noul","instructions":"financial?"}}}' +
    ']}';
  BatchObject := ParseJSONObject(TakeAndFreeCString(
    TaktCABIEngineDecideBatchJSON(Engine, PAnsiChar(BatchRequest))));
  try
    Expect<Boolean>(BatchObject.Get('ok', False)).ToBe(True);
    ResultsArray := BatchObject.Arrays['results'];
    Expect<Integer>(ResultsArray.Count).ToBe(2);
    Expect<Boolean>(ResultsArray.Objects[0].Get('ok', False)).ToBe(True);
    Expect<Boolean>(ResultsArray.Objects[1].Get('ok', False)).ToBe(True);
  finally
    BatchObject.Free;
  end;

  TaktCABIModelUnload(Model);
  Expect<Integer>(TaktCABIModelIsLoaded(Model)).ToBe(0);
  Expect<Boolean>(TaktCABIEngineCreate(Model) = nil).ToBe(True);
  Expect<Boolean>(Length(string(TaktCABILastError)) > 0).ToBe(True);

  SingleRequest :=
    '{"state":"test","questions":{"q":{"type":"noul","instructions":"ok?"}}}';
  AfterUnloadObject := ParseJSONObject(TakeAndFreeCString(
    TaktCABIEngineDecideJSON(Engine, PAnsiChar(SingleRequest))));
  try
    Expect<Boolean>(AfterUnloadObject.Get('ok', True)).ToBe(False);
    Expect<Boolean>(Pos('unloaded', LowerCase(string(TaktCABILastError))) > 0)
      .ToBe(True);
  finally
    AfterUnloadObject.Free;
  end;

  TaktCABIEngineFree(Engine);
  TaktCABIModelFree(Model);
end;

procedure TCABISuite.TestNullAndInvalidArgumentsSetAndClearLastError;
var
  Model: PTaktModelHandle;
  Engine: PTaktEngineHandle;
  InvalidQuestionObject: TJSONObject;
  SingleOptionRequest: UTF8String;
begin
  Expect<Boolean>(
    TaktCABIModelLoadFile(nil, TAKT_CABI_BACKEND_AUTO, nil) = nil).ToBe(True);
  Expect<Boolean>(Pos('path', string(TaktCABILastError)) > 0).ToBe(True);

  Expect<Boolean>(
    TaktCABIModelLoadFile('/nonexistent.gguf', 99, nil) = nil).ToBe(True);
  Expect<Boolean>(Pos('Invalid backend', string(TaktCABILastError)) > 0)
    .ToBe(True);

  Expect<Boolean>(TaktCABIModelInfoJSON(nil) = nil).ToBe(True);
  Expect<Boolean>(Pos('NULL', string(TaktCABILastError)) > 0).ToBe(True);

  Expect<Integer>(TaktCABIModelIsLoaded(nil)).ToBe(0);
  Expect<Boolean>(Pos('NULL', string(TaktCABILastError)) > 0).ToBe(True);

  Expect<Boolean>(TaktCABIEngineCreate(nil) = nil).ToBe(True);
  Expect<Boolean>(Pos('NULL', string(TaktCABILastError)) > 0).ToBe(True);

  Expect<Boolean>(TaktCABIEngineDecideJSON(nil, '{}') = nil).ToBe(True);
  Expect<Boolean>(Pos('NULL', string(TaktCABILastError)) > 0).ToBe(True);

  // Subsequent successful call must clear takt_last_error back to "".
  Model := TaktCABIModelLoadReference;
  Expect<Boolean>(Model <> nil).ToBe(True);
  Expect<string>(string(TaktCABILastError)).ToBe('');

  Engine := TaktCABIEngineCreate(Model);
  Expect<Boolean>(
    TaktCABIEngineDecideJSON(Engine, '{not valid json') = nil).ToBe(True);
  Expect<Boolean>(Length(string(TaktCABILastError)) > 0).ToBe(True);

  // Non-NULL {"ok":false} response (choice question with < 2 options) must also
  // populate takt_last_error.
  SingleOptionRequest :=
    '{"state":"test","questions":{"bucket":{"type":"choice",' +
    '"instructions":"Pick","criteria":{"only_one":"Only one option"}}}}';
  InvalidQuestionObject := ParseJSONObject(TakeAndFreeCString(
    TaktCABIEngineDecideJSON(Engine, PAnsiChar(SingleOptionRequest))));
  try
    Expect<Boolean>(InvalidQuestionObject.Get('ok', True)).ToBe(False);
    Expect<Boolean>(Length(string(TaktCABILastError)) > 0).ToBe(True);
  finally
    InvalidQuestionObject.Free;
  end;

  Expect<Boolean>(
    TaktCABIEngineDecideBatchJSON(Engine, nil) = nil).ToBe(True);
  Expect<Boolean>(Pos('NULL', string(TaktCABILastError)) > 0).ToBe(True);

  // NULL-safe free and unload calls must not crash.
  TaktCABIFreeString(nil);
  TaktCABIModelUnload(nil);
  TaktCABIModelFree(nil);
  TaktCABIEngineFree(nil);

  TaktCABIEngineFree(Engine);
  TaktCABIModelFree(Model);
end;

procedure TCABISuite.TestHardwareFPUStatePreservedAcrossCalls;
var
  OriginalState: TTaktFPUState;
  MaskedState: TTaktFPUState;
  Model: PTaktModelHandle;
begin
  OriginalState := TaktReadHardwareFPUState;
  try
    // Verify FPU state is preserved across Metal availability check and C ABI
    // calls both with current state and with traps masked (simulating a C/Python
    // host).
    TTaktMetalContext.IsAvailable;
    Expect<Boolean>(TaktReadHardwareFPUState = OriginalState).ToBe(True);

    TaktEnterMaskedFPU;
    MaskedState := TaktReadHardwareFPUState;
    TTaktMetalContext.IsAvailable;
    Expect<Boolean>(TaktReadHardwareFPUState = MaskedState).ToBe(True);

    Model := TaktCABIModelLoadReference;
    Expect<Boolean>(TaktReadHardwareFPUState = MaskedState).ToBe(True);
    TaktCABIModelFree(Model);
    Expect<Boolean>(TaktReadHardwareFPUState = MaskedState).ToBe(True);
  finally
    TaktRestoreHardwareFPUState(OriginalState);
  end;
end;

procedure TCABISuite.SetupTests;
begin
  Test('C ABI exposes version, model info, and reference Decide lifecycle',
    TestVersionAndReferenceDecideLifecycle);
  Test('C ABI supports DecideBatch and safe Unload refusal',
    TestBatchDecideAndUnloadHandling);
  Test('C ABI validates NULL and invalid arguments via takt_last_error',
    TestNullAndInvalidArgumentsSetAndClearLastError);
  Test('Hardware FPU control state is preserved across Metal and C ABI calls',
    TestHardwareFPUStatePreservedAcrossCalls);
end;

begin
  TestRunnerProgram.AddSuite(
    TCABISuite.Create('Takt.CABI: C ABI handle and JSON contract'));
  TestRunnerProgram.Run;
end.
