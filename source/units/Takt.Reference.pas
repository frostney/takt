unit Takt.Reference;

{$I Takt.Shared.inc}

interface

uses
  Takt.Engine;

type
  TTaktReferenceModel = class(TInterfacedObject, ITaktModel)
  private
    FInfo: TTaktModelInfo;
    FLoaded: Boolean;
    FTemperature: Double;
  public
    constructor Create(const AName: UTF8String = 'takt-reference';
      const ATemperature: Double = 1.0);
    function Info: TTaktModelInfo;
    function CreateEngine: IDecisionEngine;
    procedure Unload;
    function IsLoaded: Boolean;
  end;

  TTaktReferenceEngine = class(TInterfacedObject, IDecisionEngine)
  private
    FModel: ITaktModel;
    FTemperature: Double;
    function ScoreOption(const AStateLower: string;
      const AOption: TTaktOption): Double;
  public
    constructor Create(const AModel: ITaktModel; const ATemperature: Double);
    function ModelInfo: TTaktModelInfo;
    function Decide(const AState: UTF8String;
      const AQuestions: TTaktQuestionArray): TTaktDecisionResult;
    function DecideBatch(const AItems: TTaktBatchItemArray): TTaktBatchResult;
  end;

implementation

uses
  StrUtils,
  SysUtils;

function ExtractWords(const AText: string): TStringArray;
var
  I: Integer;
  StartIndex: Integer;
  Count: Integer;
  Ch: Char;
begin
  SetLength(Result, 0);
  Count := 0;
  StartIndex := 0;
  for I := 1 to Length(AText) do
  begin
    Ch := AText[I];
    if CharInSet(Ch, ['a'..'z', '0'..'9', '_']) then
    begin
      if StartIndex = 0 then
        StartIndex := I;
    end
    else if StartIndex > 0 then
    begin
      if I - StartIndex >= 2 then
      begin
        SetLength(Result, Count + 1);
        Result[Count] := Copy(AText, StartIndex, I - StartIndex);
        Inc(Count);
      end;
      StartIndex := 0;
    end;
  end;
  if (StartIndex > 0) and (Length(AText) - StartIndex + 1 >= 2) then
  begin
    SetLength(Result, Count + 1);
    Result[Count] := Copy(AText, StartIndex, Length(AText) - StartIndex + 1);
  end;
end;

constructor TTaktReferenceModel.Create(const AName: UTF8String;
  const ATemperature: Double);
begin
  inherited Create;
  FInfo := Default(TTaktModelInfo);
  FInfo.Name := AName;
  FInfo.Architecture := 'reference';
  FInfo.Backend := 'cpu-reference';
  FInfo.ParameterCount := 0;
  FInfo.LayerCount := 0;
  FInfo.HiddenSize := 0;
  FInfo.MaxSequenceLength := 8192;
  FInfo.Quantization := 'F32';
  FInfo.ResidentBytes := 0;
  FLoaded := True;
  FTemperature := TaktClampTemperature(ATemperature);
end;

function TTaktReferenceModel.Info: TTaktModelInfo;
begin
  Result := FInfo;
end;

function TTaktReferenceModel.CreateEngine: IDecisionEngine;
begin
  if not FLoaded then
    raise Exception.Create('Cannot create engine from an unloaded model');
  Result := TTaktReferenceEngine.Create(Self, FTemperature);
end;

procedure TTaktReferenceModel.Unload;
begin
  FLoaded := False;
end;

function TTaktReferenceModel.IsLoaded: Boolean;
begin
  Result := FLoaded;
end;

constructor TTaktReferenceEngine.Create(const AModel: ITaktModel;
  const ATemperature: Double);
begin
  inherited Create;
  FModel := AModel;
  FTemperature := TaktClampTemperature(ATemperature);
end;

function TTaktReferenceEngine.ModelInfo: TTaktModelInfo;
begin
  Result := FModel.Info;
end;

function TTaktReferenceEngine.ScoreOption(const AStateLower: string;
  const AOption: TTaktOption): Double;
var
  QueryText: string;
  Words: TStringArray;
  I: Integer;
  Matches: Integer;
begin
  QueryText := LowerCase(string(AOption.Key) + ' ' +
    string(AOption.Description));
  Words := ExtractWords(QueryText);
  if Length(Words) = 0 then
    Exit(0.0);

  Matches := 0;
  for I := 0 to High(Words) do
    if Pos(Words[I], AStateLower) > 0 then
      Inc(Matches);

  Result := (3.0 * Matches) / Length(Words);
end;

function TTaktReferenceEngine.Decide(const AState: UTF8String;
  const AQuestions: TTaktQuestionArray): TTaktDecisionResult;
var
  ValidationError: UTF8String;
  StateLower: string;
  StartTick: QWord;
  QuestionIndex: Integer;
  OptionIndex: Integer;
  Question: TTaktQuestion;
  Logits: array of Double;
  OptionCount: Integer;
  Answer: TTaktAnswer;
  TotalTokens: Integer;
begin
  if not FModel.IsLoaded then
    Exit(TaktDecisionError(FModel.Info.Name, 'Model is unloaded'));
  if not TaktValidateQuestions(AQuestions, ValidationError) then
    Exit(TaktDecisionError(FModel.Info.Name, ValidationError));

  StartTick := GetTickCount64;
  StateLower := LowerCase(string(AState));
  Result := Default(TTaktDecisionResult);
  Result.Ok := True;
  Result.ModelName := FModel.Info.Name;
  SetLength(Result.Answers, Length(AQuestions));
  TotalTokens := 0;

  for QuestionIndex := 0 to High(AQuestions) do
  begin
    Question := AQuestions[QuestionIndex];
    if (Question.Kind = tqkNoul) and (Length(Question.Options) = 0) then
      Question := TaktCreateNoulQuestion(Question.Id, Question.Instructions);

    OptionCount := Length(Question.Options);
    SetLength(Logits, OptionCount);
    for OptionIndex := 0 to OptionCount - 1 do
      Logits[OptionIndex] := ScoreOption(StateLower,
        Question.Options[OptionIndex]);

    Answer := TaktBuildAnswer(Question, Logits, FTemperature, -1.0);
    Answer.ActProbability := Answer.Confidence;
    Result.Answers[QuestionIndex] := Answer;
    Inc(TotalTokens, Length(ExtractWords(StateLower)) + OptionCount * 4);
  end;

  Result.Usage.InputTokens := TotalTokens;
  Result.Usage.OutputTokens := 0;
  Result.Usage.LatencyMs := Double(GetTickCount64 - StartTick);
end;

function TTaktReferenceEngine.DecideBatch(
  const AItems: TTaktBatchItemArray): TTaktBatchResult;
var
  StartTick: QWord;
  I: Integer;
begin
  if not FModel.IsLoaded then
    Exit(TaktBatchError('Model is unloaded'));
  if Length(AItems) = 0 then
    Exit(TaktBatchError('At least one batch item is required'));

  StartTick := GetTickCount64;
  Result := Default(TTaktBatchResult);
  Result.Ok := True;
  SetLength(Result.Results, Length(AItems));
  for I := 0 to High(AItems) do
  begin
    Result.Results[I] := Decide(AItems[I].State, AItems[I].Questions);
    if not Result.Results[I].Ok then
    begin
      Result.Ok := False;
      if Result.ErrorMessage = '' then
        Result.ErrorMessage := Result.Results[I].ErrorMessage;
    end;
  end;
  Result.TotalLatencyMs := Double(GetTickCount64 - StartTick);
end;

end.
