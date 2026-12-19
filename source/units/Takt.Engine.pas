unit Takt.Engine;

{$I Takt.Shared.inc}

interface

const
  TAKT_VERSION = '0.1.0';

type
  TDoubleArray = array of Double;

  TTaktQuestionKind = (
    tqkChoice,
    tqkScore,
    tqkNoul
  );

  TTaktOption = record
    Key: UTF8String;
    Description: UTF8String;
  end;
  TTaktOptionArray = array of TTaktOption;

  TTaktQuestion = record
    Id: UTF8String;
    Kind: TTaktQuestionKind;
    Instructions: UTF8String;
    Options: TTaktOptionArray;
  end;
  TTaktQuestionArray = array of TTaktQuestion;

  TTaktOptionProbability = record
    Key: UTF8String;
    Probability: Double;
  end;
  TTaktOptionProbabilityArray = array of TTaktOptionProbability;

  TTaktAnswer = record
    QuestionId: UTF8String;
    Kind: TTaktQuestionKind;
    ChoiceKey: UTF8String;
    ScoreValue: Double;
    NoulValue: Boolean;
    NoulProbability: Double;
    Confidence: Double;
    ActProbability: Double;
    Probabilities: TTaktOptionProbabilityArray;
  end;
  TTaktAnswerArray = array of TTaktAnswer;

  TTaktUsage = record
    InputTokens: Integer;
    OutputTokens: Integer;
    LatencyMs: Double;
  end;

  TTaktDecisionResult = record
    Ok: Boolean;
    ErrorMessage: UTF8String;
    ModelName: UTF8String;
    Answers: TTaktAnswerArray;
    Usage: TTaktUsage;
  end;
  TTaktDecisionResultArray = array of TTaktDecisionResult;

  TTaktBatchItem = record
    State: UTF8String;
    Questions: TTaktQuestionArray;
  end;
  TTaktBatchItemArray = array of TTaktBatchItem;

  TTaktBatchResult = record
    Ok: Boolean;
    ErrorMessage: UTF8String;
    Results: TTaktDecisionResultArray;
    TotalLatencyMs: Double;
  end;

  TTaktModelInfo = record
    Name: UTF8String;
    Architecture: UTF8String;
    Backend: UTF8String;
    ParameterCount: Int64;
    LayerCount: Integer;
    HiddenSize: Integer;
    MaxSequenceLength: Integer;
    Quantization: UTF8String;
    ResidentBytes: Int64;
  end;

  IDecisionEngine = interface
    ['{9F4C6A2E-7D1B-4E93-A5B2-3C8F1E2D4A01}']
    function ModelInfo: TTaktModelInfo;
    function Decide(const AState: UTF8String;
      const AQuestions: TTaktQuestionArray): TTaktDecisionResult;
    function DecideBatch(const AItems: TTaktBatchItemArray): TTaktBatchResult;
  end;

  ITaktModel = interface
    ['{9F4C6A2E-7D1B-4E93-A5B2-3C8F1E2D4A02}']
    function Info: TTaktModelInfo;
    function CreateEngine: IDecisionEngine;
    procedure Unload;
    function IsLoaded: Boolean;
  end;

function TaktQuestionKindToString(const AKind: TTaktQuestionKind): UTF8String;
function TryParseTaktQuestionKind(const AValue: UTF8String;
  out AKind: TTaktQuestionKind): Boolean;

function TaktCreateOption(const AKey: UTF8String;
  const ADescription: UTF8String = ''): TTaktOption;
function TaktCreateChoiceQuestion(const AId, AInstructions: UTF8String;
  const AOptions: array of TTaktOption): TTaktQuestion;
function TaktCreateScoreQuestion(const AId, AInstructions: UTF8String;
  const ALevels: array of UTF8String): TTaktQuestion;
function TaktCreateNoulQuestion(const AId, AInstructions: UTF8String;
  const AFalseDescription: UTF8String = '';
  const ATrueDescription: UTF8String = ''): TTaktQuestion;
procedure TaktNormalizeScoreOptions(var AOptions: TTaktOptionArray);

