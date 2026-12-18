unit Takt.Laya;

{$I Takt.Shared.inc}

interface

uses
  Classes,
  SyncObjs,

  Takt.Engine,
  Takt.GGUF,
  Takt.Laya.Metal,
  Takt.Laya.Weights,
  Takt.Tokenizer;

type
  TTaktLayaBackend = (
    tlbAuto,
    tlbMetal,
    tlbCPU
  );

  TTaktLayaModel = class(TInterfacedObject, ITaktModel)
  private
    FConfig: TLayaConfig;
    FInfo: TTaktModelInfo;
    FTokenizer: TTaktBPETokenizer;
    FCPUWeights: TLayaCPUWeights;
    FCPUWeightsInterface: IInterface;
    FMetalWeights: TLayaMetalWeights;
    FMetalWeightsInterface: IInterface;
    FUseMetal: Boolean;
    FLoaded: Boolean;
    FStateLock: TCriticalSection;
    procedure InitializeFromGGUF(const AGGUF: TTaktGGUFFile;
      const ABackend: TTaktLayaBackend);
  public
    constructor CreateFromFile(const AFilePath: string;
      const ABackend: TTaktLayaBackend = tlbAuto;
      const AExpectedSHA256: UTF8String = '');
    constructor CreateFromStream(const AStream: TStream;
      const ABackend: TTaktLayaBackend = tlbAuto;
      const AOwnsStream: Boolean = False);
    destructor Destroy; override;

    function Info: TTaktModelInfo;
    function CreateEngine: IDecisionEngine;
    procedure Unload;
    function IsLoaded: Boolean;
  end;

function TaktLoadLayaModel(const AFilePath: string;
  const ABackend: TTaktLayaBackend = tlbAuto;
  const AExpectedSHA256: UTF8String = ''): ITaktModel;
function TaktLoadLayaEngine(const AFilePath: string;
  const ABackend: TTaktLayaBackend = tlbAuto;
  const AExpectedSHA256: UTF8String = ''): IDecisionEngine;

implementation

uses
  SysUtils,

  Takt.Laya.CPU,
  Takt.Laya.Prompt,
  Takt.Metal,
  Takt.ModelPaths;

type
  TTaktLayaEngine = class(TInterfacedObject, IDecisionEngine)
  private
    FModel: TTaktLayaModel;
    FModelInterface: ITaktModel;
    FCPUWeights: TLayaCPUWeights;
    FCPUWeightsInterface: IInterface;
    FMetalWorkspace: TLayaMetalWorkspace;
    FRunLock: TCriticalSection;
    function RunSingleQuestion(const AState: UTF8String;
      const AQuestion: TTaktQuestion; out AAnswer: TTaktAnswer;
      out ATokenCount: Integer; out AErrorMessage: UTF8String): Boolean;
  public
    constructor Create(const AModel: TTaktLayaModel);
    destructor Destroy; override;
    function ModelInfo: TTaktModelInfo;
    function Decide(const AState: UTF8String;
      const AQuestions: TTaktQuestionArray): TTaktDecisionResult;
    function DecideBatch(const AItems: TTaktBatchItemArray): TTaktBatchResult;
  end;

function TaktLoadLayaModel(const AFilePath: string;
  const ABackend: TTaktLayaBackend;
  const AExpectedSHA256: UTF8String): ITaktModel;
begin
  Result := TTaktLayaModel.CreateFromFile(AFilePath, ABackend, AExpectedSHA256);
end;

function TaktLoadLayaEngine(const AFilePath: string;
  const ABackend: TTaktLayaBackend;
  const AExpectedSHA256: UTF8String): IDecisionEngine;
var
  Model: ITaktModel;
begin
  Model := TaktLoadLayaModel(AFilePath, ABackend, AExpectedSHA256);
  Result := Model.CreateEngine;
end;

procedure TTaktLayaModel.InitializeFromGGUF(const AGGUF: TTaktGGUFFile;
  const ABackend: TTaktLayaBackend);
