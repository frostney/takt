program sort_files_host;

{$mode delphiunicode}
{$H+}

uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  Classes,
  fpjson,
  jsonparser,
  SysUtils,

  Goccia.Embed,

  Takt.Engine,
  Takt.Goccia,
  Takt.Goccia.Budget,
  Takt.Laya,
  Takt.ModelPaths,
  Takt.Reference;

const
  DEFAULT_MODEL_FILENAME = 'Laya-Q8_0.gguf';
  DEFAULT_SCRIPT_NAME = 'sort_files.mjs';

type
  THostOptions = record
    ModelPath: UTF8String;
    ScriptPath: UTF8String;
    UseReference: Boolean;
    OutputJSON: Boolean;
  end;

procedure PrintUsage;
begin
  WriteLn('sort-files — run the GocciaScript + takt file-sorting example');
  WriteLn;
  WriteLn('usage:');
  WriteLn('  sort-files [--model <path.gguf>] [--reference] [--script <path.mjs>] [--json]');
end;

function ParseOptions(out AOptions: THostOptions;
  out AShowHelp: Boolean): Boolean;
var
  I: Integer;
  Argument: string;
begin
  AOptions := Default(THostOptions);
  AShowHelp := False;
  I := 1;
  while I <= ParamCount do
  begin
    Argument := ParamStr(I);
    if (Argument = '-h') or (Argument = '--help') then
    begin
      AShowHelp := True;
      Exit(True);
    end
    else if Argument = '--reference' then
    begin
      AOptions.UseReference := True;
      Inc(I);
    end
    else if Argument = '--json' then
    begin
      AOptions.OutputJSON := True;
      Inc(I);
    end
    else if (Argument = '--model') and (I < ParamCount) then
    begin
      AOptions.ModelPath := UTF8String(ParamStr(I + 1));
      Inc(I, 2);
    end
    else if (Argument = '--script') and (I < ParamCount) then
    begin
      AOptions.ScriptPath := UTF8String(ParamStr(I + 1));
      Inc(I, 2);
    end
    else
    begin
      WriteLn(ErrOutput, 'sort-files: unknown or incomplete argument "',
        Argument, '"');
      Exit(False);
    end;
  end;
  Result := True;
end;

function ResolveScriptPath(const AExplicitPath: UTF8String): string;
var
  ExecutableDirectory: string;
  Candidates: array[0..2] of string;
  I: Integer;
begin
  if Trim(string(AExplicitPath)) <> '' then
  begin
    if FileExists(string(AExplicitPath)) then
      Exit(ExpandFileName(string(AExplicitPath)));
    raise Exception.CreateFmt('script file not found: %s',
      [string(AExplicitPath)]);
  end;

  ExecutableDirectory := IncludeTrailingPathDelimiter(ExtractFileDir(
    ExpandFileName(ParamStr(0))));
  Candidates[0] := ExpandFileName(ExecutableDirectory + '..' +
    DirectorySeparator + 'examples' + DirectorySeparator + DEFAULT_SCRIPT_NAME);
  Candidates[1] := ExpandFileName('examples' + DirectorySeparator +
    DEFAULT_SCRIPT_NAME);
  Candidates[2] := ExpandFileName('packages' + DirectorySeparator + 'goccia' +
    DirectorySeparator + 'examples' + DirectorySeparator + DEFAULT_SCRIPT_NAME);

  for I := Low(Candidates) to High(Candidates) do
    if FileExists(Candidates[I]) then
      Exit(Candidates[I]);

  raise Exception.CreateFmt(
    'default script "%s" not found; pass --script <path.mjs>',
    [DEFAULT_SCRIPT_NAME]);
end;

function ReadUTF8File(const AFilePath: string): UnicodeString;
var
  Stream: TFileStream;
  RawBytes: UTF8String;
begin
  Stream := TFileStream.Create(AFilePath, fmOpenRead or fmShareDenyNone);
  try
    SetLength(RawBytes, Stream.Size);
    if Stream.Size > 0 then
      Stream.ReadBuffer(RawBytes[1], Stream.Size);
    Result := UTF8Decode(RawBytes);
  finally
    Stream.Free;
  end;
end;

function LoadModel(const AOptions: THostOptions): ITaktModel;
var
  ResolvedPath: AnsiString;
