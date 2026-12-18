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
    procedure TestHalfAndBFloatEdgeCases;
    procedure TestSyntheticGGUFVersionThreeAllTypes;
    procedure TestZeroCountAndVersionTwoFiles;
    procedure TestCreateFromFileBadMagicNoDoubleFree;
    procedure TestMalformedAndBoundaryGGUFRejected;
  end;

procedure WriteUnsignedDoubleWord(const AStream: TStream;
  const AValue: UInt32);
begin
  AStream.WriteBuffer(AValue, SizeOf(AValue));
end;

procedure WriteUnsignedQuadWord(const AStream: TStream; const AValue: UInt64);
begin
  AStream.WriteBuffer(AValue, SizeOf(AValue));
end;

procedure WriteSingleFloat(const AStream: TStream; const AValue: Single);
begin
  AStream.WriteBuffer(AValue, SizeOf(AValue));
end;

procedure WriteGGUFString(const AStream: TStream; const AText: UTF8String);
begin
  WriteUnsignedQuadWord(AStream, UInt64(Length(AText)));
  if Length(AText) > 0 then
    AStream.WriteBuffer(AText[1], Length(AText));
end;

procedure PadToAlignment(const AStream: TStream; const AAlignment: UInt64);
var
  ZeroByte: Byte;
  Remainder: UInt64;
  PadCount: UInt64;
  I: Int64;
begin
  Remainder := UInt64(AStream.Position) mod AAlignment;
  if Remainder = 0 then
    Exit;
  ZeroByte := 0;
  PadCount := AAlignment - Remainder;
  for I := 0 to Int64(PadCount) - 1 do
    AStream.WriteBuffer(ZeroByte, 1);
end;

procedure TGGUFSuite.TestHalfAndBFloatEdgeCases;
var
  HalfValue: UInt16;
  BFloatTwo: UInt16;
  NanBits: UInt32;
  NanFloat: Single;
  NegZero: Single;
begin
  Expect<Boolean>(Abs(TaktHalfToSingle(TaktSingleToHalf(1.5)) - 1.5) < 1e-4)
    .ToBe(True);
  Expect<Boolean>(Abs(TaktHalfToSingle(TaktSingleToHalf(-0.25)) + 0.25) < 1e-4)
    .ToBe(True);

  // Negative zero preserves sign bit
  NegZero := -0.0;
  HalfValue := TaktSingleToHalf(NegZero);
  Expect<Integer>(HalfValue).ToBe($8000);
  Expect<Boolean>(TaktHalfToSingle(HalfValue) = 0.0).ToBe(True);

  // Quiet NaN with low payload bit stays NaN (must not turn into +Inf)
  NanBits := $7F800001;
  NanFloat := PSingle(@NanBits)^;
  HalfValue := TaktSingleToHalf(NanFloat);
  Expect<Boolean>(IsNan(TaktHalfToSingle(HalfValue))).ToBe(True);

  // +Infinity stays +Infinity
  Expect<Boolean>(IsInfinite(TaktHalfToSingle(TaktSingleToHalf(Infinity))))
    .ToBe(True);

  // Subnormal round-trip (2^-15 = 3.0517578125e-5 -> $0200)
  HalfValue := TaktSingleToHalf(3.0517578125e-5);
  Expect<Integer>(HalfValue).ToBe($0200);
  Expect<Boolean>(Abs(TaktHalfToSingle(HalfValue) - 3.0517578125e-5) < 1e-9)
    .ToBe(True);

  // Round ties to even: 1.0 + 0.5 ULP (1 + 2^-11) -> 1.0 ($3C00),
  // while 1.0 + 1.5 ULP (1 + 3*2^-11) -> $3C02 (even).
  Expect<Integer>(TaktSingleToHalf(1.0 + (1.0 / 2048.0))).ToBe($3C00);
  Expect<Integer>(TaktSingleToHalf(1.0 + (3.0 / 2048.0))).ToBe($3C02);

  BFloatTwo := $4000;
  Expect<Boolean>(Abs(TaktBFloat16ToSingle(BFloatTwo) - 2.0) < 1e-6).ToBe(True);
end;

