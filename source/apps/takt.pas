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
  LAYA_DEFAULT_SHA256 =
    'ac6a51fd7a7907bc9dd61e85f7e6b989f57a635e2232a8f0345f5c51ca6cb3ea';

type
  EUsageError = class(Exception);

procedure PrintUsage;
begin
  WriteLn('takt ', TAKT_VERSION, ' — embeddable decision engine CLI');
  WriteLn;
  WriteLn('usage:');
  WriteLn('  takt --version');
  WriteLn('  takt info [--model <path>] [--sha256 <hex>] [--backend auto|metal|cpu] [--reference]');
  WriteLn('  takt decide --stdin [--model <path>] [--sha256 <hex>] [--backend auto|metal|cpu] [--reference]');
  WriteLn('  takt bench [--model <path>] [--sha256 <hex>] [--backend auto|metal|cpu] [--runs <n>] [--reference]');
  WriteLn('  takt verify <file> [--sha256 <hex>]');
  WriteLn('  takt fetch [--output <path>] [--url <https-url>] [--sha256 <hex>]');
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
  if (Lower = '') or (Lower = 'auto') then
    Exit(tlbAuto);
  if Lower = 'metal' then
    Exit(tlbMetal);
  if Lower = 'cpu' then
    Exit(tlbCPU);
  raise EUsageError.CreateFmt(
    'invalid --backend "%s" (expected auto, metal, or cpu)', [AValue]);
end;

function StringInArray(const AValue: string;
  const AAllowed: array of string): Boolean;
var
  I: Integer;
begin
  for I := Low(AAllowed) to High(AAllowed) do
    if AAllowed[I] = AValue then
      Exit(True);
  Result := False;
end;

procedure ValidateCommandArguments(
  const ABooleanFlags, AValueFlags: array of string;
  const AMaxPositionals: Integer; out AFirstPositional: string);
var
  I: Integer;
  Argument: string;
  NextValue: string;
  PositionalCount: Integer;
begin
  AFirstPositional := '';
  PositionalCount := 0;
  I := 2;
  while I <= ParamCount do
  begin
    Argument := ParamStr(I);
    if StringInArray(Argument, ABooleanFlags) then
      Inc(I)
    else if StringInArray(Argument, AValueFlags) then
    begin
      if I >= ParamCount then
        raise EUsageError.CreateFmt('missing value for %s', [Argument]);
      NextValue := ParamStr(I + 1);
      if Copy(NextValue, 1, 2) = '--' then
        raise EUsageError.CreateFmt('missing value for %s (got flag %s)',
          [Argument, NextValue]);
      Inc(I, 2);
    end
    else if Copy(Argument, 1, 1) = '-' then
      raise EUsageError.CreateFmt('unknown flag "%s"', [Argument])
    else
    begin
      Inc(PositionalCount);
      if PositionalCount > AMaxPositionals then
        raise EUsageError.CreateFmt('unexpected argument "%s"', [Argument]);
      if PositionalCount = 1 then
        AFirstPositional := Argument;
      Inc(I);
    end;
  end;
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
  for I := 2 to ParamCount do
    if ParamStr(I) = AFlag then
    begin
      if I >= ParamCount then
        raise EUsageError.CreateFmt('missing value for %s', [AFlag]);
      Exit(ParamStr(I + 1));
    end;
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
      raise Exception.CreateFmt('model file not found: %s', [ExplicitPath]);
    raise Exception.Create(
      'no model file found; pass --model <path>, --reference, or run "takt fetch"');
  end;

  Result := TaktLoadLayaModel(ResolvedPath, Backend, ExpectedHash);
end;

function RunInfo: Integer;
var
  UnusedPositional: string;
  Model: ITaktModel;
begin
  try
    ValidateCommandArguments(['--reference'],
      ['--model', '--backend', '--sha256'], 0, UnusedPositional);
    Model := LoadRequestedModel;
    WriteLn(string(TaktModelInfoToJSON(Model.Info)));
    Result := 0;
  except
    on Error: EUsageError do
    begin
      WriteLn(StdErr, 'takt info: ', Error.Message);
      Result := 2;
    end;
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
  try
    ValidateCommandArguments([], ['--sha256'], 1, FilePath);
    if FilePath = '' then
      raise EUsageError.Create('missing file path');
    ExpectedHash := UTF8String(GetFlagValue('--sha256'));
  except
    on Error: EUsageError do
    begin
      WriteLn(StdErr, 'takt verify: ', Error.Message);
      Exit(2);
    end;
  end;

  if not FileExists(FilePath) then
  begin
    WriteLn(StdErr, 'takt verify: file not found: ', FilePath);
    Exit(1);
  end;

  try
    if TaktVerifyFileSHA256(FilePath, ExpectedHash, ActualHash) then
    begin
      WriteLn(string(ActualHash), '  ', FilePath);
      Exit(0);
    end;

    WriteLn(StdErr, 'takt verify: SHA-256 mismatch');
    WriteLn(StdErr, '  expected: ', string(ExpectedHash));
    WriteLn(StdErr, '  actual:   ', string(ActualHash));
    Exit(1);
  except
    on Error: Exception do
    begin
      WriteLn(StdErr, 'takt verify: ', Error.Message);
      Exit(1);
    end;
  end;
end;

function RunDecide: Integer;
var
  UnusedPositional: string;
  RequestJSON: UTF8String;
  State: UTF8String;
  Questions: TTaktQuestionArray;
  ParseError: UTF8String;
  Model: ITaktModel;
  Engine: IDecisionEngine;
  DecisionResult: TTaktDecisionResult;