function TaktValidateQuestion(const AQuestion: TTaktQuestion;
  out AErrorMessage: UTF8String): Boolean;
function TaktValidateQuestions(const AQuestions: TTaktQuestionArray;
  out AErrorMessage: UTF8String): Boolean;

function TaktClampTemperature(const ATemperature: Double): Double;
function TaktCalibrateSoftmax(const ALogits: array of Double;
  const ATemperature: Double): TDoubleArray;
function TaktComputeEntropyConfidence(
  const AProbabilities: array of Double): Double;
function TaktBuildAnswer(const AQuestion: TTaktQuestion;
  const ALogits: array of Double; const ATemperature: Double;
  const AActProbability: Double = -1.0): TTaktAnswer;

function TaktDecisionError(const AModelName,
  AErrorMessage: UTF8String): TTaktDecisionResult;
function TaktBatchError(const AErrorMessage: UTF8String): TTaktBatchResult;

implementation

uses
  Math,
  SysUtils;

const
  MIN_TEMPERATURE = 0.5;
  MAX_TEMPERATURE = 5.0;
  PROBABILITY_FLOOR = 1e-12;
  DEFAULT_NOUL_FALSE = 'no, the statement does not hold';
  DEFAULT_NOUL_TRUE = 'yes, the statement holds';

function TaktQuestionKindToString(const AKind: TTaktQuestionKind): UTF8String;
begin
  case AKind of
    tqkChoice:
      Result := 'choice';
    tqkScore:
      Result := 'score';
    tqkNoul:
      Result := 'noul';
  end;
end;

function TryParseTaktQuestionKind(const AValue: UTF8String;
  out AKind: TTaktQuestionKind): Boolean;
var
  Normalized: string;
begin
  Normalized := LowerCase(Trim(string(AValue)));
  if Normalized = 'choice' then
  begin
    AKind := tqkChoice;
    Exit(True);
  end;
  if Normalized = 'score' then
  begin
    AKind := tqkScore;
    Exit(True);
  end;
  if (Normalized = 'noul') or (Normalized = 'bool') then
  begin
    AKind := tqkNoul;
    Exit(True);
  end;
  AKind := tqkChoice;
  Result := False;
end;

function TaktCreateOption(const AKey: UTF8String;
  const ADescription: UTF8String): TTaktOption;
begin
  Result.Key := AKey;
  Result.Description := ADescription;
end;

function TaktCreateChoiceQuestion(const AId, AInstructions: UTF8String;
  const AOptions: array of TTaktOption): TTaktQuestion;
var
  I: Integer;
begin
  Result.Id := AId;
  Result.Kind := tqkChoice;
  Result.Instructions := AInstructions;
  SetLength(Result.Options, Length(AOptions));
  for I := 0 to High(AOptions) do
    Result.Options[I] := AOptions[I];
end;

function TaktCreateScoreQuestion(const AId, AInstructions: UTF8String;
  const ALevels: array of UTF8String): TTaktQuestion;
var
  I: Integer;
begin
  Result.Id := AId;
  Result.Kind := tqkScore;
  Result.Instructions := AInstructions;
  SetLength(Result.Options, Length(ALevels));
  for I := 0 to High(ALevels) do
  begin
    Result.Options[I].Key := UTF8String(IntToStr(I));
    Result.Options[I].Description := ALevels[I];
  end;
end;

function TaktCreateNoulQuestion(const AId, AInstructions: UTF8String;
  const AFalseDescription, ATrueDescription: UTF8String): TTaktQuestion;
begin
  Result.Id := AId;
  Result.Kind := tqkNoul;
  Result.Instructions := AInstructions;
  SetLength(Result.Options, 2);
  Result.Options[0].Key := 'false';
  if Trim(string(AFalseDescription)) = '' then
    Result.Options[0].Description := DEFAULT_NOUL_FALSE
  else
    Result.Options[0].Description := AFalseDescription;
  Result.Options[1].Key := 'true';
  if Trim(string(ATrueDescription)) = '' then
    Result.Options[1].Description := DEFAULT_NOUL_TRUE
  else
    Result.Options[1].Description := ATrueDescription;
