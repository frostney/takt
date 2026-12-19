unit Takt.Goccia.Marshaling;

{$I Takt.Goccia.Shared.inc}

interface

uses
  Takt.Engine,
  Takt.Goccia.Budget,

  Goccia.Core;

function TaktUnicodeToUTF8(const AValue: UnicodeString): UTF8String; inline;
function TaktUTF8ToUnicode(const AValue: UTF8String): UnicodeString; inline;
function TaktIsJSArray(const AValue: TValue): Boolean; inline;
function TaktRequireStringValue(const AValue: TValue;
  const AContext: UnicodeString; const AMaxBytes: Integer;
  out AText: UTF8String): Boolean;

function TaktParseQuestionsValue(const AValueSlot: Integer;
  const ALimits: TTaktGocciaLimits; out AQuestions: TTaktQuestionArray): Boolean;
function TaktParseBatchItemsValue(const AItemsSlot: Integer;
  const ALimits: TTaktGocciaLimits; out AItems: TTaktBatchItemArray): Boolean;

procedure TaktSetOwnProp(const AObjSlot: Integer; const AName: UnicodeString;
  const AVal: TValue);
procedure TaktSetOwnStringProp(const AObjSlot: Integer;
  const AName: UnicodeString; const AText: UTF8String);

function TaktBuildDecisionResultValue(
  const AResult: TTaktDecisionResult): TValue;
function TaktBuildBatchResultValue(const AResult: TTaktBatchResult): TValue;
function TaktBuildModelInfoValue(const AInfo: TTaktModelInfo): TValue;
function TaktBuildLimitsValue(const ALimits: TTaktGocciaLimits): TValue;

implementation

uses
  SysUtils,

  Goccia.VM;

function TaktUnicodeToUTF8(const AValue: UnicodeString): UTF8String;
begin
  Result := UTF8Encode(AValue);
end;

function TaktUTF8ToUnicode(const AValue: UTF8String): UnicodeString;
begin
  Result := UTF8Decode(AValue);
end;

function TaktIsJSArray(const AValue: TValue): Boolean;
begin
  Result := IsObject(AValue) and (ObjOf(AValue)^.OKind = okArray);
end;

function IsPlainObjectValue(const AValue: TValue): Boolean; inline;
begin
  Result := IsObject(AValue) and not TaktIsJSArray(AValue);
end;

function TryReadBoundedArrayLength(const AArraySlot: Integer;
  const ALabel: UnicodeString; const AMaxCount: Integer;
  out ACount: Integer): Boolean;
var
  RawLength: Int64;
begin
  ACount := 0;
  RawLength := ArrayLength(ObjOf(RootAt(AArraySlot)));
  if (RawLength < 0) or (RawLength > AMaxCount) then
    Exit(ThrowError('RangeError', ALabel + ' count ' +
      UnicodeString(IntToStr(RawLength)) + ' exceeds limit of ' +
      UnicodeString(IntToStr(AMaxCount))));
  ACount := Integer(RawLength);
  Result := True;
end;

function ReadArrayPlainObjectElement(const AArraySlot, AIndex: Integer;
  const AContext: UnicodeString; out AElement: TValue): Boolean;
begin
  AElement := VUndefined;
  if not GetElemV(RootAt(AArraySlot), MkInt(AIndex), AElement) then
    Exit(False);
  if not IsPlainObjectValue(AElement) then
    Exit(ThrowTypeError(AContext + '[' + UnicodeString(IntToStr(AIndex)) +
      '] must be an object'));
  Result := True;
end;

function TaktRequireStringValue(const AValue: TValue;
  const AContext: UnicodeString; const AMaxBytes: Integer;
  out AText: UTF8String): Boolean;
var
  RawString: PStr;
  WideText: UnicodeString;
