program takt;

{$I ../units/Takt.Shared.inc}

uses
  Process,
  SysUtils,

  Takt.Engine,
  Takt.JSON,
  Takt.Laya,
  Takt.ModelPaths,
  Takt.Reference;

const
  TAKT_VERSION = '0.1.0';
  LAYA_DEFAULT_FILENAME = 'Laya-Q8_0.gguf';
  LAYA_DEFAULT_URL =
    'https://huggingface.co/ggml-org/Laya-GGUF/resolve/main/Laya-Q8_0.gguf';

procedure PrintUsage;
begin
  WriteLn('takt ', TAKT_VERSION, ' — embeddable decision engine CLI');
  WriteLn;
  WriteLn('usage:');
  WriteLn('  takt --version');
  WriteLn('  takt info [--model <path>] [--backend auto|metal|cpu] [--reference]');
  WriteLn('  takt decide --stdin [--model <path>] [--backend auto|metal|cpu] [--reference]');
  WriteLn('  takt bench [--model <path>] [--backend auto|metal|cpu] [--runs <n>]');
  WriteLn('  takt verify <file> [--sha256 <hex>]');
  WriteLn('  takt fetch [--output <path>] [--url <url>]');
end;

function ReadAllStdIn: UTF8String;
var
  Line: string;
  Buffer: string;
begin
  Buffer := '';
  while not EOF do
  begin
    ReadLn(Line);
    if Buffer <> '' then
      Buffer := Buffer + LineEnding;
    Buffer := Buffer + Line;
  end;
  Result := UTF8String(Buffer);
end;

function ParseBackendFlag(const AValue: string): TTaktLayaBackend;
var
  Lower: string;
begin
  Lower := LowerCase(Trim(AValue));
  if Lower = 'metal' then
    Exit(tlbMetal);
  if Lower = 'cpu' then
    Exit(tlbCPU);
  Result := tlbAuto;
end;

function HasFlag(const AFlag: string): Boolean;
var
  I: Integer;
begin
  for I := 2 to ParamCount do
    if ParamStr(I) = AFlag then
      Exit(True);
  Result := False;
end;

function GetFlagValue(const AFlag: string;
  const ADefault: string = ''): string;
var
  I: Integer;
begin
  for I := 2 to ParamCount - 1 do
    if ParamStr(I) = AFlag then
      Exit(ParamStr(I + 1));
  Result := ADefault;
end;

function LoadRequestedModel: ITaktModel;
var
  ExplicitPath: string;
  ResolvedPath: string;
  Backend: TTaktLayaBackend;
  ExpectedHash: UTF8String;
begin
  if HasFlag('--reference') then
    Exit(TTaktReferenceModel.Create);

  ExplicitPath := GetFlagValue('--model');
  Backend := ParseBackendFlag(GetFlagValue('--backend', 'auto'));
  ExpectedHash := UTF8String(GetFlagValue('--sha256'));

  if not TaktResolveModelPath(ExplicitPath, LAYA_DEFAULT_FILENAME,
    ResolvedPath) then
  begin
    if ExplicitPath <> '' then
      raise Exception.CreateFmt('Model file not found: %s', [ExplicitPath]);
    Exit(TTaktReferenceModel.Create);
  end;

  Result := TaktLoadLayaModel(ResolvedPath, Backend, ExpectedHash);
end;

function RunInfo: Integer;
var
  Model: ITaktModel;
begin
  try
    Model := LoadRequestedModel;
    WriteLn(string(TaktModelInfoToJSON(Model.Info)));
    Result := 0;
  except
    on Error: Exception do
    begin
      WriteLn(StdErr, 'takt info: ', Error.Message);
      Result := 1;
    end;
  end;
end;

function RunVerify: Integer;
var
  FilePath: string;
  ExpectedHash: UTF8String;
  ActualHash: UTF8String;
begin
  if ParamCount < 2 then
  begin
    WriteLn(StdErr, 'takt verify: missing file path');
    Exit(2);
  end;
  FilePath := ParamStr(2);
  ExpectedHash := UTF8String(GetFlagValue('--sha256'));
  if not FileExists(FilePath) then
  begin
    WriteLn(StdErr, 'takt verify: file not found: ', FilePath);
    Exit(1);
  end;

  if TaktVerifyFileSHA256(FilePath, ExpectedHash, ActualHash) then
  begin
    WriteLn(string(ActualHash), '  ', FilePath);
    Exit(0);
  end;

  WriteLn(StdErr, 'takt verify: SHA-256 mismatch');
  WriteLn(StdErr, '  expected: ', string(ExpectedHash));
  WriteLn(StdErr, '  actual:   ', string(ActualHash));
  Exit(1);
end;

function RunDecide: Integer;
var
  RequestJSON: UTF8String;
  State: UTF8String;
  Questions: TTaktQuestionArray;
  ParseError: UTF8String;
  Model: ITaktModel;
  Engine: IDecisionEngine;
  DecisionResult: TTaktDecisionResult;
