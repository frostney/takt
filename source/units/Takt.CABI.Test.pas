program Takt.CABI.Test;

{$I Takt.Shared.inc}

uses
  SysUtils,

  Takt.CABI,
  TestingPascalLibrary;

type
  TCABISuite = class(TTestSuite)
  public
    procedure SetupTests; override;
    procedure TestVersionAndReferenceDecideLifecycle;
    procedure TestBatchDecideAndUnloadHandling;
    procedure TestNullAndInvalidArgumentsSetLastError;
  end;

function TakeAndFreeCString(const AText: PAnsiChar): string;
begin
  if AText = nil then
    Exit('');
  Result := string(UTF8String(AText));
  TaktCABIFreeString(AText);
end;

procedure TCABISuite.TestVersionAndReferenceDecideLifecycle;
var
  Model: PTaktModelHandle;
  Engine: PTaktEngineHandle;
  InfoText: string;
  ResponseText: string;
  Request: UTF8String;
begin
  Expect<string>(string(TaktCABIVersion)).ToBe('0.1.0');

  Model := TaktCABIModelLoadReference;
  Expect<Boolean>(Model <> nil).ToBe(True);
  Expect<Integer>(TaktCABIModelIsLoaded(Model)).ToBe(1);

  InfoText := TakeAndFreeCString(TaktCABIModelInfoJSON(Model));
  Expect<Boolean>(Pos('"reference"', InfoText) > 0).ToBe(True);

  Engine := TaktCABIEngineCreate(Model);
  Expect<Boolean>(Engine <> nil).ToBe(True);

  // Freeing the model handle before the engine must remain memory-safe.
  TaktCABIModelFree(Model);

  Request :=
    '{"state":"Quarterly tax invoice EUR 420.00","questions":{"bucket":' +
    '{"type":"choice","instructions":"Pick folder","criteria":' +
    '{"finance":"Invoices and tax receipts","code":"Source code"}}}}';
  ResponseText := TakeAndFreeCString(
    TaktCABIEngineDecideJSON(Engine, PAnsiChar(Request)));
  Expect<Boolean>(Pos('"ok" : true', ResponseText) > 0).ToBe(True);
  Expect<Boolean>(Pos('"finance"', ResponseText) > 0).ToBe(True);

  TaktCABIEngineFree(Engine);
end;

procedure TCABISuite.TestBatchDecideAndUnloadHandling;
var
  Model: PTaktModelHandle;
  Engine: PTaktEngineHandle;
  BatchRequest: UTF8String;
  BatchResponse: string;
  AfterUnloadResponse: string;
  SingleRequest: UTF8String;
begin
  Model := TaktCABIModelLoadReference;
  Engine := TaktCABIEngineCreate(Model);

  BatchRequest :=
    '{"items":[' +
    '{"state":"invoice receipt","questions":{"q":{"type":"noul","instructions":"financial?"}}},' +
    '{"state":"source unit","questions":{"q":{"type":"noul","instructions":"financial?"}}}' +
    ']}';
  BatchResponse := TakeAndFreeCString(
    TaktCABIEngineDecideBatchJSON(Engine, PAnsiChar(BatchRequest)));
  Expect<Boolean>(Pos('"ok" : true', BatchResponse) > 0).ToBe(True);

  TaktCABIModelUnload(Model);
  Expect<Integer>(TaktCABIModelIsLoaded(Model)).ToBe(0);
  Expect<Boolean>(TaktCABIEngineCreate(Model) = nil).ToBe(True);
  Expect<Boolean>(Length(string(TaktCABILastError)) > 0).ToBe(True);

  SingleRequest :=
    '{"state":"test","questions":{"q":{"type":"noul","instructions":"ok?"}}}';
  AfterUnloadResponse := TakeAndFreeCString(
    TaktCABIEngineDecideJSON(Engine, PAnsiChar(SingleRequest)));
  Expect<Boolean>(Pos('"ok" : false', AfterUnloadResponse) > 0).ToBe(True);

  TaktCABIEngineFree(Engine);
  TaktCABIModelFree(Model);
end;

procedure TCABISuite.TestNullAndInvalidArgumentsSetLastError;
var
  Model: PTaktModelHandle;
  Engine: PTaktEngineHandle;
begin
  Expect<Boolean>(
    TaktCABIModelLoadFile(nil, TAKT_CABI_BACKEND_AUTO, nil) = nil).ToBe(True);
  Expect<Boolean>(Pos('path', string(TaktCABILastError)) > 0).ToBe(True);

  Expect<Boolean>(
    TaktCABIModelLoadFile('/nonexistent.gguf', 99, nil) = nil).ToBe(True);
  Expect<Boolean>(Pos('Invalid backend', string(TaktCABILastError)) > 0).ToBe(True);

  Expect<Boolean>(TaktCABIModelInfoJSON(nil) = nil).ToBe(True);
  Expect<Integer>(TaktCABIModelIsLoaded(nil)).ToBe(0);
  Expect<Boolean>(TaktCABIEngineCreate(nil) = nil).ToBe(True);
  Expect<Boolean>(TaktCABIEngineDecideJSON(nil, '{}') = nil).ToBe(True);

  Model := TaktCABIModelLoadReference;
  Engine := TaktCABIEngineCreate(Model);
  Expect<Boolean>(
    TaktCABIEngineDecideJSON(Engine, '{not valid json') = nil).ToBe(True);
  Expect<Boolean>(Length(string(TaktCABILastError)) > 0).ToBe(True);
  Expect<Boolean>(
    TaktCABIEngineDecideBatchJSON(Engine, nil) = nil).ToBe(True);
  Expect<Boolean>(Length(string(TaktCABILastError)) > 0).ToBe(True);

  // NULL-safe free and unload calls must not crash.
  TaktCABIFreeString(nil);
  TaktCABIModelUnload(nil);
  TaktCABIModelFree(nil);
  TaktCABIEngineFree(nil);

  TaktCABIEngineFree(Engine);
  TaktCABIModelFree(Model);
end;

procedure TCABISuite.SetupTests;
begin
  Test('C ABI exposes version, model info, and reference Decide lifecycle',
    TestVersionAndReferenceDecideLifecycle);
  Test('C ABI supports DecideBatch and safe Unload refusal',
    TestBatchDecideAndUnloadHandling);
  Test('C ABI validates NULL and invalid arguments via takt_last_error',
    TestNullAndInvalidArgumentsSetLastError);
end;

begin
  TestRunnerProgram.AddSuite(
    TCABISuite.Create('Takt.CABI: C ABI handle and JSON contract'));
  TestRunnerProgram.Run;
end.