begin
  AText := '';
  if not IsString(AValue) then
    Exit(ThrowTypeError(AContext + ' must be a string'));
  RawString := StrOf(AValue);
  // Every UTF-16 code unit encodes to at least 1 UTF-8 byte (surrogate pairs
  // are 2 UTF-16 units -> 4 UTF-8 bytes), so code-unit length > AMaxBytes
  // strictly guarantees UTF-8 byte length > AMaxBytes without allocating.
  if (AMaxBytes > 0) and (RawString^.Len > AMaxBytes) then
    Exit(ThrowError('RangeError', AContext + ' length exceeds limit of ' +
      UnicodeString(IntToStr(AMaxBytes)) + ' bytes'));
  WideText := StrToUnicode(RawString);
  AText := TaktUnicodeToUTF8(WideText);
  if (AMaxBytes > 0) and (Length(AText) > AMaxBytes) then
    Exit(ThrowError('RangeError', AContext + ' length ' +
      UnicodeString(IntToStr(Length(AText))) + ' bytes exceeds limit of ' +
      UnicodeString(IntToStr(AMaxBytes)) + ' bytes'));
  Result := True;
end;

function ReadOptionalStringProperty(const AObjectSlot: Integer;
  const APropertyName, AContext: UnicodeString; const AMaxBytes: Integer;
  out AText: UTF8String): Boolean;
var
  PropertyValue: TValue;
begin
  AText := '';
  if not GetV(RootAt(AObjectSlot), AtomOf(APropertyName), PropertyValue) then
    Exit(False);
  if IsNullish(PropertyValue) then
    Exit(True);
  Result := TaktRequireStringValue(PropertyValue,
    AContext + '.' + APropertyName, AMaxBytes, AText);
end;

function ParseOptionEntry(const AElement: TValue;
  const AContext: UnicodeString; const AMaxOptionBytes: Integer;
  out AOption: TTaktOption): Boolean;
var
  ElementSlot: Integer;
  KeyValue: TValue;
begin
  AOption := Default(TTaktOption);
  if IsString(AElement) then
    Exit(TaktRequireStringValue(AElement, AContext, AMaxOptionBytes,
      AOption.Key));
  if not IsPlainObjectValue(AElement) then
    Exit(ThrowTypeError(AContext +
      ' must be a string or { key, description } object'));

  ElementSlot := TempTop;
  PushRoot(AElement);
  try
    if not GetV(RootAt(ElementSlot), AtomOf('key'), KeyValue) then
      Exit(False);
    if not TaktRequireStringValue(KeyValue, AContext + '.key', AMaxOptionBytes,
      AOption.Key) then
      Exit(False);
    Result := ReadOptionalStringProperty(ElementSlot, 'description', AContext,
      AMaxOptionBytes, AOption.Description);
  finally
    PopRoots(TempTop - ElementSlot);
  end;
end;

function ParseOptionsArray(const AArraySlot: Integer;
  const AContext: UnicodeString; const ALimits: TTaktGocciaLimits;
  out AOptions: TTaktOptionArray): Boolean;
var
  ItemCount: Integer;
  I: Integer;
  Element: TValue;
begin
  AOptions := nil;
  if not TryReadBoundedArrayLength(AArraySlot, AContext,
    ALimits.MaxOptionsPerQuestion, ItemCount) then
    Exit(False);

  SetLength(AOptions, ItemCount);
  for I := 0 to ItemCount - 1 do
  begin
    if not GetElemV(RootAt(AArraySlot), MkInt(I), Element) then
      Exit(False);
    if not ParseOptionEntry(Element,
      AContext + '[' + UnicodeString(IntToStr(I)) + ']',
      ALimits.MaxOptionBytes, AOptions[I]) then
      Exit(False);
  end;
  Result := True;
end;

function ParseOptionsObject(const AObjectSlot: Integer;
  const AContext: UnicodeString; const ALimits: TTaktGocciaLimits;
  out AOptions: TTaktOptionArray): Boolean;
var
  Base: Integer;
  KeysValue: TValue;
  KeysSlot: Integer;
  KeyCount: Integer;
  I: Integer;
  KeyValue: TValue;
  KeyName: UnicodeString;
  PropertyValue: TValue;