procedure TGGUFSuite.TestSyntheticGGUFVersionThreeAllTypes;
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
  ValuesSingle: TSingleArray;
  ValuesHalf: TSingleArray;
  ValuesBFloat: TSingleArray;
  ValuesQuant: TSingleArray;
  HalfData: array[0..1] of UInt16;
  BFloatData: array[0..1] of UInt16;
  QuantBlock: array[0..33] of Byte;
  ScaleBits: UInt16;
  I: Integer;
  BoolByte: Byte;
begin
  Stream := TMemoryStream.Create;
  try
    // Header: magic 'GGUF', version 3, 4 tensors, 7 KV entries (alignment = 64)
    WriteUnsignedDoubleWord(Stream, $46554747);
    WriteUnsignedDoubleWord(Stream, 3);
    WriteUnsignedQuadWord(Stream, 4);
    WriteUnsignedQuadWord(Stream, 7);

    WriteGGUFString(Stream, 'general.architecture');
    WriteUnsignedDoubleWord(Stream, Ord(gvtString));
    WriteGGUFString(Stream, 'modern-bert');

    WriteGGUFString(Stream, 'general.alignment');
    WriteUnsignedDoubleWord(Stream, Ord(gvtUInt32));
    WriteUnsignedDoubleWord(Stream, 64);

    WriteGGUFString(Stream, 'modern-bert.block_count');
    WriteUnsignedDoubleWord(Stream, Ord(gvtUInt32));
    WriteUnsignedDoubleWord(Stream, 2);

    WriteGGUFString(Stream, 'modern-bert.decision.temperature.choice');
    WriteUnsignedDoubleWord(Stream, Ord(gvtFloat32));
    WriteSingleFloat(Stream, 1.5);

    WriteGGUFString(Stream, 'modern-bert.attention.causal');
    WriteUnsignedDoubleWord(Stream, Ord(gvtBool));
    BoolByte := 0;
    Stream.WriteBuffer(BoolByte, 1);

    WriteGGUFString(Stream, 'tokenizer.ggml.tokens');
    WriteUnsignedDoubleWord(Stream, Ord(gvtArray));
    WriteUnsignedDoubleWord(Stream, Ord(gvtString));
    WriteUnsignedQuadWord(Stream, 2);
    WriteGGUFString(Stream, '[CLS]');
    WriteGGUFString(Stream, '[SEP]');

    WriteGGUFString(Stream, 'modern-bert.feed_forward_length');
    WriteUnsignedDoubleWord(Stream, Ord(gvtArray));
    WriteUnsignedDoubleWord(Stream, Ord(gvtInt32));
    WriteUnsignedQuadWord(Stream, 2);
    WriteUnsignedDoubleWord(Stream, 64);
    WriteUnsignedDoubleWord(Stream, 128);

    // Tensors aligned on 64-byte boundaries
    WriteGGUFString(Stream, 'tensor_single');
    WriteUnsignedDoubleWord(Stream, 1);
    WriteUnsignedQuadWord(Stream, 2);
    WriteUnsignedDoubleWord(Stream, GGML_TYPE_F32);
    WriteUnsignedQuadWord(Stream, 0);

    WriteGGUFString(Stream, 'tensor_half');
    WriteUnsignedDoubleWord(Stream, 1);
    WriteUnsignedQuadWord(Stream, 2);
    WriteUnsignedDoubleWord(Stream, GGML_TYPE_F16);
    WriteUnsignedQuadWord(Stream, 64);

    WriteGGUFString(Stream, 'tensor_bfloat');
    WriteUnsignedDoubleWord(Stream, 1);
    WriteUnsignedQuadWord(Stream, 2);
    WriteUnsignedDoubleWord(Stream, GGML_TYPE_BF16);
    WriteUnsignedQuadWord(Stream, 128);

    WriteGGUFString(Stream, 'tensor_quant');
    WriteUnsignedDoubleWord(Stream, 1);
    WriteUnsignedQuadWord(Stream, 32);
    WriteUnsignedDoubleWord(Stream, GGML_TYPE_Q8_0);
    WriteUnsignedQuadWord(Stream, 192);

    PadToAlignment(Stream, 64);

    WriteSingleFloat(Stream, 3.25);
    WriteSingleFloat(Stream, -4.5);
    PadToAlignment(Stream, 64);

    HalfData[0] := TaktSingleToHalf(0.5);
    HalfData[1] := TaktSingleToHalf(-2.0);
    Stream.WriteBuffer(HalfData[0], SizeOf(HalfData));
    PadToAlignment(Stream, 64);

    BFloatData[0] := $4000;
    BFloatData[1] := $BF80;
    Stream.WriteBuffer(BFloatData[0], SizeOf(BFloatData));
    PadToAlignment(Stream, 64);

    ScaleBits := TaktSingleToHalf(0.25);
    Move(ScaleBits, QuantBlock[0], 2);
    for I := 0 to 31 do
      QuantBlock[2 + I] := Byte(ShortInt(I - 16));
    Stream.WriteBuffer(QuantBlock[0], SizeOf(QuantBlock));

    GGUF := TTaktGGUFFile.CreateFromStream(Stream, False);
    try
      Expect<Integer>(GGUF.Version).ToBe(3);
      Expect<Integer>(Integer(GGUF.Alignment)).ToBe(64);
      Expect<Integer>(GGUF.MetadataCount).ToBe(7);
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
      Expect<string>(string(Tokens[1])).ToBe('[SEP]');

      Expect<Boolean>(GGUF.TryGetInt32Array('modern-bert.feed_forward_length',
        FeedForward)).ToBe(True);
      Expect<Integer>(FeedForward[1]).ToBe(128);

      PrefixedKeys := GGUF.FindMetadataKeysWithPrefix(
        'modern-bert.decision.temperature.');
      Expect<Integer>(Length(PrefixedKeys)).ToBe(1);

      Expect<Boolean>(GGUF.ReadTensorFloat32('tensor_single', ValuesSingle))
        .ToBe(True);
      Expect<Boolean>(Abs(ValuesSingle[0] - 3.25) < 1e-6).ToBe(True);
      Expect<Boolean>(Abs(ValuesSingle[1] + 4.5) < 1e-6).ToBe(True);

      Expect<Boolean>(GGUF.ReadTensorFloat32('tensor_half', ValuesHalf))
        .ToBe(True);
      Expect<Boolean>(Abs(ValuesHalf[0] - 0.5) < 1e-4).ToBe(True);
      Expect<Boolean>(Abs(ValuesHalf[1] + 2.0) < 1e-4).ToBe(True);

      Expect<Boolean>(GGUF.ReadTensorFloat32('tensor_bfloat', ValuesBFloat))
        .ToBe(True);
      Expect<Boolean>(Abs(ValuesBFloat[0] - 2.0) < 1e-6).ToBe(True);
      Expect<Boolean>(Abs(ValuesBFloat[1] + 1.0) < 1e-6).ToBe(True);

      Expect<Boolean>(GGUF.ReadTensorFloat32('tensor_quant', ValuesQuant))
        .ToBe(True);
      Expect<Integer>(Length(ValuesQuant)).ToBe(32);
      Expect<Boolean>(Abs(ValuesQuant[0] - (-4.0)) < 1e-4).ToBe(True);
      Expect<Boolean>(Abs(ValuesQuant[31] - (15.0 * 0.25)) < 1e-4).ToBe(True);
    finally
      GGUF.Free;
    end;
  finally
    Stream.Free;
  end;