begin
  FConfig := TaktParseLayaConfig(AGGUF);
  FTokenizer := TTaktBPETokenizer.CreateFromGGUF(AGGUF);

  case ABackend of
    tlbMetal:
      FUseMetal := True;
    tlbCPU:
      FUseMetal := False;
    tlbAuto:
      FUseMetal := TTaktMetalContext.IsAvailable;
  end;

  if FUseMetal then
  begin
    FMetalWeights := TLayaMetalWeights.CreateFromGGUF(AGGUF, FConfig);
    FMetalWeightsInterface := FMetalWeights;
  end
  else
  begin
    FCPUWeights := TLayaCPUWeights.CreateFromGGUF(AGGUF, FConfig);
    FCPUWeightsInterface := FCPUWeights;
  end;

  FInfo := Default(TTaktModelInfo);
  FInfo.Name := FConfig.ModelName;
  FInfo.Architecture := FConfig.Architecture;
  if FUseMetal then
  begin
    FInfo.Backend := 'metal-mps';
    FInfo.ResidentBytes := FMetalWeights.ResidentBytes;
  end
  else
  begin
    FInfo.Backend := 'cpu-reference';
    FInfo.ResidentBytes := FCPUWeights.ResidentBytes;
  end;
  FInfo.ParameterCount := FConfig.ParameterCount;
  FInfo.LayerCount := FConfig.TotalLayerCount;
  FInfo.HiddenSize := FConfig.HiddenSize;
  FInfo.MaxSequenceLength := FConfig.MaxSequenceLength;
  FInfo.Quantization := FConfig.Quantization;
  FLoaded := True;
end;

constructor TTaktLayaModel.CreateFromFile(const AFilePath: string;
  const ABackend: TTaktLayaBackend; const AExpectedSHA256: UTF8String);
var
  ActualHash: UTF8String;
  GGUF: TTaktGGUFFile;
begin
  inherited Create;
  FStateLock := TCriticalSection.Create;
  if (AExpectedSHA256 <> '') and
    (not TaktVerifyFileSHA256(AFilePath, AExpectedSHA256, ActualHash)) then
    raise Exception.CreateFmt(
      'Model SHA-256 verification failed for "%s" (expected %s, got %s)',
      [AFilePath, string(AExpectedSHA256), string(ActualHash)]);

  GGUF := TTaktGGUFFile.CreateFromFile(AFilePath);
  try
    InitializeFromGGUF(GGUF, ABackend);
  finally
    GGUF.Free;
  end;
end;

constructor TTaktLayaModel.CreateFromStream(const AStream: TStream;
  const ABackend: TTaktLayaBackend; const AOwnsStream: Boolean);
var
  GGUF: TTaktGGUFFile;
begin
  inherited Create;
  FStateLock := TCriticalSection.Create;
  GGUF := TTaktGGUFFile.CreateFromStream(AStream, AOwnsStream);
  try
    InitializeFromGGUF(GGUF, ABackend);
  finally
    GGUF.Free;
  end;
end;

destructor TTaktLayaModel.Destroy;
begin
  Unload;
  FreeAndNil(FTokenizer);
  FStateLock.Free;
  inherited Destroy;
end;

function TTaktLayaModel.Info: TTaktModelInfo;
begin
  FStateLock.Acquire;
  try
    Result := FInfo;
  finally
    FStateLock.Release;
  end;
end;

function TTaktLayaModel.CreateEngine: IDecisionEngine;
begin
  FStateLock.Acquire;
  try
    if not FLoaded then
      raise Exception.Create('Cannot create engine from an unloaded model');
    Result := TTaktLayaEngine.Create(Self);
  finally
    FStateLock.Release;
  end;
end;

procedure TTaktLayaModel.Unload;
begin
  FStateLock.Acquire;
  try
    FLoaded := False;
    FMetalWeights := nil;
    FMetalWeightsInterface := nil;
    FCPUWeights := nil;
    FCPUWeightsInterface := nil;
    FInfo.ResidentBytes := 0;
  finally
    FStateLock.Release;
  end;
end;

function TTaktLayaModel.IsLoaded: Boolean;
begin
  FStateLock.Acquire;
  try
    Result := FLoaded;
  finally
    FStateLock.Release;
  end;
end;

constructor TTaktLayaEngine.Create(const AModel: TTaktLayaModel);
begin
  inherited Create;
  FModel := AModel;
  FModelInterface := AModel;
  FRunLock := TCriticalSection.Create;
  if AModel.FUseMetal then
    FMetalWorkspace := TLayaMetalWorkspace.Create(AModel.FMetalWeights)
  else
  begin
    FCPUWeights := AModel.FCPUWeights;
    FCPUWeightsInterface := AModel.FCPUWeightsInterface;
  end;
end;

destructor TTaktLayaEngine.Destroy;
begin
  FRunLock.Free;
  FMetalWorkspace.Free;
  FCPUWeights := nil;
  FCPUWeightsInterface := nil;
  FModelInterface := nil;
  inherited Destroy;
end;

function TTaktLayaEngine.ModelInfo: TTaktModelInfo;
begin
  Result := FModel.Info;
end;

function TTaktLayaEngine.RunSingleQuestion(const AState: UTF8String;
  const AQuestion: TTaktQuestion; out AAnswer: TTaktAnswer;
  out ATokenCount: Integer; out AErrorMessage: UTF8String): Boolean;