begin
  AOptions := nil;
  Base := TempTop;
  try
    if not OwnKeys(ObjOf(RootAt(AObjectSlot)), True, KeysValue) then
      Exit(False);
    KeysSlot := TempTop;
    PushRoot(KeysValue);
    KeyCount := ArrayLen(ObjOf(RootAt(KeysSlot)));
    if KeyCount > ALimits.MaxOptionsPerQuestion then
      Exit(ThrowError('RangeError', AContext + ' count ' +
        UnicodeString(IntToStr(KeyCount)) + ' exceeds limit of ' +
        UnicodeString(IntToStr(ALimits.MaxOptionsPerQuestion))));

    SetLength(AOptions, KeyCount);
    for I := 0 to KeyCount - 1 do
    begin
      if not GetElemV(RootAt(KeysSlot), MkInt(I), KeyValue) then
        Exit(False);
      if not TaktRequireStringValue(KeyValue, AContext + ' key',
        ALimits.MaxOptionBytes, AOptions[I].Key) then
        Exit(False);
      KeyName := StrToUnicode(StrOf(KeyValue));
      if not GetV(RootAt(AObjectSlot), AtomOf(KeyName), PropertyValue) then
        Exit(False);
      if IsNullish(PropertyValue) then
        AOptions[I].Description := ''
      else if not TaktRequireStringValue(PropertyValue,
        AContext + '.' + KeyName, ALimits.MaxOptionBytes,
        AOptions[I].Description) then
        Exit(False);
    end;
    Result := True;
  finally
    PopRoots(TempTop - Base);
  end;
end;

function ReadQuestionOptionsProperty(const AObjectSlot: Integer;
  const AKind: TTaktQuestionKind; out AOptionsValue: TValue): Boolean;
begin
  if not GetV(RootAt(AObjectSlot), AtomOf('options'), AOptionsValue) then
    Exit(False);
  if IsNullish(AOptionsValue) then
    if not GetV(RootAt(AObjectSlot), AtomOf('criteria'), AOptionsValue) then
      Exit(False);
  if IsNullish(AOptionsValue) and (AKind = tqkScore) then
    if not GetV(RootAt(AObjectSlot), AtomOf('levels'), AOptionsValue) then
      Exit(False);
  Result := True;
end;

function ParseQuestionOptionsValue(const AOptionsValue: TValue;
  const AKind: TTaktQuestionKind; const AContext: UnicodeString;
  const ALimits: TTaktGocciaLimits; out AOptions: TTaktOptionArray): Boolean;
var
  OptionsSlot: Integer;
begin
  AOptions := nil;
  if IsNullish(AOptionsValue) then
    Exit(True);

  OptionsSlot := TempTop;
  PushRoot(AOptionsValue);
  try
    if TaktIsJSArray(RootAt(OptionsSlot)) then
    begin
      if not ParseOptionsArray(OptionsSlot, AContext, ALimits, AOptions) then
        Exit(False);
      if AKind = tqkScore then
        TaktNormalizeScoreOptions(AOptions);
      Exit(True);
    end;
    if IsObject(RootAt(OptionsSlot)) then
      Exit(ParseOptionsObject(OptionsSlot, AContext, ALimits, AOptions));
    Result := ThrowTypeError(AContext + ' must be an array or object');
  finally
    PopRoots(TempTop - OptionsSlot);
  end;
end;

function ParseSingleQuestion(const AId: UTF8String; const AObjectSlot: Integer;
  const ALimits: TTaktGocciaLimits; out AQuestion: TTaktQuestion): Boolean;
var
  KindValue: TValue;
  KindText: UTF8String;
  InstructionsValue: TValue;
  OptionsValue: TValue;
  ContextLabel: UnicodeString;
  FalseDescription: UTF8String;
  TrueDescription: UTF8String;