end;

procedure TGGUFSuite.TestZeroCountAndVersionTwoFiles;
var
  Stream: TMemoryStream;
  GGUF: TTaktGGUFFile;
begin
  // Valid GGUF v2 with 0 tensors and 0 metadata entries
  Stream := TMemoryStream.Create;
  try
    WriteUnsignedDoubleWord(Stream, $46554747);
    WriteUnsignedDoubleWord(Stream, 2);
    WriteUnsignedQuadWord(Stream, 0);
    WriteUnsignedQuadWord(Stream, 0);

    GGUF := TTaktGGUFFile.CreateFromStream(Stream, False);
    try
      Expect<Integer>(GGUF.Version).ToBe(2);
      Expect<Integer>(GGUF.MetadataCount).ToBe(0);
      Expect<Integer>(GGUF.TensorCount).ToBe(0);
    finally
      GGUF.Free;
    end;
  finally
    Stream.Free;
  end;
end;

procedure TGGUFSuite.TestCreateFromFileBadMagicNoDoubleFree;
var
  TempFile: string;
  FileStream: TFileStream;
  Junk: RawByteString;
  GGUF: TTaktGGUFFile;
  RaisedBadMagic: Boolean;
begin
  TempFile := IncludeTrailingPathDelimiter(GetTempDir(False)) +
    'takt-bad-magic-' + IntToStr(GetTickCount64) + '.gguf';
  Junk := 'NOT_A_GGUF_FILE_PAYLOAD';
  FileStream := TFileStream.Create(TempFile, fmCreate);
  try
    FileStream.WriteBuffer(Junk[1], Length(Junk));
  finally
    FileStream.Free;
  end;

  RaisedBadMagic := False;
  try
    try
      GGUF := TTaktGGUFFile.CreateFromFile(TempFile);
      GGUF.Free;
    except
      on Error: Exception do
        RaisedBadMagic := Pos('bad magic', Error.Message) > 0;
    end;
  finally
    DeleteFile(TempFile);
  end;
  Expect<Boolean>(RaisedBadMagic).ToBe(True);
