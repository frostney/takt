unit Takt.Quant;

{$I Takt.Shared.inc}

interface

const
  GGML_TYPE_F32 = 0;
  GGML_TYPE_F16 = 1;
  GGML_TYPE_Q4_0 = 2;
  GGML_TYPE_Q4_1 = 3;
  GGML_TYPE_Q5_0 = 6;
  GGML_TYPE_Q5_1 = 7;
  GGML_TYPE_Q8_0 = 8;
  GGML_TYPE_Q8_1 = 9;
  GGML_TYPE_BF16 = 30;

  Q8_0_BLOCK_ELEMENTS = 32;
  Q8_0_BLOCK_BYTES = 34;

function TaktHalfToSingle(const AHalf: UInt16): Single;
function TaktSingleToHalf(const AValue: Single): UInt16;
function TaktBFloat16ToSingle(const ABFloat: UInt16): Single; inline;
function TaktGGMLTensorByteSize(const ATensorType: UInt32;
  const AElementCount: Int64): Int64;
procedure TaktDequantizeQ8_0ToSingle(const ASource: PByte;
  const ADestination: PSingle; const AElementCount: Int64);

implementation

uses
  SysUtils;

function SafeMultiplyInt64(const ALeft, ARight: Int64): Int64;
begin
  if (ALeft < 0) or (ARight < 0) then
    raise Exception.Create('Tensor byte size cannot be negative');
  if (ALeft > 0) and (ARight > High(Int64) div ALeft) then
    raise Exception.Create('Tensor byte size overflow');
  Result := ALeft * ARight;
end;

function TaktBFloat16ToSingle(const ABFloat: UInt16): Single;
var
  Bits: UInt32;
begin
  Bits := UInt32(ABFloat) shl 16;
  Result := PSingle(@Bits)^;
end;

function TaktHalfToSingle(const AHalf: UInt16): Single;
var
  Sign: UInt32;
  Exponent: UInt32;
  Mantissa: UInt32;
  Bits: UInt32;
begin
  Sign := UInt32(AHalf and $8000) shl 16;
  Exponent := (AHalf shr 10) and $1F;
  Mantissa := AHalf and $03FF;

  if Exponent = 0 then
  begin
    if Mantissa = 0 then
      Bits := Sign
    else
    begin
      Exponent := 127 - 14;
      while (Mantissa and $0400) = 0 do
      begin
        Mantissa := Mantissa shl 1;
        Dec(Exponent);
      end;
      Mantissa := Mantissa and $03FF;
      Bits := Sign or (Exponent shl 23) or (Mantissa shl 13);
    end;
  end
  else if Exponent = 31 then
    Bits := Sign or $7F800000 or (Mantissa shl 13)
  else
    Bits := Sign or ((Exponent + (127 - 15)) shl 23) or (Mantissa shl 13);

  Result := PSingle(@Bits)^;
end;

function RoundShiftRightEven(const AValue: UInt32;
  const AShift: Integer): UInt32;
var
  HalfBit: UInt32;
  RemainderMask: UInt32;
  Remainder: UInt32;
begin
  HalfBit := UInt32(1) shl (AShift - 1);
  RemainderMask := (UInt32(1) shl AShift) - 1;
  Remainder := AValue and RemainderMask;
  Result := AValue shr AShift;
  if (Remainder > HalfBit) or
    ((Remainder = HalfBit) and ((Result and 1) <> 0)) then
    Inc(Result);
end;

function TaktSingleToHalf(const AValue: Single): UInt16;
var
  Bits: UInt32;
  Sign: UInt16;
  RawExponent: UInt32;
  Exponent: Integer;
  Mantissa: UInt32;
  Rounded: UInt32;