begin
  AQuestion := Default(TTaktQuestion);
  AQuestion.Id := AId;
  ContextLabel := 'question "' + TaktUTF8ToUnicode(AId) + '"';

  if not GetV(RootAt(AObjectSlot), AtomOf('type'), KindValue) then
    Exit(False);
  if IsNullish(KindValue) then
    if not GetV(RootAt(AObjectSlot), AtomOf('kind'), KindValue) then
      Exit(False);
  if not TaktRequireStringValue(KindValue, ContextLabel + '.type', 32,
    KindText) then
    Exit(False);
  if not TryParseTaktQuestionKind(KindText, AQuestion.Kind) then
    Exit(ThrowError('RangeError', 'Unsupported question type "' +
      TaktUTF8ToUnicode(KindText) + '" (expected choice, score, or noul)'));

  if not GetV(RootAt(AObjectSlot), AtomOf('instructions'),
    InstructionsValue) then
    Exit(False);
  if not TaktRequireStringValue(InstructionsValue,
    ContextLabel + '.instructions', ALimits.MaxInstructionsBytes,
    AQuestion.Instructions) then
    Exit(False);

  if not ReadQuestionOptionsProperty(AObjectSlot, AQuestion.Kind,
    OptionsValue) then
    Exit(False);
  if not ParseQuestionOptionsValue(OptionsValue, AQuestion.Kind,
    ContextLabel + '.options', ALimits, AQuestion.Options) then
    Exit(False);

  if (AQuestion.Kind = tqkNoul) and (Length(AQuestion.Options) = 0) then
  begin
    if not ReadOptionalStringProperty(AObjectSlot, 'falseDescription',
      ContextLabel, ALimits.MaxOptionBytes, FalseDescription) then
      Exit(False);
    if not ReadOptionalStringProperty(AObjectSlot, 'trueDescription',
      ContextLabel, ALimits.MaxOptionBytes, TrueDescription) then
      Exit(False);
    AQuestion := TaktCreateNoulQuestion(AQuestion.Id, AQuestion.Instructions,
      FalseDescription, TrueDescription);
  end;
  Result := True;
end;

function ParseQuestionsArray(const AValueSlot: Integer;
  const ALimits: TTaktGocciaLimits; out AQuestions: TTaktQuestionArray): Boolean;
var
  ItemCount: Integer;
  I: Integer;
  Element: TValue;
  ElementSlot: Integer;
  IdValue: TValue;
  QuestionId: UTF8String;
begin
  AQuestions := nil;
  if not TryReadBoundedArrayLength(AValueSlot, 'Question', ALimits.MaxQuestions,
    ItemCount) then
    Exit(False);

  SetLength(AQuestions, ItemCount);
  for I := 0 to ItemCount - 1 do
  begin
    if not ReadArrayPlainObjectElement(AValueSlot, I, 'questions', Element) then
      Exit(False);
    ElementSlot := TempTop;
    PushRoot(Element);
    try
      if not GetV(RootAt(ElementSlot), AtomOf('id'), IdValue) then
        Exit(False);
      if not TaktRequireStringValue(IdValue,
        'questions[' + UnicodeString(IntToStr(I)) + '].id', 256,
        QuestionId) then
        Exit(False);
      if not ParseSingleQuestion(QuestionId, ElementSlot, ALimits,
        AQuestions[I]) then
        Exit(False);
    finally
      PopRoots(TempTop - ElementSlot);
    end;
  end;
  Result := True;
end;

function ParseQuestionsObject(const AValueSlot: Integer;
  const ALimits: TTaktGocciaLimits; out AQuestions: TTaktQuestionArray): Boolean;
var
  Base: Integer;
  KeysValue: TValue;
  KeysSlot: Integer;
  ItemCount: Integer;
  I: Integer;
  KeyValue: TValue;
  KeyName: UnicodeString;
  Element: TValue;
  ElementSlot: Integer;
begin
  AQuestions := nil;
  Base := TempTop;
  try
    if not OwnKeys(ObjOf(RootAt(AValueSlot)), True, KeysValue) then
      Exit(False);
    KeysSlot := TempTop;
    PushRoot(KeysValue);
    ItemCount := ArrayLen(ObjOf(RootAt(KeysSlot)));
    if ItemCount > ALimits.MaxQuestions then
      Exit(ThrowError('RangeError', 'Question count ' +
        UnicodeString(IntToStr(ItemCount)) + ' exceeds limit of ' +
        UnicodeString(IntToStr(ALimits.MaxQuestions))));

    SetLength(AQuestions, ItemCount);
    for I := 0 to ItemCount - 1 do
    begin
      if not GetElemV(RootAt(KeysSlot), MkInt(I), KeyValue) then
        Exit(False);
      KeyName := StrToUnicode(StrOf(KeyValue));
      if not GetV(RootAt(AValueSlot), AtomOf(KeyName), Element) then
        Exit(False);
      if not IsPlainObjectValue(Element) then
        Exit(ThrowTypeError('questions.' + KeyName + ' must be an object'));
      ElementSlot := TempTop;
      PushRoot(Element);
      try
        if not ParseSingleQuestion(TaktUnicodeToUTF8(KeyName), ElementSlot,
          ALimits, AQuestions[I]) then
          Exit(False);
      finally
        PopRoots(TempTop - ElementSlot);
      end;
    end;
    Result := True;
  finally
    PopRoots(TempTop - Base);
  end;
