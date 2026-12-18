unit Takt.SHA256;

{$I Takt.Shared.inc}

interface

uses
  Classes;

type
  TSHA256Digest = array[0..31] of Byte;

function TaktSHA256Bytes(const AData: Pointer;
  const ALength: SizeInt): TSHA256Digest;
function TaktSHA256String(const AText: RawByteString): UTF8String;
function TaktSHA256Stream(const AStream: TStream): UTF8String;
function TaktSHA256File(const AFilePath: string): UTF8String;
function TaktSHA256DigestToHex(const ADigest: TSHA256Digest): UTF8String;

implementation

uses
  SysUtils;

type
  TSHA256State = record
    Hash: array[0..7] of UInt32;
    Buffer: array[0..63] of Byte;
    BufferLength: Integer;
    TotalBytes: UInt64;
  end;

const
  SHA256_ROUND_CONSTANTS: array[0..63] of UInt32 = (
    $428a2f98, $71374491, $b5c0fbcf, $e9b5dba5,
    $3956c25b, $59f111f1, $923f82a4, $ab1c5ed5,
    $d807aa98, $12835b01, $243185be, $550c7dc3,
    $72be5d74, $80deb1fe, $9bdc06a7, $c19bf174,
    $e49b69c1, $efbe4786, $0fc19dc6, $240ca1cc,
    $2de92c6f, $4a7484aa, $5cb0a9dc, $76f988da,
    $983e5152, $a831c66d, $b00327c8, $bf597fc7,
    $c6e00bf3, $d5a79147, $06ca6351, $14292967,
    $27b70a85, $2e1b2138, $4d2c6dfc, $53380d13,
    $650a7354, $766a0abb, $81c2c92e, $92722c85,
    $a2bfe8a1, $a81a664b, $c24b8b70, $c76c51a3,
    $d192e819, $d6990624, $f40e3585, $106aa070,
    $19a4c116, $1e376c08, $2748774c, $34b0bcb5,
    $391c0cb3, $4ed8aa4a, $5b9cca4f, $682e6ff3,
    $748f82ee, $78a5636f, $84c87814, $8cc70208,
    $90befffa, $a4506ceb, $bef9a3f7, $c67178f2
  );

  HEX_DIGITS: array[0..15] of AnsiChar = '0123456789abcdef';
  STREAM_CHUNK_BYTES = 65536;

function RotateRight32(const AValue: UInt32;
  const ABits: Byte): UInt32; inline;
begin
  Result := (AValue shr ABits) or (AValue shl (32 - ABits));
end;

procedure SHA256Init(out AState: TSHA256State);
begin
  AState.Hash[0] := $6a09e667;
  AState.Hash[1] := $bb67ae85;
  AState.Hash[2] := $3c6ef372;
  AState.Hash[3] := $a54ff53a;
  AState.Hash[4] := $510e527f;
  AState.Hash[5] := $9b05688c;
  AState.Hash[6] := $1f83d9ab;
  AState.Hash[7] := $5be0cd19;
  AState.BufferLength := 0;
  AState.TotalBytes := 0;
end;

procedure SHA256CompressBlock(var AState: TSHA256State;
  const ABlock: PByte);
var
  Schedule: array[0..63] of UInt32;
  I: Integer;
  WordA, WordB, WordC, WordD, WordE, WordF, WordG, WordH: UInt32;
  SigmaZero, SigmaOne, ChoiceValue, MajorityValue, TempOne, TempTwo: UInt32;
begin
  for I := 0 to 15 do
    Schedule[I] :=
      (UInt32(ABlock[I * 4]) shl 24) or
      (UInt32(ABlock[I * 4 + 1]) shl 16) or
      (UInt32(ABlock[I * 4 + 2]) shl 8) or
      UInt32(ABlock[I * 4 + 3]);

  for I := 16 to 63 do
  begin
    SigmaZero := RotateRight32(Schedule[I - 15], 7) xor
      RotateRight32(Schedule[I - 15], 18) xor (Schedule[I - 15] shr 3);
    SigmaOne := RotateRight32(Schedule[I - 2], 17) xor
      RotateRight32(Schedule[I - 2], 19) xor (Schedule[I - 2] shr 10);
    Schedule[I] := UInt32(Schedule[I - 16] + SigmaZero + Schedule[I - 7] +
      SigmaOne);
  end;

  WordA := AState.Hash[0];
  WordB := AState.Hash[1];
  WordC := AState.Hash[2];
  WordD := AState.Hash[3];
  WordE := AState.Hash[4];
  WordF := AState.Hash[5];
  WordG := AState.Hash[6];
  WordH := AState.Hash[7];

  for I := 0 to 63 do
  begin
    SigmaOne := RotateRight32(WordE, 6) xor RotateRight32(WordE, 11) xor
      RotateRight32(WordE, 25);
    ChoiceValue := (WordE and WordF) xor ((not WordE) and WordG);
    TempOne := UInt32(WordH + SigmaOne + ChoiceValue +
      SHA256_ROUND_CONSTANTS[I] + Schedule[I]);
    SigmaZero := RotateRight32(WordA, 2) xor RotateRight32(WordA, 13) xor
      RotateRight32(WordA, 22);
    MajorityValue := (WordA and WordB) xor (WordA and WordC) xor
      (WordB and WordC);
    TempTwo := UInt32(SigmaZero + MajorityValue);

    WordH := WordG;
    WordG := WordF;
    WordF := WordE;
    WordE := UInt32(WordD + TempOne);
    WordD := WordC;
    WordC := WordB;
    WordB := WordA;
    WordA := UInt32(TempOne + TempTwo);
  end;

  AState.Hash[0] := UInt32(AState.Hash[0] + WordA);
  AState.Hash[1] := UInt32(AState.Hash[1] + WordB);
  AState.Hash[2] := UInt32(AState.Hash[2] + WordC);
  AState.Hash[3] := UInt32(AState.Hash[3] + WordD);
  AState.Hash[4] := UInt32(AState.Hash[4] + WordE);
  AState.Hash[5] := UInt32(AState.Hash[5] + WordF);
  AState.Hash[6] := UInt32(AState.Hash[6] + WordG);
  AState.Hash[7] := UInt32(AState.Hash[7] + WordH);