begin
  Bits := PUInt32(@AValue)^;
  Sign := UInt16((Bits shr 16) and $8000);
  RawExponent := (Bits shr 23) and $FF;
  Mantissa := Bits and $007FFFFF;

  if RawExponent = $FF then
  begin
    if Mantissa <> 0 then
      Exit(Sign or $7E00 or UInt16(Mantissa shr 13));
    Exit(Sign or $7C00);
  end;

  Exponent := Integer(RawExponent) - 127 + 15;
  if Exponent <= 0 then
  begin
    if Exponent < -10 then
      Exit(Sign);
    Rounded := RoundShiftRightEven(Mantissa or $00800000, 14 - Exponent);
    Exit(Sign or UInt16(Rounded));
  end;
  if Exponent >= 31 then
    Exit(Sign or $7C00);

  Rounded := RoundShiftRightEven(Mantissa, 13);
  if Rounded >= $0400 then
  begin
    Rounded := 0;
    Inc(Exponent);
    if Exponent >= 31 then
      Exit(Sign or $7C00);
  end;
  Result := Sign or UInt16(Exponent shl 10) or UInt16(Rounded);
end;

function BlockQuantByteSize(const AElementCount, ABlockElements,
  ABlockBytes: Int64): Int64;
begin
  if (AElementCount mod ABlockElements) <> 0 then
    raise Exception.CreateFmt(
      'Quantized tensor element count %d is not divisible by block size %d',
      [AElementCount, ABlockElements]);
  Result := SafeMultiplyInt64(AElementCount div ABlockElements, ABlockBytes);
end;

function TaktGGMLTensorByteSize(const ATensorType: UInt32;
  const AElementCount: Int64): Int64;
begin
  if AElementCount < 0 then
    raise Exception.Create('Tensor element count cannot be negative');
  case ATensorType of
    GGML_TYPE_F32:
      Result := SafeMultiplyInt64(AElementCount, 4);
    GGML_TYPE_F16, GGML_TYPE_BF16:
      Result := SafeMultiplyInt64(AElementCount, 2);
    GGML_TYPE_Q8_0:
      Result := BlockQuantByteSize(AElementCount, Q8_0_BLOCK_ELEMENTS,
        Q8_0_BLOCK_BYTES);
    GGML_TYPE_Q4_0:
      Result := BlockQuantByteSize(AElementCount, 32, 18);
    GGML_TYPE_Q4_1:
      Result := BlockQuantByteSize(AElementCount, 32, 20);
    GGML_TYPE_Q5_0:
      Result := BlockQuantByteSize(AElementCount, 32, 22);
    GGML_TYPE_Q5_1:
      Result := BlockQuantByteSize(AElementCount, 32, 24);
    GGML_TYPE_Q8_1:
      Result := BlockQuantByteSize(AElementCount, 32, 36);
  else
    raise Exception.CreateFmt('Unsupported GGML tensor type %d', [ATensorType]);
  end;
end;

procedure TaktDequantizeQ8_0ToSingle(const ASource: PByte;
  const ADestination: PSingle; const AElementCount: Int64);
var
  BlockCount: Int64;
  BlockIndex: Int64;
  BlockPointer: PByte;
  ScaleBits: UInt16;
  ScaleValue: Single;
  I: Integer;
  QuantValue: ShortInt;
  OutOffset: Int64;
begin
  if (AElementCount < 0) or ((AElementCount mod Q8_0_BLOCK_ELEMENTS) <> 0) then
    raise Exception.CreateFmt(
      'Q8_0 element count %d must be a non-negative multiple of %d',
      [AElementCount, Q8_0_BLOCK_ELEMENTS]);
  if AElementCount = 0 then
    Exit;

  BlockCount := AElementCount div Q8_0_BLOCK_ELEMENTS;
  for BlockIndex := 0 to BlockCount - 1 do
  begin
    BlockPointer := @ASource[BlockIndex * Q8_0_BLOCK_BYTES];
    Move(BlockPointer^, ScaleBits, SizeOf(ScaleBits));
    ScaleValue := TaktHalfToSingle(ScaleBits);
    OutOffset := BlockIndex * Q8_0_BLOCK_ELEMENTS;
    for I := 0 to Q8_0_BLOCK_ELEMENTS - 1 do
    begin
      QuantValue := ShortInt(BlockPointer[2 + I]);
      ADestination[OutOffset + I] := ScaleValue * QuantValue;
    end;
  end;
end;

end.
