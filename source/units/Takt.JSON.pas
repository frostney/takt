unit Takt.JSON;

{$I Takt.Shared.inc}

interface

uses
  Takt.Engine;

function TaktParseDecideRequestJSON(const ARequestJSON: UTF8String;
  out AState: UTF8String; out AQuestions: TTaktQuestionArray;
  out AErrorMessage: UTF8String): Boolean;
function TaktParseBatchRequestJSON(const ARequestJSON: UTF8String;
  out AItems: TTaktBatchItemArray; out AErrorMessage: UTF8String): Boolean;

function TaktDecisionResultToJSON(
  const AResult: TTaktDecisionResult): UTF8String;
function TaktBatchResultToJSON(const AResult: TTaktBatchResult): UTF8String;
function TaktModelInfoToJSON(const AInfo: TTaktModelInfo): UTF8String;

implementation

uses
  SysUtils,

  fpjson,
  jsonparser;

function ParseOptionsArray(const AArray: TJSONArray;
  out AOptions: TTaktOptionArray; out AErrorMessage: UTF8String): Boolean;
var
  I: Integer;
  Item: TJSONData;
  ItemObject: TJSONObject;
  KeyNode: TJSONData;
  DescriptionNode: TJSONData;
begin
  AErrorMessage := '';
  SetLength(AOptions, AArray.Count);
  for I := 0 to AArray.Count - 1 do
  begin
    Item := AArray.Items[I];
    if Item is TJSONString then
    begin
      AOptions[I].Key := UTF8String(Item.AsString);
      AOptions[I].Description := '';
    end
    else if Item is TJSONObject then
    begin
      ItemObject := TJSONObject(Item);
      KeyNode := ItemObject.Find('key');
      if (KeyNode = nil) or not (KeyNode is TJSONString) then
      begin
        AErrorMessage := 'Option object requires string "key"';
        Exit(False);
      end;
      AOptions[I].Key := UTF8String(KeyNode.AsString);
      DescriptionNode := ItemObject.Find('description');
      if DescriptionNode = nil then
        AOptions[I].Description := ''
      else if DescriptionNode is TJSONString then
        AOptions[I].Description := UTF8String(DescriptionNode.AsString)
      else
        AOptions[I].Description := UTF8String(DescriptionNode.AsJSON);
    end
    else
    begin
      AErrorMessage := 'Option entry must be string or object';
      Exit(False);
    end;
  end;
  Result := True;
end;

function ParseOptionsObject(const AObject: TJSONObject;
  out AOptions: TTaktOptionArray): Boolean;
var
  I: Integer;
  ValueNode: TJSONData;
begin
  SetLength(AOptions, AObject.Count);
  for I := 0 to AObject.Count - 1 do
  begin
    AOptions[I].Key := UTF8String(AObject.Names[I]);
    ValueNode := AObject.Items[I];
    if (ValueNode = nil) or (ValueNode.JSONType = jtNull) then
      AOptions[I].Description := ''
    else if ValueNode is TJSONString then
      AOptions[I].Description := UTF8String(ValueNode.AsString)
    else
      AOptions[I].Description := UTF8String(ValueNode.AsJSON);
  end;
  Result := True;
end;

function ParseSingleQuestion(const AId: UTF8String;
  const AObject: TJSONObject; out AQuestion: TTaktQuestion;
  out AErrorMessage: UTF8String): Boolean;
var
  KindNode: TJSONData;
  InstructionsNode: TJSONData;
  OptionsNode: TJSONData;
  I: Integer;
