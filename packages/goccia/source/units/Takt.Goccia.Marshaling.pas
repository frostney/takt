unit Takt.Goccia.Marshaling;

{ Converts between GocciaScript engine TValue instances (delphiunicode) and
  Takt.Engine UTF-8 value types while keeping every intermediate TValue rooted
  across nursery collections. }
{$mode delphiunicode}
{$H+}
{$modeswitch advancedrecords}
{$POINTERMATH ON}
{$IFDEF PRODUCTION}
  {$optimization autoInline}
  {$OPTIMIZATION NOFASTMATH}
  {$overflowchecks off}
  {$rangechecks off}
  {$S-}
  {$OBJECTCHECKS OFF}
  {$C-}
{$ELSE}
  {$overflowchecks on}
  {$rangechecks on}
  {$S+}
  {$OBJECTCHECKS ON}
  {$C+}
{$ENDIF}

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

function TaktRequireStringValue(const AValue: TValue;
  const AContext: UnicodeString; const AMaxBytes: Integer;
  out AText: UTF8String): Boolean;
var
  RawStr: PStr;
  TextWide: UnicodeString;
begin
  AText := '';
  if not IsString(AValue) then
    Exit(ThrowTypeError(AContext + ' must be a string'));
  RawStr := StrOf(AValue);
  // Every UTF-16 code unit encodes to at least 1 UTF-8 byte (surrogate pairs
  // are 2 UTF-16 units -> 4 UTF-8 bytes), so code-unit length > AMaxBytes
  // strictly guarantees UTF-8 byte length > AMaxBytes without allocating.
  if (AMaxBytes > 0) and (RawStr^.Len > AMaxBytes) then
    Exit(ThrowError('RangeError', AContext + ' length exceeds limit of ' +
      UnicodeString(IntToStr(AMaxBytes)) + ' bytes'));
  TextWide := StrToUnicode(RawStr);
  AText := TaktUnicodeToUTF8(TextWide);
  if (AMaxBytes > 0) and (Length(AText) > AMaxBytes) then
    Exit(ThrowError('RangeError', AContext + ' length ' +
      UnicodeString(IntToStr(Length(AText))) + ' bytes exceeds limit of ' +
      UnicodeString(IntToStr(AMaxBytes)) + ' bytes'));
  Result := True;
end;

function ReadOptionalStringProp(const AObjSlot: Integer;
  const APropName, AContext: UnicodeString; const AMaxBytes: Integer;
  out AText: UTF8String): Boolean;
var
  Val: TValue;
begin
  AText := '';
  if not GetV(RootAt(AObjSlot), AtomOf(APropName), Val) then
    Exit(False);
  if IsNullish(Val) then
    Exit(True);
  Result := TaktRequireStringValue(Val, AContext + '.' + APropName, AMaxBytes,
    AText);
end;

function ParseOptionEntry(const AElem: TValue; const AContext: UnicodeString;
  const AMaxOptionBytes: Integer; out AOption: TTaktOption): Boolean;
var
  ElemSlot: Integer;
  KeyVal: TValue;
begin
  AOption := Default(TTaktOption);
  if IsString(AElem) then
    Exit(TaktRequireStringValue(AElem, AContext, AMaxOptionBytes, AOption.Key));
  if not IsPlainObjectValue(AElem) then
    Exit(ThrowTypeError(AContext +
      ' must be a string or { key, description } object'));

  ElemSlot := TempTop;
  PushRoot(AElem);
  try
    if not GetV(RootAt(ElemSlot), AtomOf('key'), KeyVal) then
      Exit(False);
    if not TaktRequireStringValue(KeyVal, AContext + '.key', AMaxOptionBytes,
      AOption.Key) then
      Exit(False);
    Result := ReadOptionalStringProp(ElemSlot, 'description', AContext,
      AMaxOptionBytes, AOption.Description);
  finally
    PopRoots(TempTop - ElemSlot);
  end;
end;

function ParseOptionsArray(const AArrSlot: Integer;
  const AContext: UnicodeString; const ALimits: TTaktGocciaLimits;
  out AOptions: TTaktOptionArray): Boolean;
var
  Count64: Int64;
  Count: Integer;
  I: Integer;
  Elem: TValue;
