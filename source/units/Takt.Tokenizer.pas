unit Takt.Tokenizer;

{$I Takt.Shared.inc}

interface

uses
  Generics.Collections,
  SyncObjs,

  Takt.GGUF;

type
  TTaktAddedToken = record
    Text: UTF8String;
    TokenId: Int32;
  end;
  TTaktAddedTokenArray = array of TTaktAddedToken;

  TTaktBPETokenizer = class
  private
    FVocab: TUTF8StringArray;
    FAddedTokens: TTaktAddedTokenArray;
    FTokenToId: TDictionary<UTF8String, Int32>;
    FMergeRank: TDictionary<UTF8String, Int32>;
    FChunkCache: TDictionary<UTF8String, TInt32Array>;
    FCacheLock: TCriticalSection;
    FByteToUTF8: array[0..255] of UTF8String;
    FBOSTokenId: Int32;
    FEOSTokenId: Int32;
    FSeparatorTokenId: Int32;
    FPadTokenId: Int32;
    FMaskTokenId: Int32;
    FUnknownTokenId: Int32;
    procedure InitByteTable;
    procedure BuildAddedTokens(const ATokenTypes: TInt32Array);
    function BytesToBPEUnicode(const AChunk: UTF8String): TUTF8StringArray;
    procedure ApplyMerges(var ASymbols: TUTF8StringArray);
    procedure EmitTokenId(const ATokenId: Int32; var AOutput: TInt32Array;
      var ACount: Integer);
    function EncodePreToken(const AChunk: UTF8String): TInt32Array;
    procedure EncodePlainSegment(const ASegment: UTF8String;
      var AOutput: TInt32Array; var ACount: Integer);
    function TryMatchAddedToken(const AText: UTF8String;
      const APosition: Integer; out AMatchLength: Integer;
      out ATokenId: Int32): Boolean;
  public
    constructor Create(const AVocab, AMerges: TUTF8StringArray;
      const ABOSId, AEOSId, ASeparatorId, APadId, AMaskId, AUnknownId: Int32;
      const ATokenTypes: TInt32Array = nil);
    constructor CreateFromGGUF(const AGGUF: TTaktGGUFFile);
    destructor Destroy; override;

    function Encode(const AText: UTF8String): TInt32Array;
    function TryTokenId(const AToken: UTF8String; out AId: Int32): Boolean;
    function TokenText(const AId: Int32): UTF8String;
    function VocabSize: Integer;

    property BOSTokenId: Int32 read FBOSTokenId;
    property EOSTokenId: Int32 read FEOSTokenId;
    property SeparatorTokenId: Int32 read FSeparatorTokenId;
    property PadTokenId: Int32 read FPadTokenId;
    property MaskTokenId: Int32 read FMaskTokenId;
    property UnknownTokenId: Int32 read FUnknownTokenId;
  end;

implementation

uses
  SysUtils,

  Takt.Tokenizer.Pre;

const
  GGUF_TOKEN_TYPE_USER_DEFINED = 4;
  CHUNK_CACHE_MAX_ENTRIES = 8192;

procedure RequireTokenId(const AGGUF: TTaktGGUFFile; const AKey: UTF8String;
  const AVocabSize: Integer; out AValue: UInt32);
begin
  if not AGGUF.TryGetUInt32(AKey, AValue) then
    raise Exception.CreateFmt('GGUF missing required tokenizer key "%s"',
      [string(AKey)]);
  if AValue >= UInt32(AVocabSize) then
    raise Exception.CreateFmt(
      'GGUF tokenizer key "%s" (%u) out of vocab range (%d)',
      [string(AKey), AValue, AVocabSize]);
end;

procedure TTaktBPETokenizer.InitByteTable;
var
  ByteIndex: Integer;
  ExtraCodePoint: UInt32;
  IsDirect: Boolean;
begin
  ExtraCodePoint := 256;
  for ByteIndex := 0 to 255 do
  begin
    IsDirect := ((ByteIndex >= 33) and (ByteIndex <= 126)) or
      ((ByteIndex >= 161) and (ByteIndex <= 172)) or
      ((ByteIndex >= 174) and (ByteIndex <= 255));
    if IsDirect then
      FByteToUTF8[ByteIndex] := TaktEncodeCodePointUTF8(UInt32(ByteIndex))
    else
    begin
      FByteToUTF8[ByteIndex] := TaktEncodeCodePointUTF8(ExtraCodePoint);
      Inc(ExtraCodePoint);
    end;
  end;
end;

procedure TTaktBPETokenizer.BuildAddedTokens(const ATokenTypes: TInt32Array);
var
  I: Integer;
  J: Integer;
  Count: Integer;
  Candidate: TTaktAddedToken;