begin
  AQuestion := Default(TTaktQuestion);
  AQuestion.Id := AId;
  AErrorMessage := '';

  KindNode := AObject.Find('type');
  if KindNode = nil then
    KindNode := AObject.Find('kind');
  if (KindNode = nil) or not (KindNode is TJSONString) then
  begin
    AErrorMessage := UTF8String('Question "' + string(AId) +
      '" requires string "type"');
    Exit(False);
  end;
  if not TryParseTaktQuestionKind(UTF8String(KindNode.AsString),
    AQuestion.Kind) then
  begin
    AErrorMessage := UTF8String('Unsupported question type "' +
      KindNode.AsString + '"');
    Exit(False);
  end;

  InstructionsNode := AObject.Find('instructions');
  if InstructionsNode = nil then
  begin
    AErrorMessage := UTF8String('Question "' + string(AId) +
      '" requires "instructions"');
    Exit(False);
  end;
  if InstructionsNode is TJSONString then
    AQuestion.Instructions := UTF8String(InstructionsNode.AsString)
  else
    AQuestion.Instructions := UTF8String(InstructionsNode.AsJSON);

  OptionsNode := AObject.Find('options');
  if OptionsNode = nil then
    OptionsNode := AObject.Find('criteria');

  if OptionsNode <> nil then
  begin
    if OptionsNode is TJSONArray then
    begin
      if not ParseOptionsArray(TJSONArray(OptionsNode), AQuestion.Options,
        AErrorMessage) then
        Exit(False);
      if AQuestion.Kind = tqkScore then
        for I := 0 to High(AQuestion.Options) do
          if AQuestion.Options[I].Description = '' then
          begin
            AQuestion.Options[I].Description := AQuestion.Options[I].Key;
            AQuestion.Options[I].Key := UTF8String(IntToStr(I));
          end;
    end
    else if OptionsNode is TJSONObject then
      ParseOptionsObject(TJSONObject(OptionsNode), AQuestion.Options)
    else if OptionsNode.JSONType <> jtNull then
    begin
      AErrorMessage := UTF8String('Question "' + string(AId) +
        '" options must be array or object');
      Exit(False);
    end;
  end;

  if (AQuestion.Kind = tqkNoul) and (Length(AQuestion.Options) = 0) then
    AQuestion := TaktCreateNoulQuestion(AQuestion.Id, AQuestion.Instructions);

  Result := True;
end;

function ParseQuestionsNode(const ANode: TJSONData;
  out AQuestions: TTaktQuestionArray; out AErrorMessage: UTF8String): Boolean;
var
  QuestionsArray: TJSONArray;
  QuestionsObject: TJSONObject;
  Entry: TJSONData;
  EntryObject: TJSONObject;
  IdNode: TJSONData;
  I: Integer;
begin
  AErrorMessage := '';
  SetLength(AQuestions, 0);
  if ANode is TJSONArray then
  begin
    QuestionsArray := TJSONArray(ANode);
    SetLength(AQuestions, QuestionsArray.Count);
    for I := 0 to QuestionsArray.Count - 1 do
    begin
      Entry := QuestionsArray.Items[I];
      if not (Entry is TJSONObject) then
      begin
        AErrorMessage := 'Each question entry must be a JSON object';
        Exit(False);
      end;
      EntryObject := TJSONObject(Entry);
      IdNode := EntryObject.Find('id');
      if (IdNode = nil) or not (IdNode is TJSONString) then
      begin
        AErrorMessage := 'Array question entry requires string "id"';
        Exit(False);
      end;
      if not ParseSingleQuestion(UTF8String(IdNode.AsString), EntryObject,
        AQuestions[I], AErrorMessage) then
        Exit(False);
    end;
    Exit(True);
  end;

  if ANode is TJSONObject then
  begin
    QuestionsObject := TJSONObject(ANode);
    SetLength(AQuestions, QuestionsObject.Count);
    for I := 0 to QuestionsObject.Count - 1 do
    begin
      Entry := QuestionsObject.Items[I];
      if not (Entry is TJSONObject) then
      begin
        AErrorMessage := 'Question map values must be JSON objects';
        Exit(False);
      end;
      if not ParseSingleQuestion(UTF8String(QuestionsObject.Names[I]),
        TJSONObject(Entry), AQuestions[I], AErrorMessage) then
        Exit(False);
    end;
    Exit(True);
  end;

  AErrorMessage := '"questions" must be a JSON array or object';
  Result := False;
end;

function ParseStateNode(const ARoot: TJSONObject;
  out AState: UTF8String): Boolean;
