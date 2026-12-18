unit Takt.Laya.Prompt;

{$I Takt.Shared.inc}

interface

uses
  Takt.Engine,
  Takt.GGUF,
  Takt.Tokenizer;

const
  LAYA_DEFAULT_MAX_OPTION_TOKENS = 48;
  LAYA_DEFAULT_MAX_HEAD_TOKENS = 192;
  LAYA_DEFAULT_MAX_SEQ_LENGTH = 8192;

type
  TLayaEncodedQuestion = record
    Tokens: TInt32Array;
    MarkerPositions: TInt32Array;
    QuestionTypeIndex: Integer;
  end;

function TaktBuildLayaSequence(const ATokenizer: TTaktBPETokenizer;
  const AState: UTF8String; const AQuestion: TTaktQuestion;
  const AMaxHeadTokens, AMaxSequenceLength: Integer;
  out AEncoded: TLayaEncodedQuestion;
  out AErrorMessage: UTF8String): Boolean;

implementation

uses
  Math,
  SysUtils;

function SanitizeMaskMarker(const AText, AMaskTokenText: UTF8String): UTF8String;
begin
  if (AMaskTokenText = '') or (Pos(string(AMaskTokenText), string(AText)) = 0) then
    Exit(AText);
  Result := UTF8String(StringReplace(string(AText), string(AMaskTokenText),
    ' ', [rfReplaceAll]));
end;

function FormatOptionText(const AQuestion: TTaktQuestion;
  const AOptionIndex: Integer): UTF8String;
var
  Option: TTaktOption;
begin
  Option := AQuestion.Options[AOptionIndex];
  case AQuestion.Kind of
    tqkChoice:
      if Trim(string(Option.Description)) = '' then
        Result := Option.Key
      else
        Result := Option.Key + ': ' + Option.Description;
    tqkScore:
      Result := UTF8String('level ' + IntToStr(AOptionIndex) + ': ') +
        Option.Description;
    tqkNoul:
      Result := Option.Key + ': ' + Option.Description;
  end;
end;

procedure AppendTokens(var ADestination: TInt32Array;
  const ASource: TInt32Array; const AMaxCount: Integer);
var
  CopyCount: Integer;
  OldLength: Integer;
  I: Integer;
begin
  CopyCount := Min(Length(ASource), AMaxCount);
  if CopyCount <= 0 then
    Exit;
  OldLength := Length(ADestination);
  SetLength(ADestination, OldLength + CopyCount);
  for I := 0 to CopyCount - 1 do
    ADestination[OldLength + I] := ASource[I];
end;

procedure AppendSingleToken(var ADestination: TInt32Array;
  const ATokenId: Int32);
var
  OldLength: Integer;
begin
  OldLength := Length(ADestination);
  SetLength(ADestination, OldLength + 1);
  ADestination[OldLength] := ATokenId;
end;

function TaktBuildLayaSequence(const ATokenizer: TTaktBPETokenizer;
  const AState: UTF8String; const AQuestion: TTaktQuestion;
  const AMaxHeadTokens, AMaxSequenceLength: Integer;
  out AEncoded: TLayaEncodedQuestion;
  out AErrorMessage: UTF8String): Boolean;
var
  Question: TTaktQuestion;
  MaskText: UTF8String;
  HeadText: UTF8String;
  HeadTokens: TInt32Array;
  OptionTokenLists: array of TInt32Array;
  OptionTokens: TInt32Array;
  StateTokens: TInt32Array;
  OptionCount: Integer;
  TotalOptionTokens: Integer;
  MaxPerOption: Integer;
  HeadBudget: Integer;
  StateRoom: Integer;
  I: Integer;
begin
  AEncoded := Default(TLayaEncodedQuestion);
  AErrorMessage := '';
  if not TaktValidateQuestion(AQuestion, AErrorMessage) then
    Exit(False);

  Question := AQuestion;
  if (Question.Kind = tqkNoul) and (Length(Question.Options) = 0) then
    Question := TaktCreateNoulQuestion(Question.Id, Question.Instructions);

  AEncoded.QuestionTypeIndex := Ord(Question.Kind);
  MaskText := ATokenizer.TokenText(ATokenizer.MaskTokenId);

  HeadText := TaktQuestionKindToString(Question.Kind) + ' question: ' +
    SanitizeMaskMarker(Question.Instructions, MaskText);
  HeadTokens := ATokenizer.Encode(HeadText);

  OptionCount := Length(Question.Options);
  SetLength(OptionTokenLists, OptionCount);
  TotalOptionTokens := 0;
  for I := 0 to OptionCount - 1 do
  begin
    OptionTokens := ATokenizer.Encode(' ' +
      SanitizeMaskMarker(FormatOptionText(Question, I), MaskText));
    if Length(OptionTokens) > LAYA_DEFAULT_MAX_OPTION_TOKENS then
      SetLength(OptionTokens, LAYA_DEFAULT_MAX_OPTION_TOKENS);
    SetLength(OptionTokenLists[I], 1 + Length(OptionTokens));
    OptionTokenLists[I][0] := ATokenizer.MaskTokenId;
    if Length(OptionTokens) > 0 then
      Move(OptionTokens[0], OptionTokenLists[I][1],
        Length(OptionTokens) * SizeOf(Int32));
    Inc(TotalOptionTokens, Length(OptionTokenLists[I]));
  end;

  if TotalOptionTokens + 16 > AMaxHeadTokens then
  begin
    MaxPerOption := Max(4, (AMaxHeadTokens - Min(AMaxHeadTokens, 16)) div
      OptionCount);
    TotalOptionTokens := 0;
    for I := 0 to OptionCount - 1 do
    begin
      if Length(OptionTokenLists[I]) > MaxPerOption then
        SetLength(OptionTokenLists[I], MaxPerOption);
      Inc(TotalOptionTokens, Length(OptionTokenLists[I]));
    end;
  end;

  HeadBudget := Max(8, AMaxHeadTokens - Min(AMaxHeadTokens, TotalOptionTokens));

  SetLength(AEncoded.Tokens, 0);
  AppendSingleToken(AEncoded.Tokens, ATokenizer.BosTokenId);
  AppendTokens(AEncoded.Tokens, HeadTokens, HeadBudget);
  AppendSingleToken(AEncoded.Tokens, ATokenizer.SepTokenId);

  SetLength(AEncoded.MarkerPositions, OptionCount);
  for I := 0 to OptionCount - 1 do
  begin
    AEncoded.MarkerPositions[I] := Length(AEncoded.Tokens);
    AppendTokens(AEncoded.Tokens, OptionTokenLists[I],
      Length(OptionTokenLists[I]));
  end;
  AppendSingleToken(AEncoded.Tokens, ATokenizer.SepTokenId);

  if Length(AEncoded.Tokens) >= AMaxSequenceLength then
  begin
    AErrorMessage := 'Options exceed maximum sequence length';
    Exit(False);
  end;

  StateRoom := Max(0, AMaxSequenceLength - Length(AEncoded.Tokens) - 1);
  StateTokens := ATokenizer.Encode(SanitizeMaskMarker(AState, MaskText));
  AppendTokens(AEncoded.Tokens, StateTokens, StateRoom);
  AppendSingleToken(AEncoded.Tokens, ATokenizer.SepTokenId);
  Result := True;
end;

end.
