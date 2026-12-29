program sort_files_host;

{$mode delphiunicode}
{$H+}

uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  Classes,
  fpjson,
  SysUtils,

  Goccia.Core,
  Goccia.Embed,
  Goccia.EngineFault,
  Goccia.ObjModel,
  Goccia.VM,

  Takt.Engine,
  Takt.Goccia,
  Takt.Goccia.Budget,
  Takt.Goccia.Marshaling,
  Takt.Laya,
  Takt.ModelPaths,
  Takt.Reference;

const
  DEFAULT_MODEL_FILENAME = 'Laya-Q8_0.gguf';
  DEFAULT_SCRIPT_NAME = 'sort_files.mjs';
  FILES_MODULE_SPECIFIER = 'host:files';
  MAX_ACTION_TEXT_BYTES = 8192;
  MAX_FOLDER_NAME_BYTES = 128;
  MAX_PLANNED_ACTIONS = 64;

type
  THostOptions = record
    ModelPath: UTF8String;
    ScriptPath: UTF8String;
    UseReference: Boolean;
    OutputJSON: Boolean;
  end;

  TPlannedAction = record
    Name: UTF8String;
    Preview: UTF8String;
    Action: UTF8String;
    Destination: UTF8String;
    HasDecision: Boolean;
    Answer: TTaktAnswer;
    Usage: TTaktUsage;
  end;
  TPlannedActionArray = array of TPlannedAction;

  TRecordingDecisionEngine = class(TInterfacedObject, IDecisionEngine)
  private
    FInner: IDecisionEngine;
    FLastState: UTF8String;
    FLastResult: TTaktDecisionResult;
    FHasLastResult: Boolean;
  public
    constructor Create(const AInner: IDecisionEngine);
    function ModelInfo: TTaktModelInfo;
    function Decide(const AState: UTF8String;
      const AQuestions: TTaktQuestionArray): TTaktDecisionResult;
    function DecideBatch(const AItems: TTaktBatchItemArray): TTaktBatchResult;
    function TryTakeLastDecision(const AState: UTF8String;
      out AAnswer: TTaktAnswer; out AUsage: TTaktUsage): Boolean;
  end;

  TFilesHost = class
  private
    FRecorder: TRecordingDecisionEngine;
    FRecorderInterface: IDecisionEngine;
    FEntries: TPlannedActionArray;
    function BuildNativeModule(var AExportList: TValue): Boolean;
  public
    constructor Create(const ARecorder: TRecordingDecisionEngine);
    destructor Destroy; override;
    function RegisterModule(const AEngine: TGocciaEngine;
      out AError: UnicodeString): Boolean;
    function TryRecordAction(const AFileText, AAction,
      ADestination: UTF8String): Boolean;
    property Entries: TPlannedActionArray read FEntries;
  end;

var
  ActiveFilesHost: TFilesHost = nil;

procedure SplitFileEntry(const AFileText: UTF8String;
  out AName, APreview: UTF8String);
var
  WideText: UnicodeString;
  BreakIndex: SizeInt;