var
  Encoded: TLayaEncodedQuestion;
  Logits: TDoubleArray;
  Temperature: Double;
begin
  AAnswer := Default(TTaktAnswer);
  ATokenCount := 0;
  AErrorMessage := '';

  try
    if not TaktBuildLayaSequence(FModel.FTokenizer, AState, AQuestion, Encoded,
      AErrorMessage, FModel.FConfig.MaxHeadTokens,
      FModel.FConfig.MaxSequenceLength) then
      Exit(False);

    ATokenCount := Length(Encoded.Tokens);
    if FModel.FUseMetal then
      Logits := FMetalWorkspace.RunForward(Encoded)
    else
      Logits := TaktRunLayaCPUForward(FCPUWeights, Encoded);

    Temperature := TaktLayaTemperature(FModel.FConfig, AQuestion.Kind,
      Length(Encoded.MarkerPositions));
    // Laya-GGUF checkpoints do not include an act head; -1.0 omits act_probability.
    AAnswer := TaktBuildAnswer(AQuestion, Logits, Temperature, -1.0);
    Result := True;
  except
    on Error: Exception do
    begin
      AErrorMessage := UTF8String(Error.Message);
      Result := False;
    end;
  end;
end;

function TTaktLayaEngine.Decide(const AState: UTF8String;
  const AQuestions: TTaktQuestionArray): TTaktDecisionResult;
var
  ValidationError: UTF8String;
  StartTick: QWord;
  QuestionIndex: Integer;
  Answer: TTaktAnswer;
  Tokens: Integer;
  TotalTokens: Integer;
  RunError: UTF8String;
begin
  if not FModel.IsLoaded then
    Exit(TaktDecisionError(FModel.Info.Name, 'Model is unloaded'));
  if not TaktValidateQuestions(AQuestions, ValidationError) then
    Exit(TaktDecisionError(FModel.Info.Name, ValidationError));

  FRunLock.Acquire;
  try
    if not FModel.IsLoaded then
      Exit(TaktDecisionError(FModel.Info.Name, 'Model is unloaded'));

    StartTick := GetTickCount64;
    Result := Default(TTaktDecisionResult);
    Result.Ok := True;
    Result.ModelName := FModel.Info.Name;
    SetLength(Result.Answers, Length(AQuestions));
    TotalTokens := 0;

    for QuestionIndex := 0 to High(AQuestions) do
    begin
      if not RunSingleQuestion(AState, AQuestions[QuestionIndex], Answer,
        Tokens, RunError) then
        Exit(TaktDecisionError(FModel.Info.Name, RunError));
      Result.Answers[QuestionIndex] := Answer;
      Inc(TotalTokens, Tokens);
    end;

    Result.Usage.InputTokens := TotalTokens;
    Result.Usage.OutputTokens := 0;
    Result.Usage.LatencyMs := Double(GetTickCount64 - StartTick);
  finally
    FRunLock.Release;
  end;
end;

function TTaktLayaEngine.DecideBatch(
  const AItems: TTaktBatchItemArray): TTaktBatchResult;
var
  Order: array of Integer;
  I: Integer;
  J: Integer;
  KeyIndex: Integer;
  StartTick: QWord;
begin
  if not FModel.IsLoaded then
    Exit(TaktBatchError('Model is unloaded'));
  if Length(AItems) = 0 then
    Exit(TaktBatchError('At least one batch item is required'));

  // Sort descending by state byte length so GPU scratch buffers allocate once
  // for the longest prompt in the batch while preserving Result.Results order.
  SetLength(Order, Length(AItems));
  for I := 0 to High(AItems) do
    Order[I] := I;
  for I := 1 to High(Order) do
  begin
    KeyIndex := Order[I];
    J := I - 1;
    while (J >= 0) and
      (Length(AItems[Order[J]].State) < Length(AItems[KeyIndex].State)) do
    begin
      Order[J + 1] := Order[J];
      Dec(J);
    end;
    Order[J + 1] := KeyIndex;
  end;

  StartTick := GetTickCount64;
  Result := Default(TTaktBatchResult);
  Result.Ok := True;
  SetLength(Result.Results, Length(AItems));
  for I := 0 to High(Order) do
  begin
    KeyIndex := Order[I];
    Result.Results[KeyIndex] := Decide(AItems[KeyIndex].State,
      AItems[KeyIndex].Questions);
    if not Result.Results[KeyIndex].Ok then
    begin
      Result.Ok := False;
      if Result.ErrorMessage = '' then
        Result.ErrorMessage := Result.Results[KeyIndex].ErrorMessage;
    end;
  end;
  Result.TotalLatencyMs := Double(GetTickCount64 - StartTick);
end;

end.