begin
  SetLength(FAddedTokens, 0);
  if Length(ATokenTypes) = 0 then
    Exit;

  Count := 0;
  for I := 0 to High(FVocab) do
    if (I < Length(ATokenTypes)) and
      (ATokenTypes[I] = GGUF_TOKEN_TYPE_USER_DEFINED) and
      (Length(FVocab[I]) > 0) then
    begin
      SetLength(FAddedTokens, Count + 1);
      FAddedTokens[Count].Text := FVocab[I];
      FAddedTokens[Count].TokenId := Int32(I);
      Inc(Count);
    end;

  // Sort descending by byte length so longest added token matches first.
  for I := 1 to High(FAddedTokens) do
  begin
    Candidate := FAddedTokens[I];
    J := I - 1;
    while (J >= 0) and (Length(FAddedTokens[J].Text) < Length(Candidate.Text)) do
    begin
      FAddedTokens[J + 1] := FAddedTokens[J];
      Dec(J);
    end;
    FAddedTokens[J + 1] := Candidate;
  end;
end;

constructor TTaktBPETokenizer.Create(const AVocab, AMerges: TUTF8StringArray;
  const ABOSId, AEOSId, ASeparatorId, APadId, AMaskId, AUnknownId: Int32;
  const ATokenTypes: TInt32Array);
var
  I: Integer;
begin
  inherited Create;
  InitByteTable;
  FVocab := AVocab;
  FBOSTokenId := ABOSId;
  FEOSTokenId := AEOSId;
  FSeparatorTokenId := ASeparatorId;
  FPadTokenId := APadId;
  FMaskTokenId := AMaskId;
  FUnknownTokenId := AUnknownId;

  FTokenToId := TDictionary<UTF8String, Int32>.Create(Length(AVocab));
  for I := 0 to High(AVocab) do
    FTokenToId.AddOrSetValue(AVocab[I], Int32(I));

  FMergeRank := TDictionary<UTF8String, Int32>.Create(Length(AMerges));
  for I := 0 to High(AMerges) do
    FMergeRank.AddOrSetValue(AMerges[I], Int32(I));

  FChunkCache := TDictionary<UTF8String, TInt32Array>.Create;
  FCacheLock := TCriticalSection.Create;
  BuildAddedTokens(ATokenTypes);
end;

constructor TTaktBPETokenizer.CreateFromGGUF(const AGGUF: TTaktGGUFFile);
var
  ModelName: UTF8String;
  Vocab: TUTF8StringArray;
  Merges: TUTF8StringArray;
  TokenTypes: TInt32Array;
  BOSId: UInt32;
  EOSId: UInt32;
  SeparatorId: UInt32;
  PadId: UInt32;
  MaskId: UInt32;
  UnknownId: UInt32;
begin
  if not AGGUF.TryGetString('tokenizer.ggml.model', ModelName) then
    raise Exception.Create('GGUF missing tokenizer.ggml.model');
  if ModelName <> 'gpt2' then
    raise Exception.CreateFmt(
      'Unsupported GGUF tokenizer model "%s" (expected "gpt2")',
      [string(ModelName)]);

  if not AGGUF.TryGetStringArray('tokenizer.ggml.tokens', Vocab) then
    raise Exception.Create('GGUF missing tokenizer.ggml.tokens');
  if Length(Vocab) = 0 then
    raise Exception.Create('GGUF tokenizer.ggml.tokens is empty');
  if not AGGUF.TryGetStringArray('tokenizer.ggml.merges', Merges) then
    raise Exception.Create('GGUF missing tokenizer.ggml.merges');
  AGGUF.TryGetInt32Array('tokenizer.ggml.token_type', TokenTypes);

  RequireTokenId(AGGUF, 'tokenizer.ggml.bos_token_id', Length(Vocab), BOSId);
  RequireTokenId(AGGUF, 'tokenizer.ggml.eos_token_id', Length(Vocab), EOSId);
  if not AGGUF.TryGetUInt32('tokenizer.ggml.seperator_token_id',
    SeparatorId) then
    if not AGGUF.TryGetUInt32('tokenizer.ggml.separator_token_id',
      SeparatorId) then
      SeparatorId := EOSId;
  if SeparatorId >= UInt32(Length(Vocab)) then
    raise Exception.Create('GGUF separator token id out of vocab range');
  RequireTokenId(AGGUF, 'tokenizer.ggml.padding_token_id', Length(Vocab),
    PadId);
  RequireTokenId(AGGUF, 'tokenizer.ggml.mask_token_id', Length(Vocab), MaskId);
  RequireTokenId(AGGUF, 'tokenizer.ggml.unknown_token_id', Length(Vocab),
    UnknownId);

  Create(Vocab, Merges, Int32(BOSId), Int32(EOSId), Int32(SeparatorId),
    Int32(PadId), Int32(MaskId), Int32(UnknownId), TokenTypes);
