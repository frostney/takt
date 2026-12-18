program Takt.GGUF.Test;

{$I Takt.Shared.inc}

uses
  Classes,
  Math,
  SysUtils,

  Takt.CPU.Math,
  Takt.GGUF,
  Takt.Quant,
  TestingPascalLibrary;

type
  TGGUFSuite = class(TTestSuite)
  public
    procedure SetupTests; override;
    procedure TestHalfAndBFloatConversions;
    procedure TestSyntheticGGUFv3AllTensorTypes;
  end;

procedure WriteU32(const AStream: TStream; const AValue: UInt32);
begin
  AStream.WriteBuffer(AValue, SizeOf(AValue));
end;

procedure WriteU64(const AStream: TStream; const AValue: UInt64);
begin
  AStream.WriteBuffer(AValue, SizeOf(AValue));
end;

procedure WriteF32(const AStream: TStream; const AValue: Single);
begin
  AStream.WriteBuffer(AValue, SizeOf(AValue));
end;

procedure WriteGGUFString(const AStream: TStream; const AText: UTF8String);
begin
  WriteU64(AStream, UInt64(Length(AText)));
  if Length(AText) > 0 then
    AStream.WriteBuffer(AText[1], Length(AText));
end;

procedure PadToAlignment(const AStream: TStream; const AAlignment: UInt64);
var
  Zero: Byte;
  Remainder: UInt64;
  PadCount: UInt64;
  I: UInt64;
begin
  Remainder := UInt64(AStream.Position) mod AAlignment;
  if Remainder = 0 then
    Exit;
  Zero := 0;
  PadCount := AAlignment - Remainder;
  for I := 1 to PadCount do
    AStream.WriteBuffer(Zero, 1);
end;

procedure TGGUFSuite.TestHalfAndBFloatConversions;
var
  HalfOne: UInt16;
  HalfNeg: UInt16;
  BFloatTwo: UInt16;
begin
  HalfOne := TaktSingleToHalf(1.5);
  Expect<Boolean>(Abs(TaktHalfToSingle(HalfOne) - 1.5) < 1e-4).ToBe(True);

  HalfNeg := TaktSingleToHalf(-0.25);
  Expect<Boolean>(Abs(TaktHalfToSingle(HalfNeg) + 0.25) < 1e-4).ToBe(True);

  Expect<Boolean>(Abs(TaktHalfToSingle(0)) < 1e-9).ToBe(True);

  // 2.0f in IEEE-754 is $40000000 -> BF16 = $4000
  BFloatTwo := $4000;
  Expect<Boolean>(Abs(TaktBFloat16ToSingle(BFloatTwo) - 2.0) < 1e-6).ToBe(True);
end;

procedure TGGUFSuite.TestSyntheticGGUFv3AllTensorTypes;
var
  Stream: TMemoryStream;
  GGUF: TTaktGGUFFile;
  Arch: UTF8String;
  BlockCount: UInt32;
  TempVal: Single;
  Causal: Boolean;
  Tokens: TUTF8StringArray;
  FeedForward: TInt32Array;
  PrefixedKeys: TUTF8StringArray;
  ValuesF32: TSingleArray;
  ValuesF16: TSingleArray;
  ValuesBF16: TSingleArray;
  ValuesQ8: TSingleArray;
  HalfBuf: array[0..1] of UInt16;
  BF16Buf: array[0..1] of UInt16;
  Q8Block: array[0..33] of Byte;
  ScaleBits: UInt16;
  I: Integer;
  OffsetF32: UInt64;
  OffsetF16: UInt64;
  OffsetBF16: UInt64;
  OffsetQ8: UInt64;
  BoolByte: Byte;