begin
  try
    ValidateCommandArguments(['--stdin', '--reference'],
      ['--model', '--backend', '--sha256'], 0, UnusedPositional);
    if not HasFlag('--stdin') then
      raise EUsageError.Create('missing required --stdin flag');
    Model := LoadRequestedModel;
  except
    on Error: EUsageError do
    begin
      WriteLn(StdErr, 'takt decide: ', Error.Message);
      Exit(2);
    end;
    on Error: Exception do
    begin
      WriteLn(StdErr, 'takt decide: ', Error.Message);
      Exit(1);
    end;
  end;

  RequestJSON := ReadAllStdIn;
  if not TaktParseDecideRequestJSON(RequestJSON, State, Questions,
    ParseError) then
  begin
    WriteLn(StdErr, 'takt decide: ', string(ParseError));
    Exit(2);
  end;

  try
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
  UnusedPositional: string;
  Model: ITaktModel;
  Engine: IDecisionEngine;
  Questions: TTaktQuestionArray;
  Decision: TTaktDecisionResult;
  RunsText: string;
  Runs: Integer;
  I: Integer;
  StartTick: QWord;
  ElapsedMilliseconds: Double;
begin
  try
    ValidateCommandArguments(['--reference'],
      ['--model', '--backend', '--sha256', '--runs'], 0, UnusedPositional);
    RunsText := GetFlagValue('--runs', '10');
    if (not TryStrToInt(RunsText, Runs)) or (Runs < 1) then
      raise EUsageError.CreateFmt(
        'invalid --runs "%s" (expected positive integer)', [RunsText]);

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
    begin
      Decision := Engine.Decide(
        '{"file":"invoice_2026_04.pdf","text":"Tax Invoice #4421 Total EUR 420.00"}',
        Questions);
      if not Decision.Ok then
      begin
        WriteLn(StdErr, 'takt bench: run ', I, ' failed: ',
          string(Decision.ErrorMessage));
        Exit(1);
      end;
    end;
    ElapsedMilliseconds := Double(GetTickCount64 - StartTick);

    WriteLn(Format('runs=%d tokens=%d choice=%s confidence=%.4f avg=%.2f ms/q', [
      Runs,
      Decision.Usage.InputTokens,
      string(Decision.Answers[0].ChoiceKey),
      Decision.Answers[0].Confidence,
      ElapsedMilliseconds / Runs
    ]));
    Result := 0;
  except
    on Error: EUsageError do
    begin
      WriteLn(StdErr, 'takt bench: ', Error.Message);
      Result := 2;
    end;
    on Error: Exception do
    begin
      WriteLn(StdErr, 'takt bench: ', Error.Message);
      Result := 1;
    end;
  end;
end;

function RunFetch: Integer;
var
  UnusedPositional: string;
  TargetPath: string;
  PartPath: string;
  URL: string;
  ExpectedHash: UTF8String;
  ActualHash: UTF8String;
  CurlPath: string;
  OutputText: string;
  CommandSucceeded: Boolean;
begin
  try
    ValidateCommandArguments([], ['--output', '--url', '--sha256'], 0,
      UnusedPositional);
    TargetPath := GetFlagValue('--output');
    if TargetPath = '' then
      TargetPath := IncludeTrailingPathDelimiter(TaktDefaultCacheDirectory) +
        LAYA_DEFAULT_FILENAME;
    URL := GetFlagValue('--url', LAYA_DEFAULT_URL);
    ExpectedHash := UTF8String(GetFlagValue('--sha256'));
    if (ExpectedHash = '') and (URL = LAYA_DEFAULT_URL) then
      ExpectedHash := LAYA_DEFAULT_SHA256;
    if ExpectedHash = '' then
      raise EUsageError.Create(
        '--sha256 is required when fetching a custom --url');
  except
    on Error: EUsageError do
    begin
      WriteLn(StdErr, 'takt fetch: ', Error.Message);
      Exit(2);
    end;
  end;

  CurlPath := ExeSearch('curl', GetEnvironmentVariable('PATH'));
  if CurlPath = '' then
  begin
    WriteLn(StdErr, 'takt fetch: curl executable not found on PATH');
    Exit(1);
  end;

  PartPath := TargetPath + '.part';
  try
    ForceDirectories(ExtractFileDir(ExpandFileName(TargetPath)));
    if FileExists(PartPath) then
      DeleteFile(PartPath);

    WriteLn('fetching ', URL, ' -> ', TargetPath);
    CommandSucceeded := RunCommand(CurlPath, [
      '-fsSL',
      '--proto', '=https',
      '--proto-redir', '=https',
      '-o', PartPath,
      '--',
      URL
    ], OutputText, [poStderrToOutPut]);

    if not CommandSucceeded then
    begin
      if FileExists(PartPath) then
        DeleteFile(PartPath);
      if Trim(OutputText) = '' then
        OutputText := 'non-zero exit status from curl';
      WriteLn(StdErr, 'takt fetch: curl failed: ', Trim(OutputText));
      Exit(1);
    end;

    if not TaktVerifyFileSHA256(PartPath, ExpectedHash, ActualHash) then
    begin
      DeleteFile(PartPath);
      WriteLn(StdErr, 'takt fetch: SHA-256 verification failed');
      WriteLn(StdErr, '  expected: ', string(ExpectedHash));
      WriteLn(StdErr, '  actual:   ', string(ActualHash));
      Exit(1);
    end;

    if not RenameFile(PartPath, TargetPath) then
    begin
      DeleteFile(PartPath);
      WriteLn(StdErr, 'takt fetch: failed to move verified file into place');
      Exit(1);
    end;
    WriteLn('saved ', TargetPath, ' (sha256 ', string(ActualHash), ')');
    Result := 0;
  except
    on Error: Exception do
    begin
      if FileExists(PartPath) then
        DeleteFile(PartPath);
      WriteLn(StdErr, 'takt fetch: ', Error.Message);
      Exit(1);
    end;
  end;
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