end;

procedure TGGUFSuite.TestMalformedAndBoundaryGGUFRejected;
var
  Stream: TMemoryStream;
  GGUF: TTaktGGUFFile;
  Rejected: Boolean;
begin
  // Non-power-of-two alignment (3) must be rejected
  Stream := TMemoryStream.Create;
  try
    WriteUnsignedDoubleWord(Stream, $46554747);
    WriteUnsignedDoubleWord(Stream, 3);
    WriteUnsignedQuadWord(Stream, 0);
    WriteUnsignedQuadWord(Stream, 1);
    WriteGGUFString(Stream, 'general.alignment');
    WriteUnsignedDoubleWord(Stream, Ord(gvtUInt32));
    WriteUnsignedDoubleWord(Stream, 3);

    Rejected := False;
    try
      GGUF := TTaktGGUFFile.CreateFromStream(Stream, False);
      GGUF.Free;
    except
      on Error: Exception do
        Rejected := Pos('power of two', Error.Message) > 0;
    end;
    Expect<Boolean>(Rejected).ToBe(True);
  finally
    Stream.Free;
  end;

  // Non-multiple-of-32 Q8_0 tensor size must be rejected
  Rejected := False;
  try
    TaktGGMLTensorByteSize(GGML_TYPE_Q8_0, 30);
  except
    on Error: Exception do
      Rejected := Pos('divisible by block size', Error.Message) > 0;
  end;
  Expect<Boolean>(Rejected).ToBe(True);

  // Oversized string length in tiny file must fail before allocation
  Stream := TMemoryStream.Create;
  try
    WriteUnsignedDoubleWord(Stream, $46554747);
    WriteUnsignedDoubleWord(Stream, 3);
    WriteUnsignedQuadWord(Stream, 0);
    WriteUnsignedQuadWord(Stream, 1);
    WriteUnsignedQuadWord(Stream, UInt64(1) shl 40);
    WriteUnsignedQuadWord(Stream, 0);
    WriteUnsignedQuadWord(Stream, 0);

    Rejected := False;
    try
      GGUF := TTaktGGUFFile.CreateFromStream(Stream, False);
      GGUF.Free;
    except
      on Error: Exception do
        Rejected := Pos('truncated', Error.Message) > 0;
    end;
    Expect<Boolean>(Rejected).ToBe(True);
  finally
    Stream.Free;
  end;
end;

procedure TGGUFSuite.SetupTests;
begin
  Test('FP16 and BF16 edge conversions and ties-to-even',
    TestHalfAndBFloatEdgeCases);
  Test('parse GGUF v3 metadata, alignment 64, and F32/F16/BF16/Q8_0 tensors',
    TestSyntheticGGUFVersionThreeAllTypes);
  Test('load valid GGUF v2 with zero tensors and zero metadata',
    TestZeroCountAndVersionTwoFiles);
  Test('CreateFromFile raises bad-magic cleanly without double-free',
    TestCreateFromFileBadMagicNoDoubleFree);
  Test('reject invalid alignment, bad Q8_0 shape, and oversized lengths',
    TestMalformedAndBoundaryGGUFRejected);
end;

begin
  TestRunnerProgram.AddSuite(
    TGGUFSuite.Create('Takt.GGUF: container and dequantization'));
  TestRunnerProgram.Run;
end.