begin
  Stream := TMemoryStream.Create;
  try
    // Header: magic 'GGUF', version 3, 4 tensors, 6 KV entries
    WriteU32(Stream, $46554747);
    WriteU32(Stream, 3);
    WriteU64(Stream, 4);
    WriteU64(Stream, 6);

    // KV 1: general.architecture = 'modern-bert'
    WriteGGUFString(Stream, 'general.architecture');
    WriteU32(Stream, Ord(gvtString));
    WriteGGUFString(Stream, 'modern-bert');

    // KV 2: modern-bert.block_count = 2
    WriteGGUFString(Stream, 'modern-bert.block_count');
    WriteU32(Stream, Ord(gvtUInt32));
    WriteU32(Stream, 2);

    // KV 3: modern-bert.decision.temperature.choice = 1.5
    WriteGGUFString(Stream, 'modern-bert.decision.temperature.choice');
    WriteU32(Stream, Ord(gvtFloat32));
    WriteF32(Stream, 1.5);

    // KV 4: modern-bert.attention.causal = false
    WriteGGUFString(Stream, 'modern-bert.attention.causal');
    WriteU32(Stream, Ord(gvtBool));
    BoolByte := 0;
    Stream.WriteBuffer(BoolByte, 1);

    // KV 5: tokenizer.ggml.tokens = ['[CLS]', '[SEP]']
    WriteGGUFString(Stream, 'tokenizer.ggml.tokens');
    WriteU32(Stream, Ord(gvtArray));
    WriteU32(Stream, Ord(gvtString));
    WriteU64(Stream, 2);
    WriteGGUFString(Stream, '[CLS]');
    WriteGGUFString(Stream, '[SEP]');

    // KV 6: modern-bert.feed_forward_length = [64, 128]
    WriteGGUFString(Stream, 'modern-bert.feed_forward_length');
    WriteU32(Stream, Ord(gvtArray));
    WriteU32(Stream, Ord(gvtInt32));
    WriteU64(Stream, 2);
    WriteU32(Stream, 64);
    WriteU32(Stream, 128);

    // Tensor offsets (aligned to 32 bytes each)
    OffsetF32 := 0;    // 2 * 4 = 8 bytes -> next aligned 32
    OffsetF16 := 32;   // 2 * 2 = 4 bytes -> next aligned 64
    OffsetBF16 := 64;  // 2 * 2 = 4 bytes -> next aligned 96
    OffsetQ8 := 96;    // 34 bytes

    // Tensor 0: t_f32 (2,) F32
    WriteGGUFString(Stream, 't_f32');
    WriteU32(Stream, 1);
    WriteU64(Stream, 2);
    WriteU32(Stream, Ord(ggmlF32));
    WriteU64(Stream, OffsetF32);

    // Tensor 1: t_f16 (2,) F16
    WriteGGUFString(Stream, 't_f16');
    WriteU32(Stream, 1);
    WriteU64(Stream, 2);
    WriteU32(Stream, Ord(ggmlF16));
    WriteU64(Stream, OffsetF16);

    // Tensor 2: t_bf16 (2,) BF16
    WriteGGUFString(Stream, 't_bf16');
    WriteU32(Stream, 1);
    WriteU64(Stream, 2);
    WriteU32(Stream, Ord(ggmlBF16));
    WriteU64(Stream, OffsetBF16);

    // Tensor 3: t_q8 (32,) Q8_0
    WriteGGUFString(Stream, 't_q8');
    WriteU32(Stream, 1);
    WriteU64(Stream, 32);
    WriteU32(Stream, Ord(ggmlQ8_0));
    WriteU64(Stream, OffsetQ8);

    PadToAlignment(Stream, 32);

    // Data 0: F32 [3.25, -4.5]
    WriteF32(Stream, 3.25);
    WriteF32(Stream, -4.5);
    PadToAlignment(Stream, 32);

    // Data 1: F16 [0.5, -2.0]
    HalfBuf[0] := TaktSingleToHalf(0.5);
    HalfBuf[1] := TaktSingleToHalf(-2.0);
    Stream.WriteBuffer(HalfBuf[0], SizeOf(HalfBuf));
    PadToAlignment(Stream, 32);

    // Data 2: BF16 [2.0 ($4000), -1.0 ($BF80)]
    BF16Buf[0] := $4000;
    BF16Buf[1] := $BF80;
    Stream.WriteBuffer(BF16Buf[0], SizeOf(BF16Buf));
    PadToAlignment(Stream, 32);

    // Data 3: Q8_0 block (scale = 0.25, quants = i - 16)
    ScaleBits := TaktSingleToHalf(0.25);
    Move(ScaleBits, Q8Block[0], 2);
    for I := 0 to 31 do
      Q8Block[2 + I] := Byte(ShortInt(I - 16));
    Stream.WriteBuffer(Q8Block[0], SizeOf(Q8Block));

    GGUF := TTaktGGUFFile.CreateFromStream(Stream, False);
    try
      Expect<Integer>(GGUF.Version).ToBe(3);
      Expect<Integer>(GGUF.MetadataCount).ToBe(6);
      Expect<Integer>(GGUF.TensorCount).ToBe(4);

      Expect<Boolean>(GGUF.TryGetString('general.architecture', Arch))
        .ToBe(True);
      Expect<string>(string(Arch)).ToBe('modern-bert');

      Expect<Boolean>(GGUF.TryGetUInt32('modern-bert.block_count', BlockCount))
        .ToBe(True);
      Expect<Integer>(Integer(BlockCount)).ToBe(2);

      Expect<Boolean>(GGUF.TryGetFloat32(
        'modern-bert.decision.temperature.choice', TempVal)).ToBe(True);
      Expect<Boolean>(Abs(TempVal - 1.5) < 1e-6).ToBe(True);

      Expect<Boolean>(GGUF.TryGetBool('modern-bert.attention.causal', Causal))
        .ToBe(True);
      Expect<Boolean>(Causal).ToBe(False);

      Expect<Boolean>(GGUF.TryGetStringArray('tokenizer.ggml.tokens', Tokens))
        .ToBe(True);
      Expect<Integer>(Length(Tokens)).ToBe(2);
      Expect<string>(string(Tokens[1])).ToBe('[SEP]');

      Expect<Boolean>(GGUF.TryGetInt32Array('modern-bert.feed_forward_length',
        FeedForward)).ToBe(True);
      Expect<Integer>(FeedForward[1]).ToBe(128);

      PrefixedKeys := GGUF.FindMetadataKeysWithPrefix(
        'modern-bert.decision.temperature.');
      Expect<Integer>(Length(PrefixedKeys)).ToBe(1);

      Expect<Boolean>(GGUF.ReadTensorFloat32('t_f32', ValuesF32)).ToBe(True);
      Expect<Boolean>(Abs(ValuesF32[0] - 3.25) < 1e-6).ToBe(True);
      Expect<Boolean>(Abs(ValuesF32[1] + 4.5) < 1e-6).ToBe(True);

      Expect<Boolean>(GGUF.ReadTensorFloat32('t_f16', ValuesF16)).ToBe(True);
      Expect<Boolean>(Abs(ValuesF16[0] - 0.5) < 1e-4).ToBe(True);
      Expect<Boolean>(Abs(ValuesF16[1] + 2.0) < 1e-4).ToBe(True);

      Expect<Boolean>(GGUF.ReadTensorFloat32('t_bf16', ValuesBF16)).ToBe(True);
      Expect<Boolean>(Abs(ValuesBF16[0] - 2.0) < 1e-6).ToBe(True);
      Expect<Boolean>(Abs(ValuesBF16[1] + 1.0) < 1e-6).ToBe(True);

      Expect<Boolean>(GGUF.ReadTensorFloat32('t_q8', ValuesQ8)).ToBe(True);
      Expect<Integer>(Length(ValuesQ8)).ToBe(32);
      Expect<Boolean>(Abs(ValuesQ8[0] - (-4.0)) < 1e-4).ToBe(True);
      Expect<Boolean>(Abs(ValuesQ8[16]) < 1e-4).ToBe(True);
      Expect<Boolean>(Abs(ValuesQ8[31] - (15.0 * 0.25)) < 1e-4).ToBe(True);
    finally
      GGUF.Free;
    end;
  finally
    Stream.Free;
  end;
end;

procedure TGGUFSuite.SetupTests;
begin
  Test('FP16 and BF16 scalar conversions', TestHalfAndBFloatConversions);
  Test('parse GGUF v3 metadata and F32/F16/BF16/Q8_0 tensors',
    TestSyntheticGGUFv3AllTensorTypes);
end;

begin
  TestRunnerProgram.AddSuite(
    TGGUFSuite.Create('Takt.GGUF: container and dequantization'));
  TestRunnerProgram.Run;
end.