end;

destructor TTaktBPETokenizer.Destroy;
begin
  FCacheLock.Free;
  FChunkCache.Free;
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

procedure TTaktBPETokenizer.EmitTokenId(const ATokenId: Int32;
  var AOutput: TInt32Array; var ACount: Integer);
begin
  if ACount >= Length(AOutput) then
    SetLength(AOutput, (Length(AOutput) + 16) * 2);
  AOutput[ACount] := ATokenId;
  Inc(ACount);
end;

function TTaktBPETokenizer.EncodePreToken(
  const AChunk: UTF8String): TInt32Array;
var
  Symbols: TUTF8StringArray;
  I: Integer;
  TokenId: Int32;
  Found: Boolean;
begin
  FCacheLock.Acquire;
  try
    Found := FChunkCache.TryGetValue(AChunk, Result);
  finally
    FCacheLock.Release;
  end;
  if Found then
    Exit;

  Symbols := BytesToBPEUnicode(AChunk);
  ApplyMerges(Symbols);
  SetLength(Result, Length(Symbols));
  for I := 0 to High(Symbols) do
  begin
    if not FTokenToId.TryGetValue(Symbols[I], TokenId) then
      TokenId := FUnknownTokenId;
    Result[I] := TokenId;
  end;

  FCacheLock.Acquire;
  try
    if FChunkCache.Count < CHUNK_CACHE_MAX_ENTRIES then
      FChunkCache.AddOrSetValue(AChunk, Result);
  finally
    FCacheLock.Release;
  end;
end;

procedure TTaktBPETokenizer.EncodePlainSegment(const ASegment: UTF8String;
  var AOutput: TInt32Array; var ACount: Integer);
var
  PreTokens: TUTF8StringArray;
  ChunkIds: TInt32Array;
  I: Integer;
  J: Integer;
begin
  if ASegment = '' then
    Exit;
  PreTokens := TaktSplitGPT2PreTokens(ASegment);
  for I := 0 to High(PreTokens) do
  begin
    ChunkIds := EncodePreToken(PreTokens[I]);
    for J := 0 to High(ChunkIds) do
      EmitTokenId(ChunkIds[J], AOutput, ACount);
  end;
end;

function TTaktBPETokenizer.TryMatchAddedToken(const AText: UTF8String;
  const APosition: Integer; out AMatchLength: Integer;
  out ATokenId: Int32): Boolean;
var
  I: Integer;
  CandidateLength: Integer;
  Remaining: Integer;
begin
  AMatchLength := 0;
  ATokenId := -1;
  Remaining := Length(AText) - APosition + 1;
  for I := 0 to High(FAddedTokens) do
  begin
    CandidateLength := Length(FAddedTokens[I].Text);
    if (CandidateLength <= Remaining) and
      (AText[APosition] = FAddedTokens[I].Text[1]) and
      (CompareByte(AText[APosition], FAddedTokens[I].Text[1],
        CandidateLength) = 0) then
    begin
      AMatchLength := CandidateLength;
      ATokenId := FAddedTokens[I].TokenId;
      Exit(True);
    end;
  end;
  Result := False;
end;

function TTaktBPETokenizer.Encode(const AText: UTF8String): TInt32Array;
var
  Count: Integer;
  Cursor: Integer;
  PlainStart: Integer;
  MatchLength: Integer;
  AddedId: Int32;
  TotalLength: Integer;
begin
  SetLength(Result, 0);
  if AText = '' then
    Exit;

  Count := 0;
  SetLength(Result, 32);
  if Length(FAddedTokens) = 0 then
  begin
    EncodePlainSegment(AText, Result, Count);
    SetLength(Result, Count);
    Exit;
  end;

  TotalLength := Length(AText);
  Cursor := 1;
  PlainStart := 1;
  while Cursor <= TotalLength do
  begin
    if TryMatchAddedToken(AText, Cursor, MatchLength, AddedId) then
    begin
      if Cursor > PlainStart then
        EncodePlainSegment(Copy(AText, PlainStart, Cursor - PlainStart),
          Result, Count);
      EmitTokenId(AddedId, Result, Count);
      Inc(Cursor, MatchLength);
      PlainStart := Cursor;
    end
    else
      Inc(Cursor);
  end;

  if PlainStart <= TotalLength then
    EncodePlainSegment(Copy(AText, PlainStart, TotalLength - PlainStart + 1),
      Result, Count);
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
