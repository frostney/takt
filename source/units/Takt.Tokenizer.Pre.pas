unit Takt.Tokenizer.Pre;

{$I Takt.Shared.inc}

interface

uses
  Takt.GGUF;

function TaktEncodeCodePointUTF8(const ACodePoint: UInt32): UTF8String;
function TaktSplitGPT2PreTokens(const AText: UTF8String): TUTF8StringArray;

implementation

function TaktEncodeCodePointUTF8(const ACodePoint: UInt32): UTF8String;
begin
  if ACodePoint < $80 then
    Result := UTF8String(AnsiChar(ACodePoint))
  else if ACodePoint < $800 then
    Result := UTF8String(AnsiChar($C0 or (ACodePoint shr 6))) +
      UTF8String(AnsiChar($80 or (ACodePoint and $3F)))
  else if ACodePoint < $10000 then
    Result := UTF8String(AnsiChar($E0 or (ACodePoint shr 12))) +
      UTF8String(AnsiChar($80 or ((ACodePoint shr 6) and $3F))) +
      UTF8String(AnsiChar($80 or (ACodePoint and $3F)))
  else
    Result := UTF8String(AnsiChar($F0 or (ACodePoint shr 18))) +
      UTF8String(AnsiChar($80 or ((ACodePoint shr 12) and $3F))) +
      UTF8String(AnsiChar($80 or ((ACodePoint shr 6) and $3F))) +
      UTF8String(AnsiChar($80 or (ACodePoint and $3F)));
end;

function NextUTF8CodePoint(const AText: UTF8String; const APosition: Integer;
  out ACodePoint: UInt32; out AByteLen: Integer): Boolean;
var
  FirstByte: Byte;
  TotalLen: Integer;
begin
  TotalLen := Length(AText);
  if APosition > TotalLen then
  begin
    ACodePoint := 0;
    AByteLen := 0;
    Exit(False);
  end;
  FirstByte := Byte(AText[APosition]);
  if (FirstByte and $80) = 0 then
  begin
    ACodePoint := FirstByte;
    AByteLen := 1;
  end
  else if ((FirstByte and $E0) = $C0) and (APosition + 1 <= TotalLen) then
  begin
    ACodePoint := ((FirstByte and $1F) shl 6) or
      (Byte(AText[APosition + 1]) and $3F);
    AByteLen := 2;
  end
  else if ((FirstByte and $F0) = $E0) and (APosition + 2 <= TotalLen) then
  begin
    ACodePoint := ((FirstByte and $0F) shl 12) or
      ((Byte(AText[APosition + 1]) and $3F) shl 6) or
      (Byte(AText[APosition + 2]) and $3F);
    AByteLen := 3;
  end
  else if ((FirstByte and $F8) = $F0) and (APosition + 3 <= TotalLen) then
  begin
    ACodePoint := ((FirstByte and $07) shl 18) or
      ((Byte(AText[APosition + 1]) and $3F) shl 12) or
      ((Byte(AText[APosition + 2]) and $3F) shl 6) or
      (Byte(AText[APosition + 3]) and $3F);
    AByteLen := 4;
  end
  else
  begin
    ACodePoint := FirstByte;
    AByteLen := 1;
  end;
  Result := True;
end;

function IsWhitespaceCodePoint(const ACodePoint: UInt32): Boolean; inline;
begin
  Result := (ACodePoint = $20) or (ACodePoint = $09) or (ACodePoint = $0A) or
    (ACodePoint = $0D) or (ACodePoint = $0B) or (ACodePoint = $0C) or
    (ACodePoint = $A0);
end;

function IsLetterCodePoint(const ACodePoint: UInt32): Boolean; inline;
begin
  if ((ACodePoint >= Ord('A')) and (ACodePoint <= Ord('Z'))) or
    ((ACodePoint >= Ord('a')) and (ACodePoint <= Ord('z'))) then
    Exit(True);
  if (ACodePoint >= $C0) and (ACodePoint <= $02AF) and
    (ACodePoint <> $D7) and (ACodePoint <> $F7) then
    Exit(True);
  Result := (ACodePoint >= $0370) and (ACodePoint < $2000);
end;

function IsDigitCodePoint(const ACodePoint: UInt32): Boolean; inline;
begin
  Result := (ACodePoint >= Ord('0')) and (ACodePoint <= Ord('9'));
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
  StepLen: Integer;
  Matches: Boolean;
begin
  Cursor := AStart;
  while NextUTF8CodePoint(AText, Cursor, CodePoint, StepLen) do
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
    Inc(Cursor, StepLen);
  end;
  Result := Cursor;
end;

function ScanWhitespaceRun(const AText: UTF8String;
  const AStart: Integer): Integer;
var
  Cursor: Integer;
  LastStart: Integer;
  CodePoint: UInt32;
  StepLen: Integer;
begin
  Cursor := AStart;
  LastStart := AStart;
  while NextUTF8CodePoint(AText, Cursor, CodePoint, StepLen) and
    IsWhitespaceCodePoint(CodePoint) do
  begin
    LastStart := Cursor;
    Inc(Cursor, StepLen);
  end;
  if (Cursor <= Length(AText)) and (LastStart > AStart) and
    (AText[LastStart] = ' ') then
    Exit(LastStart);
  Result := Cursor;
end;

function TaktSplitGPT2PreTokens(const AText: UTF8String): TUTF8StringArray;
var
  Position: Integer;
  TotalLen: Integer;
  Count: Integer;
  ContractLen: Integer;
  NextPos: Integer;
  CodePoint: UInt32;
  StepLen: Integer;
  ScanStart: Integer;
begin
  SetLength(Result, 0);
  Count := 0;
  Position := 1;
  TotalLen := Length(AText);

  while Position <= TotalLen do
  begin
    ContractLen := MatchContraction(AText, Position);
    if ContractLen > 0 then
      NextPos := Position + ContractLen
    else
    begin
      ScanStart := Position;
      if (AText[Position] = ' ') and (Position < TotalLen) then
      begin
        NextUTF8CodePoint(AText, Position + 1, CodePoint, StepLen);
        if not IsWhitespaceCodePoint(CodePoint) then
          ScanStart := Position + 1;
      end;

      NextUTF8CodePoint(AText, ScanStart, CodePoint, StepLen);
      if IsLetterCodePoint(CodePoint) then
        NextPos := ScanClassRun(AText, ScanStart, 0)
      else if IsDigitCodePoint(CodePoint) then
        NextPos := ScanClassRun(AText, ScanStart, 1)
      else if not IsWhitespaceCodePoint(CodePoint) then
        NextPos := ScanClassRun(AText, ScanStart, 2)
      else
        NextPos := ScanWhitespaceRun(AText, Position);
    end;

    if NextPos <= Position then
      NextPos := Position + 1;

    SetLength(Result, Count + 1);
    Result[Count] := Copy(AText, Position, NextPos - Position);
    Inc(Count);
    Position := NextPos;
  end;
end;

end.