begin
  RequestJSON := ReadAllStdIn;
  if not TaktParseDecideRequestJSON(RequestJSON, State, Questions,
    ParseError) then
  begin
    WriteLn(StdErr, 'takt decide: ', string(ParseError));
    Exit(2);
  end;

  try
    Model := LoadRequestedModel;
    Engine := Model.CreateEngine;
    DecisionResult := Engine.Decide(State, Questions);
    WriteLn(string(TaktDecisionResultToJSON(DecisionResult)));
    if DecisionResult.Ok then
      Result := 0
    else
      Result := 1;
  except
    on Error: Exception do
    begin
      WriteLn(StdErr, 'takt decide: ', Error.Message);
      Result := 1;
    end;
  end;
end;

function RunBench: Integer;
var
  Model: ITaktModel;
  Engine: IDecisionEngine;
  Questions: TTaktQuestionArray;
  Decision: TTaktDecisionResult;
  Runs: Integer;
  I: Integer;
  StartTick: QWord;
  ElapsedMs: Double;
begin
  Runs := StrToIntDef(GetFlagValue('--runs', '10'), 10);
  if Runs < 1 then
    Runs := 1;

  try
    StartTick := GetTickCount64;
    Model := LoadRequestedModel;
    Engine := Model.CreateEngine;
    WriteLn(Format('loaded %s (%s, %s, %.1f MiB) in %d ms', [
      string(Model.Info.Name),
      string(Model.Info.Backend),
      string(Model.Info.Quantization),
      Model.Info.ResidentBytes / (1024.0 * 1024.0),
      GetTickCount64 - StartTick
    ]));

    SetLength(Questions, 1);
    Questions[0] := TaktCreateChoiceQuestion('bucket', 'Pick the best folder', [
      TaktCreateOption('finance', 'Invoices, bank statements, and tax receipts'),
      TaktCreateOption('medical', 'Clinical scans, prescriptions, and lab reports'),
      TaktCreateOption('code', 'Source code archives and developer screenshots')
    ]);

    // Warmup run
    Decision := Engine.Decide(
      '{"file":"invoice_2026_04.pdf","text":"Tax Invoice #4421 Total EUR 420.00"}',
      Questions);
    if not Decision.Ok then
    begin
      WriteLn(StdErr, 'takt bench: ', string(Decision.ErrorMessage));
      Exit(1);
    end;

    StartTick := GetTickCount64;
    for I := 1 to Runs do
      Decision := Engine.Decide(
        '{"file":"invoice_2026_04.pdf","text":"Tax Invoice #4421 Total EUR 420.00"}',
        Questions);
    ElapsedMs := Double(GetTickCount64 - StartTick);

    WriteLn(Format('runs=%d tokens=%d choice=%s confidence=%.4f avg=%.2f ms/q', [
      Runs,
      Decision.Usage.InputTokens,
      string(Decision.Answers[0].ChoiceKey),
      Decision.Answers[0].Confidence,
      ElapsedMs / Runs
    ]));
    Result := 0;
  except
    on Error: Exception do
    begin
      WriteLn(StdErr, 'takt bench: ', Error.Message);
      Result := 1;
    end;
  end;
end;

function RunFetch: Integer;
var
  TargetPath: string;
  PartPath: string;
  Url: string;
  OutputText: string;
begin
  TargetPath := GetFlagValue('--output');
  if TargetPath = '' then
    TargetPath := IncludeTrailingPathDelimiter(TaktDefaultCacheDirectory) +
      LAYA_DEFAULT_FILENAME;
  Url := GetFlagValue('--url', LAYA_DEFAULT_URL);

  ForceDirectories(ExtractFileDir(ExpandFileName(TargetPath)));
  PartPath := TargetPath + '.part';
  WriteLn('fetching ', Url, ' -> ', TargetPath);
  if not RunCommand('curl', ['-fSL', '-C', '-', '-o', PartPath, Url],
    OutputText) then
  begin
    WriteLn(StdErr, 'takt fetch: curl failed: ', OutputText);
    Exit(1);
  end;
  if FileExists(TargetPath) then
    DeleteFile(TargetPath);
  if not RenameFile(PartPath, TargetPath) then
  begin
    WriteLn(StdErr, 'takt fetch: failed to move downloaded file into place');
    Exit(1);
  end;
  WriteLn('saved ', TargetPath);
  Result := 0;
end;

var
  Command: string;
begin
  if ParamCount = 0 then
  begin
    PrintUsage;
    Halt(0);
  end;

  Command := ParamStr(1);
  if (Command = '--version') or (Command = '-v') or (Command = 'version') then
  begin
    WriteLn('takt ', TAKT_VERSION);
    Halt(0);
  end;
  if (Command = '--help') or (Command = '-h') or (Command = 'help') then
  begin
    PrintUsage;
    Halt(0);
  end;
  if Command = 'info' then
    Halt(RunInfo);
  if Command = 'verify' then
    Halt(RunVerify);
  if Command = 'decide' then
    Halt(RunDecide);
  if Command = 'bench' then
    Halt(RunBench);
  if Command = 'fetch' then
    Halt(RunFetch);

  WriteLn(StdErr, 'takt: unknown command "', Command, '"');
  PrintUsage;
  Halt(2);
end.