end;

function TaktParseQuestionsValue(const AValueSlot: Integer;
  const ALimits: TTaktGocciaLimits; out AQuestions: TTaktQuestionArray): Boolean;
begin
  if TaktIsJSArray(RootAt(AValueSlot)) then
    Exit(ParseQuestionsArray(AValueSlot, ALimits, AQuestions));
  if IsObject(RootAt(AValueSlot)) then
    Exit(ParseQuestionsObject(AValueSlot, ALimits, AQuestions));
  AQuestions := nil;
  Result := ThrowTypeError('questions must be an array or plain object');
end;

function TaktParseBatchItemsValue(const AItemsSlot: Integer;
  const ALimits: TTaktGocciaLimits; out AItems: TTaktBatchItemArray): Boolean;
var
  ItemCount: Integer;
  I: Integer;
  Element: TValue;
  ElementSlot: Integer;
  StateValue: TValue;
  QuestionsValue: TValue;
  QuestionsSlot: Integer;
begin
  AItems := nil;
  if not TryReadBoundedArrayLength(AItemsSlot, 'Batch item',
    ALimits.MaxBatchItems, ItemCount) then
    Exit(False);

  SetLength(AItems, ItemCount);
  for I := 0 to ItemCount - 1 do
  begin
    if not ReadArrayPlainObjectElement(AItemsSlot, I, 'items', Element) then
      Exit(False);
    ElementSlot := TempTop;
    PushRoot(Element);
    try
      if not GetV(RootAt(ElementSlot), AtomOf('state'), StateValue) then
        Exit(False);
      if not TaktRequireStringValue(StateValue,
        'items[' + UnicodeString(IntToStr(I)) + '].state',
        ALimits.MaxStateBytes, AItems[I].State) then
        Exit(False);
      if not GetV(RootAt(ElementSlot), AtomOf('questions'),
        QuestionsValue) then
        Exit(False);
      QuestionsSlot := TempTop;
      PushRoot(QuestionsValue);
      if not TaktParseQuestionsValue(QuestionsSlot, ALimits,
        AItems[I].Questions) then
        Exit(False);
    finally
      PopRoots(TempTop - ElementSlot);
    end;
  end;
  Result := True;
end;

procedure TaktSetOwnProp(const AObjSlot: Integer; const AName: UnicodeString;
  const AVal: TValue);
var
  ValueSlot: Integer;
begin
  ValueSlot := TempTop;
  PushRoot(AVal);
  try
    DefineOwn(RootAt(AObjSlot), AtomOf(AName), RootAt(ValueSlot), pfDefault);
  finally
    PopRoots(TempTop - ValueSlot);
  end;
end;

procedure TaktSetOwnStringProp(const AObjSlot: Integer;
  const AName: UnicodeString; const AText: UTF8String);
var
  ValueSlot: Integer;
begin
  ValueSlot := TempTop;
  PushRoot(StrFromUnicode(TaktUTF8ToUnicode(AText)));
  try
    DefineOwn(RootAt(AObjSlot), AtomOf(AName), RootAt(ValueSlot), pfDefault);
  finally
    PopRoots(TempTop - ValueSlot);
  end;
end;

function BuildAnswerValue(const AAnswer: TTaktAnswer): TValue;
var
  Base: Integer;
  ObjectSlot: Integer;
  ProbabilitiesSlot: Integer;
  I: Integer;
