unit Takt.Tokenizer.Pre;

{$I Takt.Shared.inc}

interface

uses
  Takt.GGUF;

function TaktEncodeCodePointUTF8(const ACodePoint: UInt32): UTF8String;
function TaktSplitGPT2PreTokens(const AText: UTF8String): TUTF8StringArray;

implementation

type
  TCodePointRange = record
    First: UInt32;
    Last: UInt32;
  end;

const
  // Major Unicode \p{L} letter ranges covering Latin, Greek, Cyrillic, Hebrew,
  // Arabic, Devanagari, Hangul, Hiragana, Katakana, and CJK Unified Ideographs.
  LETTER_RANGES: array[0..16] of TCodePointRange = (
    (First: $0041; Last: $005A),
    (First: $0061; Last: $007A),
    (First: $00C0; Last: $00D6),
    (First: $00D8; Last: $00F6),
    (First: $00F8; Last: $02AF),
    (First: $0370; Last: $03FF),
    (First: $0400; Last: $052F),
    (First: $05D0; Last: $05EA),
    (First: $0620; Last: $064A),
    (First: $0904; Last: $0939),
    (First: $1E00; Last: $1EFF),
    (First: $3041; Last: $3096),
    (First: $30A1; Last: $30FA),
    (First: $3400; Last: $4DBF),
    (First: $4E00; Last: $9FFF),
    (First: $AC00; Last: $D7A3),
    (First: $F900; Last: $FAFF)
  );

function TaktEncodeCodePointUTF8(const ACodePoint: UInt32): UTF8String;
begin
  Result := '';
  if ACodePoint < $80 then
  begin
    SetLength(Result, 1);
    Result[1] := AnsiChar(ACodePoint);
  end
  else if ACodePoint < $800 then
  begin
    SetLength(Result, 2);
    Result[1] := AnsiChar($C0 or (ACodePoint shr 6));
    Result[2] := AnsiChar($80 or (ACodePoint and $3F));
  end
  else if ACodePoint < $10000 then
  begin
    SetLength(Result, 3);
    Result[1] := AnsiChar($E0 or (ACodePoint shr 12));
    Result[2] := AnsiChar($80 or ((ACodePoint shr 6) and $3F));
    Result[3] := AnsiChar($80 or (ACodePoint and $3F));
  end
  else
  begin
    SetLength(Result, 4);
    Result[1] := AnsiChar($F0 or (ACodePoint shr 18));
    Result[2] := AnsiChar($80 or ((ACodePoint shr 12) and $3F));
    Result[3] := AnsiChar($80 or ((ACodePoint shr 6) and $3F));
    Result[4] := AnsiChar($80 or (ACodePoint and $3F));
  end;
end;

function NextUTF8CodePoint(const AText: UTF8String; const APosition: Integer;
  out ACodePoint: UInt32; out AByteLength: Integer): Boolean;
var
  FirstByte: Byte;
  TotalLength: Integer;
begin
  TotalLength := Length(AText);
  if APosition > TotalLength then
  begin
    ACodePoint := 0;
    AByteLength := 0;
    Exit(False);
  end;
  FirstByte := Byte(AText[APosition]);
  if (FirstByte and $80) = 0 then
  begin
    ACodePoint := FirstByte;
    AByteLength := 1;
  end
  else if ((FirstByte and $E0) = $C0) and (APosition + 1 <= TotalLength) then
  begin
    ACodePoint := ((FirstByte and $1F) shl 6) or
      (Byte(AText[APosition + 1]) and $3F);
    AByteLength := 2;
  end
  else if ((FirstByte and $F0) = $E0) and (APosition + 2 <= TotalLength) then
  begin
    ACodePoint := ((FirstByte and $0F) shl 12) or
      ((Byte(AText[APosition + 1]) and $3F) shl 6) or
      (Byte(AText[APosition + 2]) and $3F);
    AByteLength := 3;
  end
  else if ((FirstByte and $F8) = $F0) and (APosition + 3 <= TotalLength) then
  begin
    ACodePoint := ((FirstByte and $07) shl 18) or
      ((Byte(AText[APosition + 1]) and $3F) shl 12) or
      ((Byte(AText[APosition + 2]) and $3F) shl 6) or
      (Byte(AText[APosition + 3]) and $3F);
    AByteLength := 4;
  end
  else
  begin
    ACodePoint := FirstByte;
    AByteLength := 1;
  end;
  Result := True;
end;

function IsWhitespaceCodePoint(const ACodePoint: UInt32): Boolean; inline;
begin
  Result := (ACodePoint = $20) or (ACodePoint = $09) or (ACodePoint = $0A) or
    (ACodePoint = $0D) or (ACodePoint = $0B) or (ACodePoint = $0C) or
    (ACodePoint = $85) or (ACodePoint = $A0) or
    ((ACodePoint >= $2000) and (ACodePoint <= $200A)) or
    (ACodePoint = $2028) or (ACodePoint = $2029) or
    (ACodePoint = $202F) or (ACodePoint = $205F) or (ACodePoint = $3000);
end;

function IsLetterCodePoint(const ACodePoint: UInt32): Boolean;
var
  LowIndex: Integer;
  HighIndex: Integer;
  MidIndex: Integer;