var
  StateNode: TJSONData;
begin
  StateNode := ARoot.Find('state');
  if StateNode = nil then
  begin
    AState := '';
    Exit(False);
  end;
  if StateNode is TJSONString then
    AState := UTF8String(StateNode.AsString)
  else
    AState := UTF8String(StateNode.AsJSON);
  Result := True;
end;

function TaktParseDecideRequestJSON(const ARequestJSON: UTF8String;
  out AState: UTF8String; out AQuestions: TTaktQuestionArray;
  out AErrorMessage: UTF8String): Boolean;
var
  Parsed: TJSONData;
  Root: TJSONObject;
  QuestionsNode: TJSONData;
begin
  AState := '';
  SetLength(AQuestions, 0);
  AErrorMessage := '';

  try
    Parsed := GetJSON(string(ARequestJSON));
  except
    on Error: Exception do
    begin
      AErrorMessage := UTF8String('Invalid JSON: ' + Error.Message);
      Exit(False);
    end;
  end;

  try
    if not (Parsed is TJSONObject) then
    begin
      AErrorMessage := 'Request must be a JSON object';
      Exit(False);
    end;
    Root := TJSONObject(Parsed);
    if not ParseStateNode(Root, AState) then
    begin
      AErrorMessage := 'Request requires "state"';
      Exit(False);
    end;
    QuestionsNode := Root.Find('questions');
    if QuestionsNode = nil then
    begin
      AErrorMessage := 'Request requires "questions"';
      Exit(False);
    end;
    Result := ParseQuestionsNode(QuestionsNode, AQuestions, AErrorMessage);
  finally
    Parsed.Free;
  end;
end;

function TaktParseBatchRequestJSON(const ARequestJSON: UTF8String;
  out AItems: TTaktBatchItemArray; out AErrorMessage: UTF8String): Boolean;
var
  Parsed: TJSONData;
  Root: TJSONObject;
  ItemsNode: TJSONData;
  ItemsArray: TJSONArray;
  ItemObject: TJSONObject;
  QuestionsNode: TJSONData;
  I: Integer;
begin
  SetLength(AItems, 0);
  AErrorMessage := '';

  try
    Parsed := GetJSON(string(ARequestJSON));
  except
    on Error: Exception do
    begin
      AErrorMessage := UTF8String('Invalid JSON: ' + Error.Message);
      Exit(False);
    end;
  end;

  try
    if not (Parsed is TJSONObject) then
    begin
      AErrorMessage := 'Batch request must be a JSON object';
      Exit(False);
    end;
    Root := TJSONObject(Parsed);
    ItemsNode := Root.Find('items');
    if (ItemsNode = nil) or not (ItemsNode is TJSONArray) then
    begin
      AErrorMessage := 'Batch request requires array "items"';
      Exit(False);
    end;
    ItemsArray := TJSONArray(ItemsNode);
    SetLength(AItems, ItemsArray.Count);
    for I := 0 to ItemsArray.Count - 1 do
    begin
      if not (ItemsArray.Items[I] is TJSONObject) then
      begin
        AErrorMessage := 'Each batch item must be a JSON object';
        Exit(False);
      end;
      ItemObject := TJSONObject(ItemsArray.Items[I]);
      if not ParseStateNode(ItemObject, AItems[I].State) then
      begin
        AErrorMessage := 'Batch item requires "state"';
        Exit(False);
      end;
      QuestionsNode := ItemObject.Find('questions');
      if QuestionsNode = nil then
      begin
        AErrorMessage := 'Batch item requires "questions"';
        Exit(False);
      end;
      if not ParseQuestionsNode(QuestionsNode, AItems[I].Questions,
        AErrorMessage) then
        Exit(False);
    end;
    Result := True;
  finally
    Parsed.Free;
  end;
end;

function BuildAnswerJSON(const AAnswer: TTaktAnswer): TJSONObject;
var
  ProbabilitiesObject: TJSONObject;
  I: Integer;
