unit Takt.Tokenizer;

{$I Takt.Shared.inc}

interface

uses
  Generics.Collections,

  Takt.GGUF;

type
  TTaktBPETokenizer = class
  private
    FVocab: TUTF8StringArray;
    FTokenToId: TDictionary<UTF8String, Int32>;
    FMergeRank: TDictionary<UTF8String, Int32>;
    FByteToUTF8: array[0..255] of UTF8String;
    FBosTokenId: Int32;
    FEosTokenId: Int32;
    FSepTokenId: Int32;
    FPadTokenId: Int32;
    FMaskTokenId: Int32;
    FUnknownTokenId: Int32;
    procedure InitByteTable;
    function BytesToBPEUnicode(const AChunk: UTF8String): TUTF8StringArray;
    procedure ApplyMerges(var ASymbols: TUTF8StringArray);
    procedure EmitSymbols(const ASymbols: TUTF8StringArray;
      var AOutput: TInt32Array; var ACount: Integer);
  public
    constructor Create(const AVocab, AMerges: TUTF8StringArray;
      const ABosId, AEosId, ASepId, APadId, AMaskId, AUnknownId: Int32);
    constructor CreateFromGGUF(const AGGUF: TTaktGGUFFile);
    destructor Destroy; override;

    function Encode(const AText: UTF8String): TInt32Array;
    function TryTokenId(const AToken: UTF8String; out AId: Int32): Boolean;
    function TokenText(const AId: Int32): UTF8String;
    function VocabSize: Integer;

    property BosTokenId: Int32 read FBosTokenId;
    property EosTokenId: Int32 read FEosTokenId;
    property SepTokenId: Int32 read FSepTokenId;
    property PadTokenId: Int32 read FPadTokenId;
    property MaskTokenId: Int32 read FMaskTokenId;
    property UnknownTokenId: Int32 read FUnknownTokenId;
  end;

function TaktSplitGPT2PreTokens(const AText: UTF8String): TUTF8StringArray;

implementation

uses
  SysUtils;

function EncodeCodePointUTF8(const ACodePoint: UInt32): UTF8String;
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
  // Latin-1 Supplement / Latin Extended letters (excluding × and ÷)
  if (ACodePoint >= $C0) and (ACodePoint <= $02AF) and
    (ACodePoint <> $D7) and (ACodePoint <> $F7) then
    Exit(True);
  // General Unicode letters (Greek, Cyrillic, CJK, etc.)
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
  // GPT-2 rule: `\s+(?!\S)|\s+` — when non-whitespace follows multiple
  // whitespace chars, leave the last space to attach to the next token.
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

procedure TTaktBPETokenizer.InitByteTable;
var
  B: Integer;
  ExtraCodePoint: UInt32;
  IsDirect: Boolean;
begin
  ExtraCodePoint := 256;
  for B := 0 to 255 do
  begin
    IsDirect := ((B >= 33) and (B <= 126)) or ((B >= 161) and (B <= 172)) or
      ((B >= 174) and (B <= 255));
    if IsDirect then
      FByteToUTF8[B] := EncodeCodePointUTF8(UInt32(B))
    else
    begin
      FByteToUTF8[B] := EncodeCodePointUTF8(ExtraCodePoint);
      Inc(ExtraCodePoint);
    end;
  end;
end;

constructor TTaktBPETokenizer.Create(const AVocab, AMerges: TUTF8StringArray;
  const ABosId, AEosId, ASepId, APadId, AMaskId, AUnknownId: Int32);
var
  I: Integer;
begin
  inherited Create;
  InitByteTable;
  FVocab := AVocab;
  FBosTokenId := ABosId;
  FEosTokenId := AEosId;
  FSepTokenId := ASepId;
  FPadTokenId := APadId;
  FMaskTokenId := AMaskId;
  FUnknownTokenId := AUnknownId;

  FTokenToId := TDictionary<UTF8String, Int32>.Create(Length(AVocab));
  for I := 0 to High(AVocab) do
    FTokenToId.AddOrSetValue(AVocab[I], Int32(I));

  FMergeRank := TDictionary<UTF8String, Int32>.Create(Length(AMerges));
  for I := 0 to High(AMerges) do
    FMergeRank.AddOrSetValue(AMerges[I], Int32(I));
end;

constructor TTaktBPETokenizer.CreateFromGGUF(const AGGUF: TTaktGGUFFile);
var
  Vocab: TUTF8StringArray;
  Merges: TUTF8StringArray;
  BosId: UInt32;
  EosId: UInt32;
  SepId: UInt32;
  PadId: UInt32;
  MaskId: UInt32;
  UnknownId: UInt32;