begin
  AOptions := nil;
  Count64 := ArrayLength(ObjOf(RootAt(AArrSlot)));
  if (Count64 < 0) or (Count64 > ALimits.MaxOptionsPerQuestion) then
    Exit(ThrowError('RangeError', AContext + ' count ' +
      UnicodeString(IntToStr(Count64)) + ' exceeds limit of ' +
      UnicodeString(IntToStr(ALimits.MaxOptionsPerQuestion))));

  Count := Integer(Count64);
  SetLength(AOptions, Count);
  for I := 0 to Count - 1 do
  begin
    if not GetElemV(RootAt(AArrSlot), MkInt(I), Elem) then
      Exit(False);
    if not ParseOptionEntry(Elem,
      AContext + '[' + UnicodeString(IntToStr(I)) + ']',
      ALimits.MaxOptionBytes, AOptions[I]) then
      Exit(False);
  end;
  Result := True;
end;

function ParseOptionsObject(const AObjSlot: Integer;
  const AContext: UnicodeString; const ALimits: TTaktGocciaLimits;
  out AOptions: TTaktOptionArray): Boolean;
var
  Base: Integer;
  KeysVal: TValue;
  KeysSlot: Integer;
  KeyCount: Integer;
  I: Integer;
  KeyVal: TValue;
  KeyName: UnicodeString;
  PropVal: TValue;
begin
  AOptions := nil;
  Base := TempTop;
  try
    if not OwnKeys(ObjOf(RootAt(AObjSlot)), True, KeysVal) then
      Exit(False);
    KeysSlot := TempTop;
    PushRoot(KeysVal);
    KeyCount := ArrayLen(ObjOf(RootAt(KeysSlot)));
    if KeyCount > ALimits.MaxOptionsPerQuestion then
      Exit(ThrowError('RangeError', AContext + ' count ' +
        UnicodeString(IntToStr(KeyCount)) + ' exceeds limit of ' +
        UnicodeString(IntToStr(ALimits.MaxOptionsPerQuestion))));

    SetLength(AOptions, KeyCount);
    for I := 0 to KeyCount - 1 do
    begin
      if not GetElemV(RootAt(KeysSlot), MkInt(I), KeyVal) then
        Exit(False);
      if not TaktRequireStringValue(KeyVal, AContext + ' key',
        ALimits.MaxOptionBytes, AOptions[I].Key) then
        Exit(False);
      KeyName := StrToUnicode(StrOf(KeyVal));
      if not GetV(RootAt(AObjSlot), AtomOf(KeyName), PropVal) then
        Exit(False);
      if IsNullish(PropVal) then
        AOptions[I].Description := ''
      else if not TaktRequireStringValue(PropVal, AContext + '.' + KeyName,
        ALimits.MaxOptionBytes, AOptions[I].Description) then
        Exit(False);
    end;
    Result := True;
  finally
    PopRoots(TempTop - Base);
  end;
end;

function ReadQuestionOptionsProp(const AObjSlot: Integer;
  const AKind: TTaktQuestionKind; out AOptionsVal: TValue): Boolean;
begin
  if not GetV(RootAt(AObjSlot), AtomOf('options'), AOptionsVal) then
    Exit(False);
  if IsNullish(AOptionsVal) then
    if not GetV(RootAt(AObjSlot), AtomOf('criteria'), AOptionsVal) then
      Exit(False);
  if IsNullish(AOptionsVal) and (AKind = tqkScore) then
    if not GetV(RootAt(AObjSlot), AtomOf('levels'), AOptionsVal) then
      Exit(False);
  Result := True;
end;

procedure NormalizeScoreOptions(var AOptions: TTaktOptionArray);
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

function ParseQuestionOptionsValue(const AOptionsVal: TValue;
  const AKind: TTaktQuestionKind; const AContext: UnicodeString;
  const ALimits: TTaktGocciaLimits; out AOptions: TTaktOptionArray): Boolean;
var
  OptionsSlot: Integer;
begin
  AOptions := nil;
  if IsNullish(AOptionsVal) then
    Exit(True);

  OptionsSlot := TempTop;
  PushRoot(AOptionsVal);
  try
    if TaktIsJSArray(RootAt(OptionsSlot)) then
    begin
      if not ParseOptionsArray(OptionsSlot, AContext, ALimits, AOptions) then
        Exit(False);
      if AKind = tqkScore then
        NormalizeScoreOptions(AOptions);
      Exit(True);
    end;
    if IsObject(RootAt(OptionsSlot)) then
      Exit(ParseOptionsObject(OptionsSlot, AContext, ALimits, AOptions));
    Result := ThrowTypeError(AContext + ' must be an array or object');
  finally
    PopRoots(TempTop - OptionsSlot);
  end;