begin
  LowIndex := 0;
  HighIndex := High(LETTER_RANGES);
  while LowIndex <= HighIndex do
  begin
    MidIndex := (LowIndex + HighIndex) shr 1;
    if ACodePoint < LETTER_RANGES[MidIndex].First then
      HighIndex := MidIndex - 1
    else if ACodePoint > LETTER_RANGES[MidIndex].Last then
      LowIndex := MidIndex + 1
    else
      Exit(True);
  end;
  Result := False;
end;

function IsDigitCodePoint(const ACodePoint: UInt32): Boolean; inline;
begin
  Result := ((ACodePoint >= Ord('0')) and (ACodePoint <= Ord('9'))) or
    ((ACodePoint >= $0660) and (ACodePoint <= $0669)) or
    ((ACodePoint >= $FF10) and (ACodePoint <= $FF19));
end;

function MatchContraction(const AText: UTF8String;
  const APosition: Integer): Integer;
var
  Remaining: Integer;
  SecondChar: AnsiChar;
  ThirdChar: AnsiChar;
begin
  Result := 0;
  Remaining := Length(AText) - APosition + 1;
  if (Remaining < 2) or (AText[APosition] <> '''') then
    Exit;
  SecondChar := AText[APosition + 1];
  if (SecondChar = 's') or (SecondChar = 't') or (SecondChar = 'm') or
    (SecondChar = 'd') then
    Exit(2);
  if Remaining >= 3 then
  begin
    ThirdChar := AText[APosition + 2];
    if ((SecondChar = 'r') and (ThirdChar = 'e')) or
      ((SecondChar = 'v') and (ThirdChar = 'e')) or
      ((SecondChar = 'l') and (ThirdChar = 'l')) then
      Exit(3);
  end;
end;

function ScanClassRun(const AText: UTF8String; const AStart: Integer;
  const AClassKind: Integer): Integer;
var
  Cursor: Integer;
  CodePoint: UInt32;
  StepLength: Integer;
  Matches: Boolean;
begin
  Cursor := AStart;
  while NextUTF8CodePoint(AText, Cursor, CodePoint, StepLength) do
  begin
    case AClassKind of
      0:
        Matches := IsLetterCodePoint(CodePoint);
      1:
        Matches := IsDigitCodePoint(CodePoint);
      2:
        Matches := (not IsWhitespaceCodePoint(CodePoint)) and
          (not IsLetterCodePoint(CodePoint)) and
          (not IsDigitCodePoint(CodePoint));
    else
      Matches := False;
    end;
    if not Matches then
      Break;
    Inc(Cursor, StepLength);
  end;
  Result := Cursor;
end;

function ScanWhitespaceRun(const AText: UTF8String;
  const AStart: Integer): Integer;
var
  Cursor: Integer;
  LastStart: Integer;
  CodePoint: UInt32;
  StepLength: Integer;
begin
  Cursor := AStart;
  LastStart := AStart;
  while NextUTF8CodePoint(AText, Cursor, CodePoint, StepLength) and
    IsWhitespaceCodePoint(CodePoint) do
  begin
    LastStart := Cursor;
    Inc(Cursor, StepLength);
  end;
  // GPT-2 rule `\s+(?!\S)|\s+`: when non-whitespace follows a multi-char
  // whitespace run, always give back the final whitespace character.
  if (Cursor <= Length(AText)) and (LastStart > AStart) then
    Exit(LastStart);
  Result := Cursor;
end;

function TaktSplitGPT2PreTokens(const AText: UTF8String): TUTF8StringArray;
var
  Position: Integer;
  TotalLength: Integer;
  Count: Integer;
  ContractionLength: Integer;
  NextPosition: Integer;
  CodePoint: UInt32;
  StepLength: Integer;
  ScanStart: Integer;
begin
  SetLength(Result, 0);
  Count := 0;
  Position := 1;
  TotalLength := Length(AText);

  while Position <= TotalLength do
  begin
    ContractionLength := MatchContraction(AText, Position);
    if ContractionLength > 0 then
      NextPosition := Position + ContractionLength
    else
    begin
      ScanStart := Position;
      if (AText[Position] = ' ') and (Position < TotalLength) then
      begin
        NextUTF8CodePoint(AText, Position + 1, CodePoint, StepLength);
        if not IsWhitespaceCodePoint(CodePoint) then
          ScanStart := Position + 1;
      end;

      NextUTF8CodePoint(AText, ScanStart, CodePoint, StepLength);
      if IsLetterCodePoint(CodePoint) then
        NextPosition := ScanClassRun(AText, ScanStart, 0)
      else if IsDigitCodePoint(CodePoint) then
        NextPosition := ScanClassRun(AText, ScanStart, 1)
      else if not IsWhitespaceCodePoint(CodePoint) then
        NextPosition := ScanClassRun(AText, ScanStart, 2)
      else
        NextPosition := ScanWhitespaceRun(AText, Position);
    end;

    if NextPosition <= Position then
      NextPosition := Position + 1;

    SetLength(Result, Count + 1);
    Result[Count] := Copy(AText, Position, NextPosition - Position);
    Inc(Count);
    Position := NextPosition;
  end;
end;

end.