end;

procedure SHA256Update(var AState: TSHA256State; const AData: PByte;
  const ALength: SizeInt);
var
  Offset: SizeInt;
  CopyCount: SizeInt;
begin
  if (AData = nil) or (ALength <= 0) then
    Exit;

  AState.TotalBytes := AState.TotalBytes + UInt64(ALength);
  Offset := 0;

  if AState.BufferLength > 0 then
  begin
    CopyCount := 64 - AState.BufferLength;
    if CopyCount > ALength then
      CopyCount := ALength;
    Move(AData[0], AState.Buffer[AState.BufferLength], CopyCount);
    Inc(AState.BufferLength, CopyCount);
    Inc(Offset, CopyCount);
    if AState.BufferLength = 64 then
    begin
      SHA256CompressBlock(AState, @AState.Buffer[0]);
      AState.BufferLength := 0;
    end;
  end;

  while ALength - Offset >= 64 do
  begin
    SHA256CompressBlock(AState, @AData[Offset]);
    Inc(Offset, 64);
  end;

  if Offset < ALength then
  begin
    CopyCount := ALength - Offset;
    Move(AData[Offset], AState.Buffer[0], CopyCount);
    AState.BufferLength := CopyCount;
  end;
end;

function SHA256Finalize(var AState: TSHA256State): TSHA256Digest;
var
  TotalBits: UInt64;
  I: Integer;
begin
  TotalBits := AState.TotalBytes * 8;
  AState.Buffer[AState.BufferLength] := $80;
  Inc(AState.BufferLength);

  if AState.BufferLength > 56 then
  begin
    FillChar(AState.Buffer[AState.BufferLength], 64 - AState.BufferLength, 0);
    SHA256CompressBlock(AState, @AState.Buffer[0]);
    AState.BufferLength := 0;
  end;

  FillChar(AState.Buffer[AState.BufferLength], 56 - AState.BufferLength, 0);
  for I := 0 to 7 do
    AState.Buffer[56 + I] := Byte((TotalBits shr ((7 - I) * 8)) and $FF);
  SHA256CompressBlock(AState, @AState.Buffer[0]);

  for I := 0 to 7 do
  begin
    Result[I * 4] := Byte((AState.Hash[I] shr 24) and $FF);
    Result[I * 4 + 1] := Byte((AState.Hash[I] shr 16) and $FF);
    Result[I * 4 + 2] := Byte((AState.Hash[I] shr 8) and $FF);
    Result[I * 4 + 3] := Byte(AState.Hash[I] and $FF);
  end;
end;

function TaktSHA256DigestToHex(const ADigest: TSHA256Digest): UTF8String;
var
  I: Integer;
begin
  SetLength(Result, 64);
  for I := 0 to 31 do
  begin
    Result[I * 2 + 1] := HEX_DIGITS[ADigest[I] shr 4];
    Result[I * 2 + 2] := HEX_DIGITS[ADigest[I] and $0F];
  end;
end;

function TaktSHA256Bytes(const AData: Pointer;
  const ALength: SizeInt): TSHA256Digest;
var
  State: TSHA256State;
begin
  SHA256Init(State);
  SHA256Update(State, PByte(AData), ALength);
  Result := SHA256Finalize(State);
end;

function TaktSHA256String(const AText: RawByteString): UTF8String;
var
  DataPointer: Pointer;
begin
  if Length(AText) > 0 then
    DataPointer := @AText[1]
  else
    DataPointer := nil;
  Result := TaktSHA256DigestToHex(TaktSHA256Bytes(DataPointer, Length(AText)));
end;

function TaktSHA256Stream(const AStream: TStream): UTF8String;
var
  State: TSHA256State;
  Chunk: array of Byte;
  BytesRead: LongInt;
begin
  SHA256Init(State);
  SetLength(Chunk, STREAM_CHUNK_BYTES);
  while True do
  begin
    BytesRead := AStream.Read(Chunk[0], STREAM_CHUNK_BYTES);
    if BytesRead <= 0 then
      Break;
    SHA256Update(State, @Chunk[0], BytesRead);
  end;
  Result := TaktSHA256DigestToHex(SHA256Finalize(State));
end;

function TaktSHA256File(const AFilePath: string): UTF8String;
var
  FileStream: TFileStream;
begin
  FileStream := TFileStream.Create(AFilePath, fmOpenRead or fmShareDenyNone);
  try
    Result := TaktSHA256Stream(FileStream);
  finally
    FileStream.Free;
  end;
end;

end.