end;

function ParseSingleQuestion(const AId: UTF8String; const AObjSlot: Integer;
  const ALimits: TTaktGocciaLimits; out AQuestion: TTaktQuestion): Boolean;
var
  KindVal: TValue;
  KindText: UTF8String;
  InstrVal: TValue;
  OptionsVal: TValue;
  ContextLabel: UnicodeString;
  FalseDesc: UTF8String;
  TrueDesc: UTF8String;
begin
  AQuestion := Default(TTaktQuestion);
  AQuestion.Id := AId;
  ContextLabel := 'question "' + TaktUTF8ToUnicode(AId) + '"';

  if not GetV(RootAt(AObjSlot), AtomOf('type'), KindVal) then
    Exit(False);
  if IsNullish(KindVal) then
    if not GetV(RootAt(AObjSlot), AtomOf('kind'), KindVal) then
      Exit(False);
  if not TaktRequireStringValue(KindVal, ContextLabel + '.type', 32,
    KindText) then
    Exit(False);
  if not TryParseTaktQuestionKind(KindText, AQuestion.Kind) then
    Exit(ThrowError('RangeError', 'Unsupported question type "' +
      TaktUTF8ToUnicode(KindText) + '" (expected choice, score, or noul)'));

  if not GetV(RootAt(AObjSlot), AtomOf('instructions'), InstrVal) then
    Exit(False);
  if not TaktRequireStringValue(InstrVal, ContextLabel + '.instructions',
    ALimits.MaxInstructionsBytes, AQuestion.Instructions) then
    Exit(False);

  if not ReadQuestionOptionsProp(AObjSlot, AQuestion.Kind, OptionsVal) then
    Exit(False);
  if not ParseQuestionOptionsValue(OptionsVal, AQuestion.Kind,
    ContextLabel + '.options', ALimits, AQuestion.Options) then
    Exit(False);

  if (AQuestion.Kind = tqkNoul) and (Length(AQuestion.Options) = 0) then
  begin
    if not ReadOptionalStringProp(AObjSlot, 'falseDescription', ContextLabel,
      ALimits.MaxOptionBytes, FalseDesc) then
      Exit(False);
    if not ReadOptionalStringProp(AObjSlot, 'trueDescription', ContextLabel,
      ALimits.MaxOptionBytes, TrueDesc) then
      Exit(False);
    AQuestion := TaktCreateNoulQuestion(AQuestion.Id, AQuestion.Instructions,
      FalseDesc, TrueDesc);
  end;
  Result := True;
end;

function ParseQuestionsArray(const AValueSlot: Integer;
  const ALimits: TTaktGocciaLimits; out AQuestions: TTaktQuestionArray): Boolean;
var
  Count64: Int64;
  Count: Integer;
  I: Integer;
  Elem: TValue;
  ElemSlot: Integer;
  QuestionId: UTF8String;
begin
  AQuestions := nil;
  Count64 := ArrayLength(ObjOf(RootAt(AValueSlot)));
  if (Count64 < 0) or (Count64 > ALimits.MaxQuestions) then
    Exit(ThrowError('RangeError', 'Question count ' +
      UnicodeString(IntToStr(Count64)) + ' exceeds limit of ' +
      UnicodeString(IntToStr(ALimits.MaxQuestions))));

  Count := Integer(Count64);
  SetLength(AQuestions, Count);
  for I := 0 to Count - 1 do
  begin
    if not GetElemV(RootAt(AValueSlot), MkInt(I), Elem) then
      Exit(False);
    if not IsPlainObjectValue(Elem) then
      Exit(ThrowTypeError('questions[' + UnicodeString(IntToStr(I)) +
        '] must be an object'));
    ElemSlot := TempTop;
    PushRoot(Elem);
    try
      if not ReadOptionalStringProp(ElemSlot, 'id',
        'questions[' + UnicodeString(IntToStr(I)) + ']', 256, QuestionId) then
        Exit(False);
      if QuestionId = '' then
        QuestionId := UTF8String('q' + IntToStr(I));
      if not ParseSingleQuestion(QuestionId, ElemSlot, ALimits,
        AQuestions[I]) then
        Exit(False);
    finally
      PopRoots(TempTop - ElemSlot);
    end;
  end;
  Result := True;