begin
  if not AGGUF.TryGetStringArray('tokenizer.ggml.tokens', Vocab) then
    raise Exception.Create('GGUF missing tokenizer.ggml.tokens');
  AGGUF.TryGetStringArray('tokenizer.ggml.merges', Merges);

  if not AGGUF.TryGetUInt32('tokenizer.ggml.bos_token_id', BosId) then
    BosId := 0;
  if not AGGUF.TryGetUInt32('tokenizer.ggml.eos_token_id', EosId) then
    EosId := BosId;
  if not AGGUF.TryGetUInt32('tokenizer.ggml.seperator_token_id', SepId) then
    if not AGGUF.TryGetUInt32('tokenizer.ggml.separator_token_id', SepId) then
      SepId := EosId;
  if not AGGUF.TryGetUInt32('tokenizer.ggml.padding_token_id', PadId) then
    PadId := 0;
  if not AGGUF.TryGetUInt32('tokenizer.ggml.mask_token_id', MaskId) then
    MaskId := 0;
  if not AGGUF.TryGetUInt32('tokenizer.ggml.unknown_token_id', UnknownId) then
    UnknownId := 0;

  Create(Vocab, Merges, Int32(BosId), Int32(EosId), Int32(SepId), Int32(PadId),
    Int32(MaskId), Int32(UnknownId));
end;

destructor TTaktBPETokenizer.Destroy;
begin
  FMergeRank.Free;
  FTokenToId.Free;
  inherited Destroy;
end;

function TTaktBPETokenizer.BytesToBPEUnicode(
  const AChunk: UTF8String): TUTF8StringArray;
var
  I: Integer;
begin
  SetLength(Result, Length(AChunk));
  for I := 1 to Length(AChunk) do
    Result[I - 1] := FByteToUTF8[Byte(AChunk[I])];
end;

procedure TTaktBPETokenizer.ApplyMerges(var ASymbols: TUTF8StringArray);
var
  I: Integer;
  BestIndex: Integer;
  BestRank: Int32;
  Rank: Int32;
  PairKey: UTF8String;
  Merged: UTF8String;
  WriteIndex: Integer;
begin
  while Length(ASymbols) >= 2 do
  begin
    BestIndex := -1;
    BestRank := High(Int32);
    for I := 0 to High(ASymbols) - 1 do
    begin
      PairKey := ASymbols[I] + ' ' + ASymbols[I + 1];
      if FMergeRank.TryGetValue(PairKey, Rank) and (Rank < BestRank) then
      begin
        BestRank := Rank;
        BestIndex := I;
      end;
    end;
    if BestIndex < 0 then
      Break;

    Merged := ASymbols[BestIndex] + ASymbols[BestIndex + 1];
    ASymbols[BestIndex] := Merged;
    WriteIndex := BestIndex + 1;
    for I := BestIndex + 2 to High(ASymbols) do
    begin
      ASymbols[WriteIndex] := ASymbols[I];
      Inc(WriteIndex);
    end;
    SetLength(ASymbols, Length(ASymbols) - 1);
  end;
end;

procedure TTaktBPETokenizer.EmitSymbols(const ASymbols: TUTF8StringArray;
  var AOutput: TInt32Array; var ACount: Integer);
var
  I: Integer;
  TokenId: Int32;
begin
  for I := 0 to High(ASymbols) do
  begin
    if not FTokenToId.TryGetValue(ASymbols[I], TokenId) then
      TokenId := FUnknownTokenId;
    if ACount >= Length(AOutput) then
      SetLength(AOutput, (Length(AOutput) + 16) * 2);
    AOutput[ACount] := TokenId;
    Inc(ACount);
  end;
end;

function TTaktBPETokenizer.Encode(const AText: UTF8String): TInt32Array;
var
  PreTokens: TUTF8StringArray;
  Symbols: TUTF8StringArray;
  I: Integer;
  Count: Integer;
begin
  SetLength(Result, 0);
  if AText = '' then
    Exit;

  PreTokens := TaktSplitGPT2PreTokens(AText);
  Count := 0;
  SetLength(Result, Length(PreTokens) * 2);
  for I := 0 to High(PreTokens) do
  begin
    Symbols := BytesToBPEUnicode(PreTokens[I]);
    ApplyMerges(Symbols);
    EmitSymbols(Symbols, Result, Count);
  end;
  SetLength(Result, Count);
end;

function TTaktBPETokenizer.TryTokenId(const AToken: UTF8String;
  out AId: Int32): Boolean;
begin
  Result := FTokenToId.TryGetValue(AToken, AId);
end;

function TTaktBPETokenizer.TokenText(const AId: Int32): UTF8String;
begin
  if (AId >= 0) and (AId < Length(FVocab)) then
    Result := FVocab[AId]
  else
    Result := '';
end;

function TTaktBPETokenizer.VocabSize: Integer;
begin
  Result := Length(FVocab);
end;

end.