end;

procedure TaktNormalizeScoreOptions(var AOptions: TTaktOptionArray);
var
  I: Integer;
begin
  for I := 0 to High(AOptions) do
    if AOptions[I].Description = '' then
    begin
      AOptions[I].Description := AOptions[I].Key;
      AOptions[I].Key := UTF8String(IntToStr(I));
    end;
end;

function TaktValidateQuestion(const AQuestion: TTaktQuestion;
  out AErrorMessage: UTF8String): Boolean;
var
  I: Integer;
  J: Integer;
begin
  AErrorMessage := '';
  if Trim(string(AQuestion.Id)) = '' then
  begin
    AErrorMessage := 'Question id must not be empty';
    Exit(False);
  end;
  if Trim(string(AQuestion.Instructions)) = '' then
  begin
    AErrorMessage := UTF8String('Question "' + string(AQuestion.Id) +
      '" instructions must not be empty');
    Exit(False);
  end;
  if AQuestion.Kind = tqkNoul then
  begin
    if (Length(AQuestion.Options) <> 0) and (Length(AQuestion.Options) <> 2) then
    begin
      AErrorMessage := UTF8String('Noul question "' + string(AQuestion.Id) +
        '" must provide either 0 or 2 options (false, true)');
      Exit(False);
    end;
    Exit(True);
  end;
  if Length(AQuestion.Options) < 2 then
  begin
    AErrorMessage := UTF8String('Question "' + string(AQuestion.Id) +
      '" requires at least two options');
    Exit(False);
  end;
  for I := 0 to High(AQuestion.Options) do
  begin
    if Trim(string(AQuestion.Options[I].Key)) = '' then
    begin
      AErrorMessage := UTF8String('Question "' + string(AQuestion.Id) +
        '" contains an empty option key');
      Exit(False);
    end;
    for J := I + 1 to High(AQuestion.Options) do
      if AQuestion.Options[I].Key = AQuestion.Options[J].Key then
      begin
        AErrorMessage := UTF8String('Question "' + string(AQuestion.Id) +
          '" contains duplicate option key "' +
          string(AQuestion.Options[I].Key) + '"');
        Exit(False);
      end;
  end;
  Result := True;
end;

function TaktValidateQuestions(const AQuestions: TTaktQuestionArray;
  out AErrorMessage: UTF8String): Boolean;
var
  I: Integer;
  J: Integer;
begin
  AErrorMessage := '';
  if Length(AQuestions) = 0 then
  begin
    AErrorMessage := 'At least one question is required';
    Exit(False);
  end;
  for I := 0 to High(AQuestions) do
  begin
    if not TaktValidateQuestion(AQuestions[I], AErrorMessage) then
      Exit(False);
    for J := I + 1 to High(AQuestions) do
      if AQuestions[I].Id = AQuestions[J].Id then
      begin
        AErrorMessage := UTF8String('Duplicate question id "' +
          string(AQuestions[I].Id) + '"');
        Exit(False);
      end;
  end;
  Result := True;
end;

function TaktClampTemperature(const ATemperature: Double): Double;
begin
  if IsNan(ATemperature) or IsInfinite(ATemperature) then
    Exit(1.0);
  if ATemperature < MIN_TEMPERATURE then
    Exit(MIN_TEMPERATURE);
  if ATemperature > MAX_TEMPERATURE then
    Exit(MAX_TEMPERATURE);
  Result := ATemperature;
end;

function TaktCalibrateSoftmax(const ALogits: array of Double;
  const ATemperature: Double): TDoubleArray;
var
  Count: Integer;
  I: Integer;
  Temperature: Double;
  MaxScaled: Double;
  Scaled: Double;
  TotalWeight: Double;