end;

function ParseQuestionsObject(const AValueSlot: Integer;
  const ALimits: TTaktGocciaLimits; out AQuestions: TTaktQuestionArray): Boolean;
var
  Base: Integer;
  KeysVal: TValue;
  KeysSlot: Integer;
  Count: Integer;
  I: Integer;
  KeyVal: TValue;
  KeyName: UnicodeString;
  Elem: TValue;
  ElemSlot: Integer;
begin
  AQuestions := nil;
  Base := TempTop;
  try
    if not OwnKeys(ObjOf(RootAt(AValueSlot)), True, KeysVal) then
      Exit(False);
    KeysSlot := TempTop;
    PushRoot(KeysVal);
    Count := ArrayLen(ObjOf(RootAt(KeysSlot)));
    if Count > ALimits.MaxQuestions then
      Exit(ThrowError('RangeError', 'Question count ' +
        UnicodeString(IntToStr(Count)) + ' exceeds limit of ' +
        UnicodeString(IntToStr(ALimits.MaxQuestions))));

    SetLength(AQuestions, Count);
    for I := 0 to Count - 1 do
    begin
      if not GetElemV(RootAt(KeysSlot), MkInt(I), KeyVal) then
        Exit(False);
      KeyName := StrToUnicode(StrOf(KeyVal));
      if not GetV(RootAt(AValueSlot), AtomOf(KeyName), Elem) then
        Exit(False);
      if not IsPlainObjectValue(Elem) then
        Exit(ThrowTypeError('questions.' + KeyName + ' must be an object'));
      ElemSlot := TempTop;
      PushRoot(Elem);
      try
        if not ParseSingleQuestion(TaktUnicodeToUTF8(KeyName), ElemSlot,
          ALimits, AQuestions[I]) then
          Exit(False);
      finally
        PopRoots(TempTop - ElemSlot);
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
  Count64: Int64;
  Count: Integer;
  I: Integer;
  Elem: TValue;
  ElemSlot: Integer;
  StateVal: TValue;
  QuestionsVal: TValue;
  QuestionsSlot: Integer;
begin
  AItems := nil;
  Count64 := ArrayLength(ObjOf(RootAt(AItemsSlot)));
  if (Count64 < 0) or (Count64 > ALimits.MaxBatchItems) then
    Exit(ThrowError('RangeError', 'Batch item count ' +
      UnicodeString(IntToStr(Count64)) + ' exceeds limit of ' +
      UnicodeString(IntToStr(ALimits.MaxBatchItems))));

  Count := Integer(Count64);
  SetLength(AItems, Count);
  for I := 0 to Count - 1 do
  begin
    if not GetElemV(RootAt(AItemsSlot), MkInt(I), Elem) then
      Exit(False);
    if not IsPlainObjectValue(Elem) then
      Exit(ThrowTypeError('items[' + UnicodeString(IntToStr(I)) +
        '] must be an object'));
    ElemSlot := TempTop;
    PushRoot(Elem);
    try
      if not GetV(RootAt(ElemSlot), AtomOf('state'), StateVal) then
        Exit(False);
      if not TaktRequireStringValue(StateVal,
        'items[' + UnicodeString(IntToStr(I)) + '].state',
        ALimits.MaxStateBytes, AItems[I].State) then
        Exit(False);
      if not GetV(RootAt(ElemSlot), AtomOf('questions'), QuestionsVal) then
        Exit(False);
      QuestionsSlot := TempTop;
      PushRoot(QuestionsVal);
      if not TaktParseQuestionsValue(QuestionsSlot, ALimits,
        AItems[I].Questions) then
        Exit(False);
    finally
      PopRoots(TempTop - ElemSlot);
    end;
  end;
  Result := True;
end;

procedure TaktSetOwnProp(const AObjSlot: Integer; const AName: UnicodeString;
  const AVal: TValue);
var
  ValSlot: Integer;
begin
  ValSlot := TempTop;
  PushRoot(AVal);
  try
    DefineOwn(RootAt(AObjSlot), AtomOf(AName), RootAt(ValSlot), pfDefault);
  finally
    PopRoots(TempTop - ValSlot);
  end;
end;

procedure TaktSetOwnStringProp(const AObjSlot: Integer;
  const AName: UnicodeString; const AText: UTF8String);
var
  ValSlot: Integer;