begin
  Result := TJSONObject.Create;
  Result.Add('id', string(AAnswer.QuestionId));
  Result.Add('type', string(TaktQuestionKindToString(AAnswer.Kind)));
  case AAnswer.Kind of
    tqkChoice:
      Result.Add('choice', string(AAnswer.ChoiceKey));
    tqkScore:
      Result.Add('score', AAnswer.ScoreValue);
    tqkNoul:
      begin
        Result.Add('value', AAnswer.NoulValue);
        Result.Add('probability', AAnswer.NoulProbability);
      end;
  end;
  Result.Add('confidence', AAnswer.Confidence);
  if AAnswer.ActProbability >= 0.0 then
    Result.Add('act_probability', AAnswer.ActProbability);

  ProbabilitiesObject := TJSONObject.Create;
  for I := 0 to High(AAnswer.Probabilities) do
    ProbabilitiesObject.Add(string(AAnswer.Probabilities[I].Key),
      AAnswer.Probabilities[I].Probability);
  Result.Add('probabilities', ProbabilitiesObject);
end;

function BuildDecisionResultObject(
  const AResult: TTaktDecisionResult): TJSONObject;
var
  AnswersObject: TJSONObject;
  UsageObject: TJSONObject;
  I: Integer;
begin
  Result := TJSONObject.Create;
  Result.Add('ok', AResult.Ok);
  if AResult.ErrorMessage <> '' then
    Result.Add('error', string(AResult.ErrorMessage));
  Result.Add('model', string(AResult.ModelName));

  AnswersObject := TJSONObject.Create;
  for I := 0 to High(AResult.Answers) do
    AnswersObject.Add(string(AResult.Answers[I].QuestionId),
      BuildAnswerJSON(AResult.Answers[I]));
  Result.Add('answers', AnswersObject);

  UsageObject := TJSONObject.Create;
  UsageObject.Add('input_tokens', AResult.Usage.InputTokens);
  UsageObject.Add('output_tokens', AResult.Usage.OutputTokens);
  UsageObject.Add('latency_ms', AResult.Usage.LatencyMs);
  Result.Add('usage', UsageObject);
end;

function TaktDecisionResultToJSON(
  const AResult: TTaktDecisionResult): UTF8String;
var
  Root: TJSONObject;
begin
  Root := BuildDecisionResultObject(AResult);
  try
    Result := UTF8String(Root.AsJSON);
  finally
    Root.Free;
  end;
end;

function TaktBatchResultToJSON(const AResult: TTaktBatchResult): UTF8String;
var
  Root: TJSONObject;
  ResultsArray: TJSONArray;
  I: Integer;
begin
  Root := TJSONObject.Create;
  try
    Root.Add('ok', AResult.Ok);
    if AResult.ErrorMessage <> '' then
      Root.Add('error', string(AResult.ErrorMessage));
    Root.Add('total_latency_ms', AResult.TotalLatencyMs);

    ResultsArray := TJSONArray.Create;
    for I := 0 to High(AResult.Results) do
      ResultsArray.Add(BuildDecisionResultObject(AResult.Results[I]));
    Root.Add('results', ResultsArray);

    Result := UTF8String(Root.AsJSON);
  finally
    Root.Free;
  end;
end;

function TaktModelInfoToJSON(const AInfo: TTaktModelInfo): UTF8String;
var
  Root: TJSONObject;
begin
  Root := TJSONObject.Create;
  try
    Root.Add('name', string(AInfo.Name));
    Root.Add('architecture', string(AInfo.Architecture));
    Root.Add('backend', string(AInfo.Backend));
    Root.Add('parameter_count', AInfo.ParameterCount);
    Root.Add('layer_count', AInfo.LayerCount);
    Root.Add('hidden_size', AInfo.HiddenSize);
    Root.Add('max_sequence_length', AInfo.MaxSequenceLength);
    Root.Add('quantization', string(AInfo.Quantization));
    Root.Add('resident_bytes', AInfo.ResidentBytes);
    Result := UTF8String(Root.AsJSON);
  finally
    Root.Free;
  end;
end;

end.