begin
  Count := Length(ALogits);
  SetLength(Result, Count);
  if Count = 0 then
    Exit;

  Temperature := TaktClampTemperature(ATemperature);
  MaxScaled := ALogits[0] / Temperature;
  for I := 1 to Count - 1 do
  begin
    Scaled := ALogits[I] / Temperature;
    if Scaled > MaxScaled then
      MaxScaled := Scaled;
  end;

  TotalWeight := 0.0;
  for I := 0 to Count - 1 do
  begin
    Result[I] := Exp((ALogits[I] / Temperature) - MaxScaled);
    TotalWeight := TotalWeight + Result[I];
  end;

  if TotalWeight > 0.0 then
    for I := 0 to Count - 1 do
      Result[I] := Result[I] / TotalWeight
  else
    for I := 0 to Count - 1 do
      Result[I] := 1.0 / Count;
end;

function TaktComputeEntropyConfidence(
  const AProbabilities: array of Double): Double;
var
  Count: Integer;
  I: Integer;
  Clamped: Double;
  EntropySum: Double;
begin
  Count := Length(AProbabilities);
  if Count < 2 then
    Exit(1.0);

  EntropySum := 0.0;
  for I := 0 to Count - 1 do
  begin
    Clamped := AProbabilities[I];
    if Clamped < PROBABILITY_FLOOR then
      Clamped := PROBABILITY_FLOOR
    else if Clamped > 1.0 then
      Clamped := 1.0;
    EntropySum := EntropySum + Clamped * Ln(Clamped);
  end;

  Result := 1.0 + (EntropySum / Ln(Count));
  if Result < 0.0 then
    Result := 0.0
  else if Result > 1.0 then
    Result := 1.0;
end;

function TaktBuildAnswer(const AQuestion: TTaktQuestion;
  const ALogits: array of Double; const ATemperature: Double;
  const AActProbability: Double): TTaktAnswer;
var
  Probabilities: TDoubleArray;
  Count: Integer;
  I: Integer;
  BestIndex: Integer;
  ExpectedScore: Double;
begin
  Result := Default(TTaktAnswer);
  Result.QuestionId := AQuestion.Id;
  Result.Kind := AQuestion.Kind;
  Result.ActProbability := AActProbability;

  Probabilities := TaktCalibrateSoftmax(ALogits, ATemperature);
  Count := Length(Probabilities);
  Result.Confidence := TaktComputeEntropyConfidence(Probabilities);

  SetLength(Result.Probabilities, Count);
  for I := 0 to Count - 1 do
  begin
    if I < Length(AQuestion.Options) then
      Result.Probabilities[I].Key := AQuestion.Options[I].Key
    else if (AQuestion.Kind = tqkNoul) and (I = 0) then
      Result.Probabilities[I].Key := 'false'
    else if (AQuestion.Kind = tqkNoul) and (I = 1) then
      Result.Probabilities[I].Key := 'true'
    else
      Result.Probabilities[I].Key := UTF8String(IntToStr(I));
    Result.Probabilities[I].Probability := Probabilities[I];
  end;

  case AQuestion.Kind of
    tqkChoice:
      if Count > 0 then
      begin
        BestIndex := 0;
        for I := 1 to Count - 1 do
          if Probabilities[I] > Probabilities[BestIndex] then
            BestIndex := I;
        Result.ChoiceKey := Result.Probabilities[BestIndex].Key;
      end;
    tqkScore:
      begin
        ExpectedScore := 0.0;
        for I := 0 to Count - 1 do
          ExpectedScore := ExpectedScore + (I * Probabilities[I]);
        Result.ScoreValue := ExpectedScore;
      end;
    tqkNoul:
      if Count >= 2 then
      begin
        Result.NoulProbability := Probabilities[1];
        Result.NoulValue := Probabilities[1] >= 0.5;
      end;
  end;
end;

function TaktDecisionError(const AModelName,
  AErrorMessage: UTF8String): TTaktDecisionResult;
begin
  Result := Default(TTaktDecisionResult);
  Result.Ok := False;
  Result.ModelName := AModelName;
  Result.ErrorMessage := AErrorMessage;
end;

function TaktBatchError(const AErrorMessage: UTF8String): TTaktBatchResult;
begin
  Result := Default(TTaktBatchResult);
  Result.Ok := False;
  Result.ErrorMessage := AErrorMessage;
end;

end.