begin
  ValSlot := TempTop;
  PushRoot(StrFromUnicode(TaktUTF8ToUnicode(AText)));
  try
    DefineOwn(RootAt(AObjSlot), AtomOf(AName), RootAt(ValSlot), pfDefault);
  finally
    PopRoots(TempTop - ValSlot);
  end;
end;

function BuildAnswerValue(const AAnswer: TTaktAnswer): TValue;
var
  Base: Integer;
  ObjSlot: Integer;
  ProbsSlot: Integer;
  I: Integer;
begin
  Base := TempTop;
  try
    ObjSlot := TempTop;
    PushRoot(MkPtr(NewPlainObject(ObjectProto, 8)));

    TaktSetOwnStringProp(ObjSlot, 'id', AAnswer.QuestionId);
    TaktSetOwnStringProp(ObjSlot, 'type',
      TaktQuestionKindToString(AAnswer.Kind));

    case AAnswer.Kind of
      tqkChoice:
        TaktSetOwnStringProp(ObjSlot, 'choice', AAnswer.ChoiceKey);
      tqkScore:
        TaktSetOwnProp(ObjSlot, 'score', MkNumber(AAnswer.ScoreValue));
      tqkNoul:
        begin
          TaktSetOwnProp(ObjSlot, 'value', MkBool(AAnswer.NoulValue));
          TaktSetOwnProp(ObjSlot, 'probability',
            MkNumber(AAnswer.NoulProbability));
        end;
    end;

    TaktSetOwnProp(ObjSlot, 'confidence', MkNumber(AAnswer.Confidence));
    if AAnswer.ActProbability >= 0.0 then
      TaktSetOwnProp(ObjSlot, 'actProbability',
        MkNumber(AAnswer.ActProbability));

    ProbsSlot := TempTop;
    PushRoot(MkPtr(NewPlainObject(ObjectProto, Length(AAnswer.Probabilities))));
    for I := 0 to High(AAnswer.Probabilities) do
      TaktSetOwnProp(ProbsSlot, TaktUTF8ToUnicode(AAnswer.Probabilities[I].Key),
        MkNumber(AAnswer.Probabilities[I].Probability));
    TaktSetOwnProp(ObjSlot, 'probabilities', RootAt(ProbsSlot));

    Result := RootAt(ObjSlot);
  finally
    PopRoots(TempTop - Base);
  end;
end;

function TaktBuildDecisionResultValue(
  const AResult: TTaktDecisionResult): TValue;
var
  Base: Integer;
  ObjSlot: Integer;
  AnswersSlot: Integer;
  UsageSlot: Integer;
  AnsSlot: Integer;
  I: Integer;
begin
  Base := TempTop;
  try
    ObjSlot := TempTop;
    PushRoot(MkPtr(NewPlainObject(ObjectProto, 5)));

    TaktSetOwnProp(ObjSlot, 'ok', MkBool(AResult.Ok));
    if AResult.ErrorMessage <> '' then
      TaktSetOwnStringProp(ObjSlot, 'error', AResult.ErrorMessage);
    TaktSetOwnStringProp(ObjSlot, 'model', AResult.ModelName);

    AnswersSlot := TempTop;
    PushRoot(MkPtr(NewPlainObject(ObjectProto, Length(AResult.Answers))));
    for I := 0 to High(AResult.Answers) do
    begin
      AnsSlot := TempTop;
      PushRoot(BuildAnswerValue(AResult.Answers[I]));
      try
        DefineOwn(RootAt(AnswersSlot),
          AtomOf(TaktUTF8ToUnicode(AResult.Answers[I].QuestionId)),
          RootAt(AnsSlot), pfDefault);
      finally
        PopRoots(TempTop - AnsSlot);
      end;
    end;
    TaktSetOwnProp(ObjSlot, 'answers', RootAt(AnswersSlot));

    UsageSlot := TempTop;
    PushRoot(MkPtr(NewPlainObject(ObjectProto, 3)));
    TaktSetOwnProp(UsageSlot, 'inputTokens', MkInt(AResult.Usage.InputTokens));
    TaktSetOwnProp(UsageSlot, 'outputTokens',
      MkInt(AResult.Usage.OutputTokens));
    TaktSetOwnProp(UsageSlot, 'latencyMs', MkNumber(AResult.Usage.LatencyMs));
    TaktSetOwnProp(ObjSlot, 'usage', RootAt(UsageSlot));

    Result := RootAt(ObjSlot);
  finally
    PopRoots(TempTop - Base);
  end;