begin
  if AOptions.UseReference then
    Exit(TTaktReferenceModel.Create);

  if not TaktResolveModelPath(AnsiString(AOptions.ModelPath),
    AnsiString(DEFAULT_MODEL_FILENAME), ResolvedPath) then
  begin
    if AOptions.ModelPath <> '' then
      raise Exception.CreateFmt('model file not found: %s',
        [string(AOptions.ModelPath)]);
    raise Exception.Create(
      'no model file found; pass --model <path.gguf>, --reference, or run "takt fetch"');
  end;

  Result := TaktLoadLayaModel(ResolvedPath, tlbAuto);
end;

procedure WriteUTF8Line(const AText: UTF8String);
var
  Line: RawByteString;
  Offset: SizeInt;
  Remaining: SizeInt;
  Written: SizeInt;
begin
  Line := RawByteString(AText) + RawByteString(LineEnding);
  Offset := 1;
  Remaining := Length(Line);
  while Remaining > 0 do
  begin
    Written := FileWrite(StdOutputHandle, Line[Offset], Remaining);
    if Written <= 0 then
      raise EInOutError.Create('failed to write UTF-8 output to stdout');
    Inc(Offset, Written);
    Dec(Remaining, Written);
  end;
end;

procedure PrintHumanSummary(const AJSONText: UTF8String);
var
  RootData: TJSONData;
  RootObject: TJSONObject;
  ModelObject: TJSONObject;
  ResultsArray: TJSONArray;
  Item: TJSONObject;
  Probabilities: TJSONObject;
  I: Integer;
  TopChoice: AnsiString;
  TopProbability: Double;
begin
  RootData := GetJSON(AnsiString(AJSONText));
  try
    RootObject := RootData as TJSONObject;
    ModelObject := RootObject.Objects['model'];
    ResultsArray := RootObject.Arrays['results'];

    WriteLn(Format('model: %s (%s)  budget: %d/%d calls', [
      UnicodeString(ModelObject.Get('name', AnsiString(''))),
      UnicodeString(ModelObject.Get('backend', AnsiString(''))),
      RootObject.Get('callsUsed', 0),
      RootObject.Get('maxCalls', 0)
    ]));
    WriteLn;

    for I := 0 to ResultsArray.Count - 1 do
    begin
      Item := ResultsArray.Objects[I];
      Probabilities := Item.Objects['probabilities'];
      TopChoice := Item.Get('topChoice', AnsiString(''));
      TopProbability := Probabilities.Get(TopChoice, 0.0) * 100.0;
      WriteLn(Format(
        '  %-20s  %-4s -> %-8s  (top %-8s %4.1f%%, conf %.2f, %.0f ms)', [
        UnicodeString(Item.Get('name', AnsiString(''))),
        UnicodeString(Item.Get('action', AnsiString(''))),
        UnicodeString(Item.Get('destination', AnsiString(''))),
        UnicodeString(TopChoice),
        TopProbability,
        Item.Get('confidence', 0.0),
        Item.Get('latencyMs', 0.0)
      ]));
    end;
  finally
    RootData.Free;
  end;
end;

function RunExample(const AOptions: THostOptions): Integer;
var
  ScriptPath: string;
  ScriptSource: UnicodeString;
  Model: ITaktModel;
  DecisionEngine: IDecisionEngine;
  Host: TTaktGocciaHost;
  Engine: TGocciaEngine;
  ErrorMessage: UnicodeString;
  RunResult: TGocciaRunResult;
  JSONPayload: UTF8String;
begin
  ScriptPath := ResolveScriptPath(AOptions.ScriptPath);
  ScriptSource := ReadUTF8File(ScriptPath);

  Model := LoadModel(AOptions);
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

      RunResult := Engine.Run(UTF8Decode(UTF8String(ExtractFileName(ScriptPath))),
        ScriptSource);
      if not RunResult.Ok then
      begin
        WriteLn(ErrOutput, 'sort-files: script failed: ',
          UTF8Encode(RunResult.ErrorMessage));
        Exit(1);
      end;

      JSONPayload := UTF8Encode(RunResult.ResultText);
      if AOptions.OutputJSON then
        WriteUTF8Line(JSONPayload)
      else
        PrintHumanSummary(JSONPayload);
      Result := 0;
    finally
      Engine.Free;
    end;
  finally
    Host.Free;
  end;
end;

var
  Options: THostOptions;
  ShowHelp: Boolean;
begin
  if not ParseOptions(Options, ShowHelp) then
  begin
    PrintUsage;
    Halt(2);
  end;
  if ShowHelp then
  begin
    PrintUsage;
    Halt(0);
  end;

  try
    Halt(RunExample(Options));
  except
    on Error: Exception do
    begin
      WriteLn(ErrOutput, 'sort-files: ', Error.Message);
      Halt(1);
    end;
  end;
end.
