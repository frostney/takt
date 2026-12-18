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
function TaktGGMLTensorTypeName(const ATensorType: UInt32): UTF8String;
procedure TaktDequantizeQ8_0ToSingle(const ASource: PByte;
  const ADestination: PSingle; const AElementCount: Int64);

implementation

uses
  SysUtils;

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

function TaktSingleToHalf(const AValue: Single): UInt16;
var
  Bits: UInt32;
  Sign: UInt16;
  Exponent: Integer;
  Mantissa: UInt32;
begin
  Bits := PUInt32(@AValue)^;
  Sign := UInt16((Bits shr 16) and $8000);
  Exponent := Integer((Bits shr 23) and $FF) - 127 + 15;
  Mantissa := Bits and $007FFFFF;

  if Exponent <= 0 then
  begin
    if Exponent < -10 then
      Exit(Sign);
    Mantissa := (Mantissa or $00800000) shr (1 - Exponent);
    Exit(Sign or UInt16((Mantissa + $1000) shr 13));
  end;
  if Exponent >= 31 then
  begin
    if (Bits and $7F800000) = $7F800000 then
      Exit(Sign or $7C00 or UInt16(Mantissa shr 13));
    Exit(Sign or $7C00);
  end;

  Mantissa := Mantissa + $1000;
  if (Mantissa and $00800000) <> 0 then
  begin
    Mantissa := 0;
    Inc(Exponent);
    if Exponent >= 31 then
      Exit(Sign or $7C00);
  end;
  Result := Sign or UInt16(Exponent shl 10) or UInt16(Mantissa shr 13);
end;

function TaktGGMLTensorByteSize(const ATensorType: UInt32;
  const AElementCount: Int64): Int64;
begin
  case ATensorType of
    GGML_TYPE_F32:
      Result := AElementCount * 4;
    GGML_TYPE_F16, GGML_TYPE_BF16:
      Result := AElementCount * 2;
    GGML_TYPE_Q8_0:
      Result := (AElementCount div Q8_0_BLOCK_ELEMENTS) * Q8_0_BLOCK_BYTES;
    GGML_TYPE_Q4_0:
      Result := (AElementCount div 32) * 18;
    GGML_TYPE_Q4_1:
      Result := (AElementCount div 32) * 20;
    GGML_TYPE_Q5_0:
      Result := (AElementCount div 32) * 22;
    GGML_TYPE_Q5_1:
      Result := (AElementCount div 32) * 24;
    GGML_TYPE_Q8_1:
      Result := (AElementCount div 32) * 36;
  else
    raise Exception.CreateFmt('Unsupported GGML tensor type %d', [ATensorType]);
  end;
end;

function TaktGGMLTensorTypeName(const ATensorType: UInt32): UTF8String;
begin
  case ATensorType of
    GGML_TYPE_F32:
      Result := 'F32';
    GGML_TYPE_F16:
      Result := 'F16';
    GGML_TYPE_Q8_0:
      Result := 'Q8_0';
    GGML_TYPE_BF16:
      Result := 'BF16';
  else
    Result := UTF8String('GGML_' + IntToStr(ATensorType));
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
