program Takt.CABI.Test;

{$I Takt.Shared.inc}

uses
  {$IFDEF UNIX}
  cthreads,
  pthreads,
  UnixType,
  {$ENDIF}
  fpjson,
  jsonparser,
  SysUtils,

  Takt.CABI,
  Takt.Engine,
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
    procedure TestHardwareFPUStatePreservedOnForeignThread;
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
  Expect<string>(string(TaktCABIVersion)).ToBe(TAKT_VERSION);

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

{$IFDEF UNIX}
type
  TForeignThreadResult = record
    OriginalState: TTaktFPUState;
    ExpectedState: TTaktFPUState;
    ObservedState: TTaktFPUState;
  end;
  PForeignThreadResult = ^TForeignThreadResult;

{$PUSH}
{$S-}
function ForeignPThreadEntry(AArg: Pointer): Pointer; cdecl;
var
  Output: PForeignThreadResult;
  OriginalState: TTaktFPUState;
  CustomState: TTaktFPUState;
  Model: PTaktModelHandle;
begin
  Output := PForeignThreadResult(AArg);
  OriginalState := TaktReadHardwareFPUState;
  Output^.OriginalState := OriginalState;
  {$IFDEF CPUAARCH64}
  // Set non-default rounding mode (bits 22-23) + flush-to-zero (bit 24) with
  // trap bits masked, matching a foreign host thread.
  CustomState := (OriginalState and not UInt64($9F00)) or UInt64($01C00000);
  {$ELSEIF defined(CPUX86_64)}
  // Set round-toward-zero (0x6000) + all MXCSR exceptions masked (0x1F80) while
  // keeping x87 control word masked (0x003F).
  CustomState :=
    UInt64((UInt32(OriginalState and $FFFFFFFF) and not UInt32($6000)) or
      UInt32($7F80)) or
    (UInt64(UInt16((OriginalState shr 32) and $FFFF) or UInt16($003F)) shl 32);
  {$ELSE}
  CustomState := OriginalState;
  {$ENDIF}
  TaktRestoreHardwareFPUState(CustomState);
  Output^.ExpectedState := TaktReadHardwareFPUState;

  // First C ABI call on this raw pthread triggers FPC HookThread/InitThread.
  Model := TaktCABIModelLoadReference;
  TaktCABIModelFree(Model);

  Output^.ObservedState := TaktReadHardwareFPUState;
  TaktRestoreHardwareFPUState(OriginalState);
  Result := nil;
end;
{$POP}
{$ENDIF}

procedure TCABISuite.TestHardwareFPUStatePreservedOnForeignThread;
var
  OriginalState: TTaktFPUState;
  MaskedState: TTaktFPUState;
  {$IFDEF UNIX}
  ThreadHandle: pthread_t;
  ThreadResult: TForeignThreadResult;
  CreateStatus: Integer;
  {$ENDIF}
begin
  OriginalState := TaktReadHardwareFPUState;
  try
    TTaktMetalContext.IsAvailable;
    Expect<Boolean>(TaktReadHardwareFPUState = OriginalState).ToBe(True);

    TaktEnterMaskedFPU;
    MaskedState := TaktReadHardwareFPUState;
    TTaktMetalContext.IsAvailable;
    Expect<Boolean>(TaktReadHardwareFPUState = MaskedState).ToBe(True);
  finally
    TaktRestoreHardwareFPUState(OriginalState);
  end;

  {$IFDEF UNIX}
  ThreadResult := Default(TForeignThreadResult);
  CreateStatus := pthread_create(@ThreadHandle, nil, @ForeignPThreadEntry,
    @ThreadResult);
  Expect<Integer>(CreateStatus).ToBe(0);
  Expect<Integer>(pthread_join(ThreadHandle, nil)).ToBe(0);
  {$IF defined(CPUAARCH64) or defined(CPUX86_64)}
  Expect<Boolean>(ThreadResult.ExpectedState <> ThreadResult.OriginalState)
    .ToBe(True);
  {$ENDIF}
  Expect<Boolean>(ThreadResult.ObservedState = ThreadResult.ExpectedState)
    .ToBe(True);
  {$ENDIF}
end;

procedure TCABISuite.SetupTests;
begin
  Test('C ABI exposes version, model info, and reference Decide lifecycle',
    TestVersionAndReferenceDecideLifecycle);
  Test('C ABI supports DecideBatch and safe Unload refusal',
    TestBatchDecideAndUnloadHandling);
  Test('C ABI validates NULL and invalid arguments via takt_last_error',
    TestNullAndInvalidArgumentsSetAndClearLastError);
  Test('Hardware FPU control state is preserved on raw foreign threads',
    TestHardwareFPUStatePreservedOnForeignThread);
end;

begin
  TestRunnerProgram.AddSuite(
    TCABISuite.Create('Takt.CABI: C ABI handle and JSON contract'));
  TestRunnerProgram.Run;
end.