begin
  Base := TempTop;
  try
    ObjectSlot := TempTop;
    PushRoot(MkPtr(NewPlainObject(ObjectProto, 8)));

    TaktSetOwnStringProp(ObjectSlot, 'id', AAnswer.QuestionId);
    TaktSetOwnStringProp(ObjectSlot, 'type',
      TaktQuestionKindToString(AAnswer.Kind));

    case AAnswer.Kind of
      tqkChoice:
        TaktSetOwnStringProp(ObjectSlot, 'choice', AAnswer.ChoiceKey);
      tqkScore:
        TaktSetOwnProp(ObjectSlot, 'score', MkNumber(AAnswer.ScoreValue));
      tqkNoul:
        begin
          TaktSetOwnProp(ObjectSlot, 'value', MkBool(AAnswer.NoulValue));
          TaktSetOwnProp(ObjectSlot, 'probability',
            MkNumber(AAnswer.NoulProbability));
        end;
    end;

    TaktSetOwnProp(ObjectSlot, 'confidence', MkNumber(AAnswer.Confidence));
    if AAnswer.ActProbability >= 0.0 then
      TaktSetOwnProp(ObjectSlot, 'actProbability',
        MkNumber(AAnswer.ActProbability));

    ProbabilitiesSlot := TempTop;
    PushRoot(MkPtr(NewPlainObject(ObjectProto, Length(AAnswer.Probabilities))));
    for I := 0 to High(AAnswer.Probabilities) do
      TaktSetOwnProp(ProbabilitiesSlot,
        TaktUTF8ToUnicode(AAnswer.Probabilities[I].Key),
        MkNumber(AAnswer.Probabilities[I].Probability));
    TaktSetOwnProp(ObjectSlot, 'probabilities', RootAt(ProbabilitiesSlot));

    Result := RootAt(ObjectSlot);
  finally
    PopRoots(TempTop - Base);
  end;
end;

function TaktBuildDecisionResultValue(
  const AResult: TTaktDecisionResult): TValue;
var
  Base: Integer;
  ObjectSlot: Integer;
  AnswersSlot: Integer;
  UsageSlot: Integer;
  AnswerSlot: Integer;
  I: Integer;
begin
  Base := TempTop;
  try
    ObjectSlot := TempTop;
    PushRoot(MkPtr(NewPlainObject(ObjectProto, 5)));

    TaktSetOwnProp(ObjectSlot, 'ok', MkBool(AResult.Ok));
    if AResult.ErrorMessage <> '' then
      TaktSetOwnStringProp(ObjectSlot, 'error', AResult.ErrorMessage);
    TaktSetOwnStringProp(ObjectSlot, 'model', AResult.ModelName);

    AnswersSlot := TempTop;
    PushRoot(MkPtr(NewPlainObject(ObjectProto, Length(AResult.Answers))));
    for I := 0 to High(AResult.Answers) do
    begin
      AnswerSlot := TempTop;
      PushRoot(BuildAnswerValue(AResult.Answers[I]));
      try
        DefineOwn(RootAt(AnswersSlot),
          AtomOf(TaktUTF8ToUnicode(AResult.Answers[I].QuestionId)),
          RootAt(AnswerSlot), pfDefault);
      finally
        PopRoots(TempTop - AnswerSlot);
      end;
    end;
    TaktSetOwnProp(ObjectSlot, 'answers', RootAt(AnswersSlot));

    UsageSlot := TempTop;
    PushRoot(MkPtr(NewPlainObject(ObjectProto, 3)));
    TaktSetOwnProp(UsageSlot, 'inputTokens', MkInt(AResult.Usage.InputTokens));
    TaktSetOwnProp(UsageSlot, 'outputTokens',
      MkInt(AResult.Usage.OutputTokens));
    TaktSetOwnProp(UsageSlot, 'latencyMs', MkNumber(AResult.Usage.LatencyMs));
    TaktSetOwnProp(ObjectSlot, 'usage', RootAt(UsageSlot));

    Result := RootAt(ObjectSlot);
  finally
    PopRoots(TempTop - Base);
  end;
end;

function TaktBuildBatchResultValue(const AResult: TTaktBatchResult): TValue;
var
  Base: Integer;
  ObjectSlot: Integer;
  ResultsSlot: Integer;
  ItemSlot: Integer;
  I: Integer;