end;

function TaktBuildBatchResultValue(const AResult: TTaktBatchResult): TValue;
var
  Base: Integer;
  ObjSlot: Integer;
  ArrSlot: Integer;
  ItemSlot: Integer;
  I: Integer;
begin
  Base := TempTop;
  try
    ObjSlot := TempTop;
    PushRoot(MkPtr(NewPlainObject(ObjectProto, 4)));

    TaktSetOwnProp(ObjSlot, 'ok', MkBool(AResult.Ok));
    if AResult.ErrorMessage <> '' then
      TaktSetOwnStringProp(ObjSlot, 'error', AResult.ErrorMessage);
    TaktSetOwnProp(ObjSlot, 'totalLatencyMs', MkNumber(AResult.TotalLatencyMs));

    ArrSlot := TempTop;
    PushRoot(MkPtr(NewArray(0, Length(AResult.Results))));
    for I := 0 to High(AResult.Results) do
    begin
      ItemSlot := TempTop;
      PushRoot(TaktBuildDecisionResultValue(AResult.Results[I]));
      try
        ArrayPush(ObjOf(RootAt(ArrSlot)), RootAt(ItemSlot));
      finally
        PopRoots(TempTop - ItemSlot);
      end;
    end;
    TaktSetOwnProp(ObjSlot, 'results', RootAt(ArrSlot));

    Result := RootAt(ObjSlot);
  finally
    PopRoots(TempTop - Base);
  end;
end;

function TaktBuildModelInfoValue(const AInfo: TTaktModelInfo): TValue;
var
  Base: Integer;
  ObjSlot: Integer;
begin
  Base := TempTop;
  try
    ObjSlot := TempTop;
    PushRoot(MkPtr(NewPlainObject(ObjectProto, 9)));

    TaktSetOwnStringProp(ObjSlot, 'name', AInfo.Name);
    TaktSetOwnStringProp(ObjSlot, 'architecture', AInfo.Architecture);
    TaktSetOwnStringProp(ObjSlot, 'backend', AInfo.Backend);
    TaktSetOwnProp(ObjSlot, 'parameterCount', MkNumber(AInfo.ParameterCount));
    TaktSetOwnProp(ObjSlot, 'layerCount', MkInt(AInfo.LayerCount));
    TaktSetOwnProp(ObjSlot, 'hiddenSize', MkInt(AInfo.HiddenSize));
    TaktSetOwnProp(ObjSlot, 'maxSequenceLength',
      MkInt(AInfo.MaxSequenceLength));
    TaktSetOwnStringProp(ObjSlot, 'quantization', AInfo.Quantization);
    TaktSetOwnProp(ObjSlot, 'residentBytes', MkNumber(AInfo.ResidentBytes));

    Result := RootAt(ObjSlot);
  finally
    PopRoots(TempTop - Base);
  end;
end;

function TaktBuildLimitsValue(const ALimits: TTaktGocciaLimits): TValue;
var
  Base: Integer;
  ObjSlot: Integer;
begin
  Base := TempTop;
  try
    ObjSlot := TempTop;
    PushRoot(MkPtr(NewPlainObject(ObjectProto, 8)));

    TaktSetOwnProp(ObjSlot, 'maxCalls', MkInt(ALimits.MaxCalls));
    TaktSetOwnProp(ObjSlot, 'maxStateBytes', MkInt(ALimits.MaxStateBytes));
    TaktSetOwnProp(ObjSlot, 'maxQuestions', MkInt(ALimits.MaxQuestions));
    TaktSetOwnProp(ObjSlot, 'maxOptionsPerQuestion',
      MkInt(ALimits.MaxOptionsPerQuestion));
    TaktSetOwnProp(ObjSlot, 'maxInstructionsBytes',
      MkInt(ALimits.MaxInstructionsBytes));
    TaktSetOwnProp(ObjSlot, 'maxOptionBytes', MkInt(ALimits.MaxOptionBytes));
    TaktSetOwnProp(ObjSlot, 'maxBatchItems', MkInt(ALimits.MaxBatchItems));
    TaktSetOwnProp(ObjSlot, 'allowBatch', MkBool(ALimits.AllowBatch));

    Result := RootAt(ObjSlot);
  finally
    PopRoots(TempTop - Base);
  end;
end;

end.