begin
  WideText := TaktUTF8ToUnicode(AFileText);
  BreakIndex := Pos(UnicodeString(#10), WideText);
  if BreakIndex > 0 then
  begin
    AName := TaktUnicodeToUTF8(Trim(Copy(WideText, 1, BreakIndex - 1)));
    APreview := TaktUnicodeToUTF8(Trim(Copy(WideText, BreakIndex + 1,
      Length(WideText))));
  end
  else
  begin
    AName := TaktUnicodeToUTF8(Trim(WideText));
    APreview := '';
  end;
end;

constructor TRecordingDecisionEngine.Create(const AInner: IDecisionEngine);
begin
  inherited Create;
  FInner := AInner;
  FHasLastResult := False;
end;

function TRecordingDecisionEngine.ModelInfo: TTaktModelInfo;
begin
  Result := FInner.ModelInfo;
end;

function TRecordingDecisionEngine.Decide(const AState: UTF8String;
  const AQuestions: TTaktQuestionArray): TTaktDecisionResult;
begin
  Result := FInner.Decide(AState, AQuestions);
  FLastState := AState;
  FLastResult := Result;
  FHasLastResult := Result.Ok and (Length(Result.Answers) > 0);
end;

function TRecordingDecisionEngine.DecideBatch(
  const AItems: TTaktBatchItemArray): TTaktBatchResult;
begin
  Result := FInner.DecideBatch(AItems);
  FHasLastResult := False;
end;

function TRecordingDecisionEngine.TryTakeLastDecision(const AState: UTF8String;
  out AAnswer: TTaktAnswer; out AUsage: TTaktUsage): Boolean;
begin
  AAnswer := Default(TTaktAnswer);
  AUsage := Default(TTaktUsage);
  if (not FHasLastResult) or (FLastState <> AState) then
    Exit(False);
  AAnswer := FLastResult.Answers[0];
  AUsage := FLastResult.Usage;
  FHasLastResult := False;
  Result := True;
end;

function HandleHostActionException(const AException: Exception): Boolean;
begin
  if IsEngineFault(AException) then
    raise AException;
  Result := ThrowError('Error',
    TaktUTF8ToUnicode(UTF8String(AException.Message)));
end;

function NativeMoveFile(AArgs: PValue; AArgc: Integer;
  var ARes: TValue): Boolean;
var
  FileText: UTF8String;
  FolderName: UTF8String;
begin
  try
    if ActiveFilesHost = nil then
      Exit(ThrowTypeError('files host is no longer attached'));
    if AArgc < 2 then
      Exit(ThrowTypeError('move requires (file, folder)'));
    if not TaktRequireStringValue(AArgs[1], 'file', MAX_ACTION_TEXT_BYTES,
      FileText) then
      Exit(False);
    if not TaktRequireStringValue(AArgs[2], 'folder', MAX_FOLDER_NAME_BYTES,
      FolderName) then
      Exit(False);
    if Trim(string(FolderName)) = '' then
      Exit(ThrowTypeError('folder must not be empty'));

    if not ActiveFilesHost.TryRecordAction(FileText, 'move', FolderName) then
      Exit(ThrowError('RangeError', 'Recorded action limit exceeded'));
    ARes := VUndefined;
    Result := True;
  except
    on Error: Exception do
      Result := HandleHostActionException(Error);
  end;
end;

function NativeHoldFile(AArgs: PValue; AArgc: Integer;
  var ARes: TValue): Boolean;
var
  FileText: UTF8String;
begin
  try
    if ActiveFilesHost = nil then
      Exit(ThrowTypeError('files host is no longer attached'));
    if AArgc < 1 then
      Exit(ThrowTypeError('hold requires (file)'));
    if not TaktRequireStringValue(AArgs[1], 'file', MAX_ACTION_TEXT_BYTES,
      FileText) then
      Exit(False);

    if not ActiveFilesHost.TryRecordAction(FileText, 'hold', 'review') then
      Exit(ThrowError('RangeError', 'Recorded action limit exceeded'));
    ARes := VUndefined;
    Result := True;
  except
    on Error: Exception do
      Result := HandleHostActionException(Error);
  end;
end;

function PushFrozenFunctionExport(const AListSlot: Integer;
  const AName: UnicodeString; const ACallback: TNativeFn;
  const AArity: Integer): Boolean;
var
  Base: Integer;
  FunctionSlot: Integer;
  FrozenOk: Boolean;
begin
  Base := TempTop;
  try
    FunctionSlot := TempTop;
    PushRoot(NewNativeFunctionData(ACallback, AName, AArity, 0));
    if not SetIntegrityLevel(RootAt(FunctionSlot), True, FrozenOk) then
      Exit(False);
    if not FrozenOk then
      Exit(False);
    PushRoot(StrFromUnicode(AName));
    ArrayPush(ObjOf(RootAt(AListSlot)), RootAt(Base + 1));
    ArrayPush(ObjOf(RootAt(AListSlot)), RootAt(FunctionSlot));
    Result := True;
  finally
    PopRoots(TempTop - Base);
  end;
end;

constructor TFilesHost.Create(const ARecorder: TRecordingDecisionEngine);
begin
  inherited Create;
  FRecorder := ARecorder;
  FRecorderInterface := ARecorder;
  FEntries := nil;
end;

destructor TFilesHost.Destroy;
begin
  FRecorder := nil;
  FRecorderInterface := nil;
  inherited Destroy;
end;

function TFilesHost.BuildNativeModule(var AExportList: TValue): Boolean;
var
  Base: Integer;
  ListSlot: Integer;
begin
  Base := TempTop;
  try
    try
      ListSlot := TempTop;
      PushRoot(MkPtr(NewArray(0, 4)));
      if not PushFrozenFunctionExport(ListSlot, 'move', @NativeMoveFile, 2) then
        Exit(False);
      if not PushFrozenFunctionExport(ListSlot, 'hold', @NativeHoldFile, 1) then
        Exit(False);
      AExportList := RootAt(ListSlot);
      Result := True;
    except
      on Error: Exception do
        Result := HandleHostActionException(Error);
    end;
  finally
    PopRoots(TempTop - Base);
  end;
end;

function TFilesHost.RegisterModule(const AEngine: TGocciaEngine;
  out AError: UnicodeString): Boolean;
begin
  AError := '';
  Result := AEngine.DefineNativeModule(FILES_MODULE_SPECIFIER,
    BuildNativeModule, AError);
end;

function TFilesHost.TryRecordAction(const AFileText, AAction,
  ADestination: UTF8String): Boolean;
var
  EntryIndex: Integer;
begin
  if Length(FEntries) >= MAX_PLANNED_ACTIONS then
    Exit(False);
  EntryIndex := Length(FEntries);
  SetLength(FEntries, EntryIndex + 1);
  FEntries[EntryIndex] := Default(TPlannedAction);
  SplitFileEntry(AFileText, FEntries[EntryIndex].Name,
    FEntries[EntryIndex].Preview);
  FEntries[EntryIndex].Action := AAction;
  FEntries[EntryIndex].Destination := ADestination;
  FEntries[EntryIndex].HasDecision :=
    FRecorder.TryTakeLastDecision(AFileText, FEntries[EntryIndex].Answer,
      FEntries[EntryIndex].Usage);
  Result := True;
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

function FindTopProbability(const AAnswer: TTaktAnswer): Double;
var
  I: Integer;
begin
  Result := 0.0;
  for I := 0 to High(AAnswer.Probabilities) do
    if AAnswer.Probabilities[I].Key = AAnswer.ChoiceKey then
      Exit(AAnswer.Probabilities[I].Probability);
end;

function BuildResultJSON(const AModelInfo: TTaktModelInfo;
  const ACallsUsed, AMaxCalls: Integer;
  const AEntries: TPlannedActionArray): UTF8String;
var
  RootObject: TJSONObject;
  ModelObject: TJSONObject;
  ResultsArray: TJSONArray;
  ItemObject: TJSONObject;
  ProbabilitiesObject: TJSONObject;
  I: Integer;
  J: Integer;
begin
  RootObject := TJSONObject.Create;
  try
    ModelObject := TJSONObject.Create;
    ModelObject.Add('name', AnsiString(AModelInfo.Name));
    ModelObject.Add('architecture', AnsiString(AModelInfo.Architecture));
    ModelObject.Add('backend', AnsiString(AModelInfo.Backend));
    ModelObject.Add('parameterCount', AModelInfo.ParameterCount);
    ModelObject.Add('layerCount', AModelInfo.LayerCount);
    ModelObject.Add('hiddenSize', AModelInfo.HiddenSize);
    ModelObject.Add('maxSequenceLength', AModelInfo.MaxSequenceLength);
    ModelObject.Add('quantization', AnsiString(AModelInfo.Quantization));
    ModelObject.Add('residentBytes', AModelInfo.ResidentBytes);
    RootObject.Add('model', ModelObject);
    RootObject.Add('callsUsed', ACallsUsed);
    RootObject.Add('maxCalls', AMaxCalls);

    ResultsArray := TJSONArray.Create;
    for I := 0 to High(AEntries) do
    begin
      ItemObject := TJSONObject.Create;
      ItemObject.Add('name', AnsiString(AEntries[I].Name));
      ItemObject.Add('preview', AnsiString(AEntries[I].Preview));
      ItemObject.Add('action', AnsiString(AEntries[I].Action));
      ItemObject.Add('destination', AnsiString(AEntries[I].Destination));
      ProbabilitiesObject := TJSONObject.Create;
      if AEntries[I].HasDecision then
      begin
        ItemObject.Add('topChoice', AnsiString(AEntries[I].Answer.ChoiceKey));
        ItemObject.Add('confidence', AEntries[I].Answer.Confidence);
        for J := 0 to High(AEntries[I].Answer.Probabilities) do
          ProbabilitiesObject.Add(
            AnsiString(AEntries[I].Answer.Probabilities[J].Key),
            AEntries[I].Answer.Probabilities[J].Probability);
        ItemObject.Add('probabilities', ProbabilitiesObject);
        ItemObject.Add('latencyMs', AEntries[I].Usage.LatencyMs);
        ItemObject.Add('inputTokens', AEntries[I].Usage.InputTokens);
      end
      else
      begin
        ItemObject.Add('topChoice', AnsiString(''));
        ItemObject.Add('confidence', 0.0);
        ItemObject.Add('probabilities', ProbabilitiesObject);
        ItemObject.Add('latencyMs', 0.0);
        ItemObject.Add('inputTokens', 0);
      end;
      ResultsArray.Add(ItemObject);
    end;
    RootObject.Add('results', ResultsArray);
    Result := UTF8String(RootObject.AsJSON);
  finally
    RootObject.Free;
  end;
end;

procedure PrintHumanSummary(const AModelInfo: TTaktModelInfo;
  const ACallsUsed, AMaxCalls: Integer; const AEntries: TPlannedActionArray);
var
  I: Integer;
  TopChoice: UTF8String;
  TopProbability: Double;
begin
  WriteLn(Format('model: %s (%s)  budget: %d/%d calls', [
    TaktUTF8ToUnicode(AModelInfo.Name),
    TaktUTF8ToUnicode(AModelInfo.Backend),
    ACallsUsed,
    AMaxCalls
  ]));
  WriteLn;

  for I := 0 to High(AEntries) do
  begin
    if AEntries[I].HasDecision then
    begin
      TopChoice := AEntries[I].Answer.ChoiceKey;
      TopProbability := FindTopProbability(AEntries[I].Answer) * 100.0;
      WriteLn(Format(
        '  %-20s  %-4s -> %-8s  (top %-8s %4.1f%%, conf %.2f, %.0f ms)', [
        TaktUTF8ToUnicode(AEntries[I].Name),
        TaktUTF8ToUnicode(AEntries[I].Action),
        TaktUTF8ToUnicode(AEntries[I].Destination),
        TaktUTF8ToUnicode(TopChoice),
        TopProbability,
        AEntries[I].Answer.Confidence,
        AEntries[I].Usage.LatencyMs
      ]));
    end
    else
      WriteLn(Format('  %-20s  %-4s -> %-8s', [
        TaktUTF8ToUnicode(AEntries[I].Name),
        TaktUTF8ToUnicode(AEntries[I].Action),
        TaktUTF8ToUnicode(AEntries[I].Destination)
      ]));
  end;
end;

function RunExample(const AOptions: THostOptions): Integer;
var
  ScriptPath: string;
  ScriptSource: UnicodeString;
  Model: ITaktModel;
  Recorder: TRecordingDecisionEngine;
  RecordedEngine: IDecisionEngine;
  TaktHost: TTaktGocciaHost;
  FilesHost: TFilesHost;
  Engine: TGocciaEngine;
  ErrorMessage: UnicodeString;
  RunResult: TGocciaRunResult;
begin
  ScriptPath := ResolveScriptPath(AOptions.ScriptPath);
  ScriptSource := ReadUTF8File(ScriptPath);

  Model := LoadModel(AOptions);
  Recorder := TRecordingDecisionEngine.Create(Model.CreateEngine);
  RecordedEngine := Recorder;
  TaktHost := TTaktGocciaHost.Create(RecordedEngine, TTaktGocciaLimits.Strict);
  FilesHost := TFilesHost.Create(Recorder);
  try
    Engine := TGocciaEngine.Create;
    try
      Engine.Bare := True;
      Engine.SourceKind := gskModule;
      Engine.ResultForm := grfString;
      if not TaktHost.RegisterModule(Engine, ErrorMessage) then
        raise Exception.Create(UTF8Encode(ErrorMessage));
      if not FilesHost.RegisterModule(Engine, ErrorMessage) then
        raise Exception.Create(UTF8Encode(ErrorMessage));

      ActiveFilesHost := FilesHost;
      try
        RunResult := Engine.Run(
          UTF8Decode(UTF8String(ExtractFileName(ScriptPath))), ScriptSource);
      finally
        ActiveFilesHost := nil;
      end;
      if not RunResult.Ok then
      begin
        WriteLn(ErrOutput, 'sort-files: script failed: ',
          UTF8Encode(RunResult.ErrorMessage));
        Exit(1);
      end;

      if AOptions.OutputJSON then
        WriteUTF8Line(BuildResultJSON(Model.Info, TaktHost.Budget.CallsUsed,
          TaktHost.Budget.Limits.MaxCalls, FilesHost.Entries))
      else
        PrintHumanSummary(Model.Info, TaktHost.Budget.CallsUsed,
          TaktHost.Budget.Limits.MaxCalls, FilesHost.Entries);
      Result := 0;
    finally
      Engine.Free;
    end;
  finally
    FilesHost.Free;
    TaktHost.Free;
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