begin
  Base := TempTop;
  try
    ObjectSlot := TempTop;
    PushRoot(MkPtr(NewPlainObject(ObjectProto, 4)));

    TaktSetOwnProp(ObjectSlot, 'ok', MkBool(AResult.Ok));
    if AResult.ErrorMessage <> '' then
      TaktSetOwnStringProp(ObjectSlot, 'error', AResult.ErrorMessage);
    TaktSetOwnProp(ObjectSlot, 'totalLatencyMs',
      MkNumber(AResult.TotalLatencyMs));

    ResultsSlot := TempTop;
    PushRoot(MkPtr(NewArray(0, Length(AResult.Results))));
    for I := 0 to High(AResult.Results) do
    begin
      ItemSlot := TempTop;
      PushRoot(TaktBuildDecisionResultValue(AResult.Results[I]));
      try
        ArrayPush(ObjOf(RootAt(ResultsSlot)), RootAt(ItemSlot));
      finally
        PopRoots(TempTop - ItemSlot);
      end;
    end;
    TaktSetOwnProp(ObjectSlot, 'results', RootAt(ResultsSlot));

    Result := RootAt(ObjectSlot);
  finally
    PopRoots(TempTop - Base);
  end;
end;

function TaktBuildModelInfoValue(const AInfo: TTaktModelInfo): TValue;
var
  Base: Integer;
  ObjectSlot: Integer;
begin
  Base := TempTop;
  try
    ObjectSlot := TempTop;
    PushRoot(MkPtr(NewPlainObject(ObjectProto, 9)));

    TaktSetOwnStringProp(ObjectSlot, 'name', AInfo.Name);
    TaktSetOwnStringProp(ObjectSlot, 'architecture', AInfo.Architecture);
    TaktSetOwnStringProp(ObjectSlot, 'backend', AInfo.Backend);
    TaktSetOwnProp(ObjectSlot, 'parameterCount',
      MkNumber(AInfo.ParameterCount));
    TaktSetOwnProp(ObjectSlot, 'layerCount', MkInt(AInfo.LayerCount));
    TaktSetOwnProp(ObjectSlot, 'hiddenSize', MkInt(AInfo.HiddenSize));
    TaktSetOwnProp(ObjectSlot, 'maxSequenceLength',
      MkInt(AInfo.MaxSequenceLength));
    TaktSetOwnStringProp(ObjectSlot, 'quantization', AInfo.Quantization);
    TaktSetOwnProp(ObjectSlot, 'residentBytes', MkNumber(AInfo.ResidentBytes));

    Result := RootAt(ObjectSlot);
  finally
    PopRoots(TempTop - Base);
  end;
end;

function TaktBuildLimitsValue(const ALimits: TTaktGocciaLimits): TValue;
var
  Base: Integer;
  ObjectSlot: Integer;
begin
  Base := TempTop;
  try
    ObjectSlot := TempTop;
    PushRoot(MkPtr(NewPlainObject(ObjectProto, 8)));

    TaktSetOwnProp(ObjectSlot, 'maxCalls', MkInt(ALimits.MaxCalls));
    TaktSetOwnProp(ObjectSlot, 'maxStateBytes', MkInt(ALimits.MaxStateBytes));
    TaktSetOwnProp(ObjectSlot, 'maxQuestions', MkInt(ALimits.MaxQuestions));
    TaktSetOwnProp(ObjectSlot, 'maxOptionsPerQuestion',
      MkInt(ALimits.MaxOptionsPerQuestion));
    TaktSetOwnProp(ObjectSlot, 'maxInstructionsBytes',
      MkInt(ALimits.MaxInstructionsBytes));
    TaktSetOwnProp(ObjectSlot, 'maxOptionBytes', MkInt(ALimits.MaxOptionBytes));
    TaktSetOwnProp(ObjectSlot, 'maxBatchItems', MkInt(ALimits.MaxBatchItems));
    TaktSetOwnProp(ObjectSlot, 'allowBatch', MkBool(ALimits.AllowBatch));

    Result := RootAt(ObjectSlot);
  finally
    PopRoots(TempTop - Base);
  end;
end;

end.
