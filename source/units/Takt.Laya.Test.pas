program Takt.Laya.Test;

{$I Takt.Shared.inc}

uses
  Classes,
  SysUtils,

  Takt.Engine,
  Takt.GGUF,
  Takt.Laya,
  Takt.Laya.Prompt,
  Takt.Laya.Weights,
  Takt.Metal,
  Takt.Quant,
  TestingPascalLibrary;

type
  TTensorBlob = record
    Name: UTF8String;
    DimensionCount: UInt32;
    Dimensions: array[0..1] of UInt64;
    TensorType: UInt32;
    Bytes: TBytes;
    Offset: UInt64;
  end;
  TTensorBlobArray = array of TTensorBlob;

  TLayaSuite = class(TTestSuite)
  public
    procedure SetupTests; override;
    procedure TestSyntheticLayaCPUForwardAndBatch;
    procedure TestSyntheticLayaMetalMatchesCPU;
    procedure TestMalformedTensorShapeRejected;
    procedure TestValidateLayaInputGuards;
    procedure TestUnloadRefusesSubsequentDecide;
  end;

procedure WriteUInt32(const AStream: TStream; const AValue: UInt32);
begin
  AStream.WriteBuffer(AValue, SizeOf(AValue));
end;

procedure WriteUInt64(const AStream: TStream; const AValue: UInt64);
begin
  AStream.WriteBuffer(AValue, SizeOf(AValue));
end;

procedure WriteFloat32(const AStream: TStream; const AValue: Single);
begin
  AStream.WriteBuffer(AValue, SizeOf(AValue));
end;

procedure WriteGGUFString(const AStream: TStream; const AText: UTF8String);
begin
  WriteUInt64(AStream, UInt64(Length(AText)));
  if Length(AText) > 0 then
    AStream.WriteBuffer(AText[1], Length(AText));
end;

procedure WriteKVString(const AStream: TStream; var AKVCount: UInt64;
  const AKey, AValue: UTF8String);
begin
  WriteGGUFString(AStream, AKey);
  WriteUInt32(AStream, Ord(gvtString));
  WriteGGUFString(AStream, AValue);
  Inc(AKVCount);
end;

procedure WriteKVUInt32(const AStream: TStream; var AKVCount: UInt64;
  const AKey: UTF8String; const AValue: UInt32);
begin
  WriteGGUFString(AStream, AKey);
  WriteUInt32(AStream, Ord(gvtUInt32));
  WriteUInt32(AStream, AValue);
  Inc(AKVCount);
end;

procedure WriteKVFloat32(const AStream: TStream; var AKVCount: UInt64;
  const AKey: UTF8String; const AValue: Single);
begin
  WriteGGUFString(AStream, AKey);
  WriteUInt32(AStream, Ord(gvtFloat32));
  WriteFloat32(AStream, AValue);
  Inc(AKVCount);
end;

procedure AlignStream(const AStream: TStream; const AAlignment: UInt64);
var
  ZeroBytes: array[0..31] of Byte;
  Remainder: UInt64;
  PadLength: UInt64;
begin
  Remainder := UInt64(AStream.Position) mod AAlignment;
  if Remainder = 0 then
    Exit;
  PadLength := AAlignment - Remainder;
  FillChar(ZeroBytes, SizeOf(ZeroBytes), 0);
  while PadLength > 0 do
  begin
    if PadLength >= SizeOf(ZeroBytes) then
    begin
      AStream.WriteBuffer(ZeroBytes[0], SizeOf(ZeroBytes));
      Dec(PadLength, SizeOf(ZeroBytes));
    end
    else
    begin
      AStream.WriteBuffer(ZeroBytes[0], PadLength);
      PadLength := 0;
    end;
  end;
end;

function MakeDeterministicFloat(const ASeed, AIndex: Integer;
  const AScale: Single): Single;
var
  Mixed: UInt64;
begin
  Mixed := (UInt64(UInt32(ASeed)) * 2654435761) xor
    (UInt64(UInt32(AIndex)) * 2246822519);
  Mixed := (Mixed xor (Mixed shr 16)) and $FFFFFFFF;
  Mixed := (Mixed * 2246822519) and $FFFFFFFF;
  Mixed := (Mixed xor (Mixed shr 13)) and $FFFF;
  Result := ((Integer(Mixed) / 32768.0) - 1.0) * AScale;
end;

function AppendTensorEntry(var ATensors: TTensorBlobArray;
  const AName: UTF8String; const ADimensionZero, ADimensionOne: UInt64;
  const ATensorType: UInt32; const AByteLength: Int64;
  out AElementCount: Int64): Integer;
begin
  Result := Length(ATensors);
  SetLength(ATensors, Result + 1);
  ATensors[Result].Name := AName;
  if ADimensionOne > 0 then
  begin
    ATensors[Result].DimensionCount := 2;
    ATensors[Result].Dimensions[0] := ADimensionZero;
    ATensors[Result].Dimensions[1] := ADimensionOne;
    AElementCount := Int64(ADimensionZero * ADimensionOne);
  end
  else
  begin
    ATensors[Result].DimensionCount := 1;
    ATensors[Result].Dimensions[0] := ADimensionZero;
    ATensors[Result].Dimensions[1] := 0;
    AElementCount := Int64(ADimensionZero);
  end;
  ATensors[Result].TensorType := ATensorType;
  SetLength(ATensors[Result].Bytes, AByteLength);
end;

procedure AddFloat32Tensor(var ATensors: TTensorBlobArray;
  const AName: UTF8String; const ADimensionZero, ADimensionOne: UInt64;
  const ASeed: Integer; const AScale: Single; const AOffsetBias: Single = 0.0);
var
  Index: Integer;
  Count: Int64;
  I: Integer;
  Destination: PSingle;
begin
  if ADimensionOne > 0 then
    Count := Int64(ADimensionZero * ADimensionOne)
  else
    Count := Int64(ADimensionZero);
  Index := AppendTensorEntry(ATensors, AName, ADimensionZero, ADimensionOne,
    GGML_TYPE_F32, Count * SizeOf(Single), Count);
  Destination := PSingle(@ATensors[Index].Bytes[0]);
  for I := 0 to Count - 1 do
    Destination[I] := AOffsetBias + MakeDeterministicFloat(ASeed, I, AScale);
end;

procedure AddFloat16MatrixTensor(var ATensors: TTensorBlobArray;
  const AName: UTF8String; const AColumns, ARows: UInt64;
  const ASeed: Integer; const AScale: Single);
var
  Index: Integer;
  Count: Int64;
  I: Integer;
  Destination: PUInt16;
begin
  Count := Int64(AColumns * ARows);
  Index := AppendTensorEntry(ATensors, AName, AColumns, ARows, GGML_TYPE_F16,
    Count * SizeOf(UInt16), Count);
  Destination := PUInt16(@ATensors[Index].Bytes[0]);
  for I := 0 to Count - 1 do
    Destination[I] := TaktSingleToHalf(MakeDeterministicFloat(ASeed, I, AScale));
end;

procedure AddQ8MatrixTensor(var ATensors: TTensorBlobArray;
  const AName: UTF8String; const AColumns, ARows: UInt64;
  const ASeed: Integer; const AScale: Single);
var
  Index: Integer;
  ElementCount: Int64;
  BlockCount: Int64;
  BlockIndex: Int64;
  Lane: Integer;
  ScaleBits: UInt16;
  QuantizedValue: ShortInt;
  BlockOffset: Int64;
begin
  ElementCount := Int64(AColumns * ARows);
  BlockCount := ElementCount div Q8_0_BLOCK_ELEMENTS;
  Index := AppendTensorEntry(ATensors, AName, AColumns, ARows, GGML_TYPE_Q8_0,
    BlockCount * Q8_0_BLOCK_BYTES, ElementCount);

  ScaleBits := TaktSingleToHalf(AScale / 64.0);
  for BlockIndex := 0 to BlockCount - 1 do
  begin
    BlockOffset := BlockIndex * Q8_0_BLOCK_BYTES;
    PUInt16(@ATensors[Index].Bytes[BlockOffset])^ := ScaleBits;
    for Lane := 0 to Q8_0_BLOCK_ELEMENTS - 1 do
    begin
      QuantizedValue := ShortInt(Round(MakeDeterministicFloat(ASeed,
        Integer(BlockIndex * Q8_0_BLOCK_ELEMENTS + Lane), 60.0)));
      ATensors[Index].Bytes[BlockOffset + 2 + Lane] := Byte(QuantizedValue);
    end;
  end;
end;

procedure AddBFloat16Tensor(var ATensors: TTensorBlobArray;
  const AName: UTF8String; const ADimensionZero, ADimensionOne: UInt64;
  const ASeed: Integer; const AScale: Single);
var
  Index: Integer;
  Count: Int64;
  I: Integer;
  Sample: Single;
  Bits: UInt32;
  Destination: PUInt16;
begin
  if ADimensionOne > 0 then
    Count := Int64(ADimensionZero * ADimensionOne)
  else
    Count := Int64(ADimensionZero);
  Index := AppendTensorEntry(ATensors, AName, ADimensionZero, ADimensionOne,
    GGML_TYPE_BF16, Count * SizeOf(UInt16), Count);
  Destination := PUInt16(@ATensors[Index].Bytes[0]);
  for I := 0 to Count - 1 do
  begin
    Sample := MakeDeterministicFloat(ASeed, I, AScale);
    Bits := PUInt32(@Sample)^;
    Destination[I] := UInt16(Bits shr 16);
  end;
end;

function BuildSyntheticLayaGGUFStream(
  const ATruncateTokenTypes: Boolean = False): TMemoryStream;
const
  VOCAB_SIZE = 32;
  HIDDEN_SIZE = 128;
  HEAD_COUNT = 2;
  ENCODER_LAYER_COUNT = 2;
  DECISION_LAYER_COUNT = 1;
  TOTAL_LAYER_COUNT = ENCODER_LAYER_COUNT + DECISION_LAYER_COUNT;
  ENCODER_INTERMEDIATE_SIZE = 128;
  DECISION_INTERMEDIATE_SIZE = 256;
var
  Tensors: TTensorBlobArray;
  I: Integer;
  Prefix: UTF8String;
  OffsetCursor: UInt64;
  Remainder: UInt64;
  KVCount: UInt64;
  TokenTypeRows: UInt64;
  VocabTokens: array[0..VOCAB_SIZE - 1] of UTF8String;
begin
  SetLength(Tensors, 0);

  if ATruncateTokenTypes then
    TokenTypeRows := 1
  else
    TokenTypeRows := 3;

  // Core embeddings and norms (head_dim = 128 / 2 = 64, exercising 2 SIMD groups).
  AddQ8MatrixTensor(Tensors, 'token_embd.weight', HIDDEN_SIZE, VOCAB_SIZE,
    11, 0.4);
  AddFloat32Tensor(Tensors, 'token_embd_norm.weight', HIDDEN_SIZE, 0,
    12, 0.05, 1.0);
  AddFloat32Tensor(Tensors, 'output_norm.weight', HIDDEN_SIZE, 0,
    13, 0.05, 1.0);
  AddFloat32Tensor(Tensors, 'token_types.weight', HIDDEN_SIZE, TokenTypeRows,
    14, 0.1, 0.0);

  // Scorer tensors (including BF16 cls.output.weight matching real Laya-Q8_0).
  AddFloat32Tensor(Tensors, 'cls.norm.weight', HIDDEN_SIZE, 0, 21, 0.05, 1.0);
  AddFloat32Tensor(Tensors, 'cls.norm.bias', HIDDEN_SIZE, 0, 22, 0.05, 0.0);
  AddQ8MatrixTensor(Tensors, 'cls.weight', HIDDEN_SIZE, HIDDEN_SIZE, 23, 0.2);
  AddFloat32Tensor(Tensors, 'cls.bias', HIDDEN_SIZE, 0, 24, 0.05, 0.0);
  AddBFloat16Tensor(Tensors, 'cls.output.weight', HIDDEN_SIZE, 0, 25, 0.3);
  AddFloat32Tensor(Tensors, 'cls.output.bias', 1, 0, 26, 0.05, 0.0);

  // Encoder layers 0..1: mix Q8_0, F16, and BF16 layer matrices to exercise
  // every Metal upload/dequant path.
  for I := 0 to ENCODER_LAYER_COUNT - 1 do
  begin
    Prefix := UTF8String('blk.' + IntToStr(I) + '.');
    if I > 0 then
      AddFloat32Tensor(Tensors, Prefix + 'attn_norm.weight', HIDDEN_SIZE, 0,
        100 + I, 0.05, 1.0);
    AddQ8MatrixTensor(Tensors, Prefix + 'attn_qkv.weight', HIDDEN_SIZE,
      3 * HIDDEN_SIZE, 110 + I, 0.15);
    if I = 0 then
      AddFloat16MatrixTensor(Tensors, Prefix + 'attn_output.weight',
        HIDDEN_SIZE, HIDDEN_SIZE, 120 + I, 0.15)
    else
      AddBFloat16Tensor(Tensors, Prefix + 'attn_output.weight',
        HIDDEN_SIZE, HIDDEN_SIZE, 120 + I, 0.15);
    AddFloat32Tensor(Tensors, Prefix + 'ffn_norm.weight', HIDDEN_SIZE, 0,
      130 + I, 0.05, 1.0);
    AddQ8MatrixTensor(Tensors, Prefix + 'ffn_up.weight', HIDDEN_SIZE,
      2 * ENCODER_INTERMEDIATE_SIZE, 140 + I, 0.15);
    AddQ8MatrixTensor(Tensors, Prefix + 'ffn_down.weight',
      ENCODER_INTERMEDIATE_SIZE, HIDDEN_SIZE, 150 + I, 0.15);
  end;

  // Decision layer 2 (full Pre-LN with biases, ReLU FFN).
  Prefix := 'blk.2.';
  AddFloat32Tensor(Tensors, Prefix + 'attn_norm.weight', HIDDEN_SIZE, 0,
    201, 0.05, 1.0);
  AddFloat32Tensor(Tensors, Prefix + 'attn_norm.bias', HIDDEN_SIZE, 0,
    202, 0.05, 0.0);
  AddQ8MatrixTensor(Tensors, Prefix + 'attn_qkv.weight', HIDDEN_SIZE,
    3 * HIDDEN_SIZE, 203, 0.15);
  AddFloat32Tensor(Tensors, Prefix + 'attn_qkv.bias', 3 * HIDDEN_SIZE, 0,
    204, 0.05, 0.0);
  AddQ8MatrixTensor(Tensors, Prefix + 'attn_output.weight', HIDDEN_SIZE,
    HIDDEN_SIZE, 205, 0.15);
  AddFloat32Tensor(Tensors, Prefix + 'attn_output.bias', HIDDEN_SIZE, 0,
    206, 0.05, 0.0);
  AddFloat32Tensor(Tensors, Prefix + 'ffn_norm.weight', HIDDEN_SIZE, 0,
    207, 0.05, 1.0);
  AddFloat32Tensor(Tensors, Prefix + 'ffn_norm.bias', HIDDEN_SIZE, 0,
    208, 0.05, 0.0);
  AddQ8MatrixTensor(Tensors, Prefix + 'ffn_up.weight', HIDDEN_SIZE,
    DECISION_INTERMEDIATE_SIZE, 209, 0.15);
  AddFloat32Tensor(Tensors, Prefix + 'ffn_up.bias', DECISION_INTERMEDIATE_SIZE,
    0, 210, 0.05, 0.0);
  AddQ8MatrixTensor(Tensors, Prefix + 'ffn_down.weight',
    DECISION_INTERMEDIATE_SIZE, HIDDEN_SIZE, 211, 0.15);
  AddFloat32Tensor(Tensors, Prefix + 'ffn_down.bias', HIDDEN_SIZE, 0,
    212, 0.05, 0.0);

  OffsetCursor := 0;
  for I := 0 to High(Tensors) do
  begin
    Tensors[I].Offset := OffsetCursor;
    Inc(OffsetCursor, UInt64(Length(Tensors[I].Bytes)));
    Remainder := OffsetCursor mod 32;
    if Remainder <> 0 then
      Inc(OffsetCursor, 32 - Remainder);
  end;

  VocabTokens[0] := '[UNK]';
  VocabTokens[1] := '[CLS]';
  VocabTokens[2] := '[SEP]';
  VocabTokens[3] := '[PAD]';
  VocabTokens[4] := '[MASK]';
  for I := 5 to VOCAB_SIZE - 1 do
    VocabTokens[I] := UTF8String(AnsiChar(Ord('a') + (I - 5)));

  Result := TMemoryStream.Create;
  KVCount := 0;
  WriteUInt32(Result, $46554747);
  WriteUInt32(Result, 3);
  WriteUInt64(Result, UInt64(Length(Tensors)));
  WriteUInt64(Result, 0);

  WriteKVString(Result, KVCount, 'general.architecture', 'modern-bert');
  WriteKVString(Result, KVCount, 'general.name', 'SyntheticLaya');
  WriteKVString(Result, KVCount, 'modern-bert.decision.type', 'laya');
  WriteKVUInt32(Result, KVCount, 'modern-bert.vocab_size', VOCAB_SIZE);
  WriteKVUInt32(Result, KVCount, 'modern-bert.embedding_length', HIDDEN_SIZE);
  WriteKVUInt32(Result, KVCount, 'modern-bert.block_count', TOTAL_LAYER_COUNT);
  WriteKVUInt32(Result, KVCount, 'modern-bert.decision.block_count',
    DECISION_LAYER_COUNT);
  WriteKVUInt32(Result, KVCount, 'modern-bert.attention.head_count', HEAD_COUNT);

  WriteGGUFString(Result, 'modern-bert.feed_forward_length');
  WriteUInt32(Result, Ord(gvtArray));
  WriteUInt32(Result, Ord(gvtInt32));
  WriteUInt64(Result, TOTAL_LAYER_COUNT);
  WriteUInt32(Result, ENCODER_INTERMEDIATE_SIZE);
  WriteUInt32(Result, ENCODER_INTERMEDIATE_SIZE);
  WriteUInt32(Result, DECISION_INTERMEDIATE_SIZE);
  Inc(KVCount);

  WriteKVUInt32(Result, KVCount, 'modern-bert.context_length', 512);
  WriteKVUInt32(Result, KVCount, 'modern-bert.decision.max_head_tokens', 192);
  WriteKVFloat32(Result, KVCount, 'modern-bert.attention.layer_norm_epsilon',
    1e-5);
  // Non-default RoPE thetas, small sliding window (8), and bucketed choice.3_5
  // temperature key so metadata loading and masking are actively exercised.
  WriteKVFloat32(Result, KVCount, 'modern-bert.rope.freq_base', 50000.0);
  WriteKVFloat32(Result, KVCount, 'modern-bert.rope.freq_base_swa', 2500.0);
  WriteKVUInt32(Result, KVCount, 'modern-bert.attention.sliding_window', 8);
  WriteKVUInt32(Result, KVCount, 'modern-bert.attention.sliding_window_pattern',
    3);
  WriteKVFloat32(Result, KVCount, 'modern-bert.decision.temperature.choice',
    1.5);
  WriteKVFloat32(Result, KVCount, 'modern-bert.decision.temperature.choice.3_5',
    1.25);
  WriteKVString(Result, KVCount, 'tokenizer.ggml.model', 'gpt2');

  WriteGGUFString(Result, 'tokenizer.ggml.tokens');
  WriteUInt32(Result, Ord(gvtArray));
  WriteUInt32(Result, Ord(gvtString));
  WriteUInt64(Result, VOCAB_SIZE);
  for I := 0 to VOCAB_SIZE - 1 do
    WriteGGUFString(Result, VocabTokens[I]);
  Inc(KVCount);

  WriteGGUFString(Result, 'tokenizer.ggml.merges');
  WriteUInt32(Result, Ord(gvtArray));
  WriteUInt32(Result, Ord(gvtString));
  WriteUInt64(Result, 0);
  Inc(KVCount);

  WriteKVUInt32(Result, KVCount, 'tokenizer.ggml.bos_token_id', 1);
  WriteKVUInt32(Result, KVCount, 'tokenizer.ggml.eos_token_id', 2);
  WriteKVUInt32(Result, KVCount, 'tokenizer.ggml.padding_token_id', 3);
  WriteKVUInt32(Result, KVCount, 'tokenizer.ggml.mask_token_id', 4);
  WriteKVUInt32(Result, KVCount, 'tokenizer.ggml.unknown_token_id', 0);

  Result.Position := 16;
  WriteUInt64(Result, KVCount);
  Result.Position := Result.Size;

  for I := 0 to High(Tensors) do
  begin
    WriteGGUFString(Result, Tensors[I].Name);
    WriteUInt32(Result, Tensors[I].DimensionCount);
    WriteUInt64(Result, Tensors[I].Dimensions[0]);
    if Tensors[I].DimensionCount > 1 then
      WriteUInt64(Result, Tensors[I].Dimensions[1]);
    WriteUInt32(Result, Tensors[I].TensorType);
    WriteUInt64(Result, Tensors[I].Offset);
  end;

  AlignStream(Result, 32);
  for I := 0 to High(Tensors) do
  begin
    if Length(Tensors[I].Bytes) > 0 then
      Result.WriteBuffer(Tensors[I].Bytes[0], Length(Tensors[I].Bytes));
    AlignStream(Result, 32);
  end;
  Result.Position := 0;
end;

function BuildStandardQuestions: TTaktQuestionArray;
begin
  Result := nil;
  SetLength(Result, 3);
  Result[0] := TaktCreateChoiceQuestion('bucket', 'pick', [
    TaktCreateOption('alpha', 'abc'),
    TaktCreateOption('beta', 'def'),
    TaktCreateOption('gamma', 'ghi')
  ]);
  Result[1] := TaktCreateScoreQuestion('rank', 'score', ['low', 'high']);
  Result[2] := TaktCreateNoulQuestion('flag', 'holds');
end;

procedure TLayaSuite.TestSyntheticLayaCPUForwardAndBatch;
var
  Stream: TMemoryStream;
  Model: ITaktModel;
  Engine: IDecisionEngine;
  Questions: TTaktQuestionArray;
  Decision: TTaktDecisionResult;
  Items: TTaktBatchItemArray;
  BatchResult: TTaktBatchResult;
  ProbabilitySum: Double;
begin
  Stream := BuildSyntheticLayaGGUFStream;
  try
    Model := TTaktLayaModel.CreateFromStream(Stream, tlbCPU, False);
    Expect<string>(string(Model.Info.Name)).ToBe('SyntheticLaya');
    Expect<string>(string(Model.Info.Backend)).ToBe('cpu-reference');
    Expect<string>(string(Model.Info.Quantization)).ToBe('Q8_0');
    Expect<Integer>(Model.Info.LayerCount).ToBe(3);

    Engine := Model.CreateEngine;
    Questions := BuildStandardQuestions;

    Decision := Engine.Decide('abcdefghi', Questions);
    Expect<Boolean>(Decision.Ok).ToBe(True);
    Expect<Integer>(Length(Decision.Answers)).ToBe(3);
    Expect<Boolean>(Decision.Usage.InputTokens > 15).ToBe(True);

    ProbabilitySum := Decision.Answers[0].Probabilities[0].Probability +
      Decision.Answers[0].Probabilities[1].Probability +
      Decision.Answers[0].Probabilities[2].Probability;
    Expect<Boolean>(Abs(ProbabilitySum - 1.0) < 1e-6).ToBe(True);

    // Pinned golden outputs from tests/laya-golden.py (pure-Python reference)
    // covering choice (bucket temperature choice.3_5=1.25), score, and noul.
    Expect<string>(string(Decision.Answers[0].ChoiceKey)).ToBe('beta');
    Expect<Boolean>(
      Abs(Decision.Answers[0].Probabilities[0].Probability - 0.304739) < 1e-4
    ).ToBe(True);
    Expect<Boolean>(
      Abs(Decision.Answers[0].Probabilities[1].Probability - 0.432855) < 1e-4
    ).ToBe(True);
    Expect<Boolean>(
      Abs(Decision.Answers[0].Probabilities[2].Probability - 0.262407) < 1e-4
    ).ToBe(True);

    Expect<Boolean>(
      Abs(Decision.Answers[1].Probabilities[0].Probability - 0.472418) < 1e-4
    ).ToBe(True);
    Expect<Boolean>(
      Abs(Decision.Answers[1].Probabilities[1].Probability - 0.527582) < 1e-4
    ).ToBe(True);
    Expect<Boolean>(
      Abs(Decision.Answers[1].ScoreValue - 0.527582) < 1e-4
    ).ToBe(True);

    Expect<Boolean>(
      Abs(Decision.Answers[2].NoulProbability - 0.509494) < 1e-4
    ).ToBe(True);
    Expect<Boolean>(Decision.Answers[2].NoulValue).ToBe(True);

    SetLength(Items, 2);
    Items[0].State := 'ab';
    Items[0].Questions := Questions;
    Items[1].State := 'abcdefghijklmnop';
    Items[1].Questions := Questions;
    BatchResult := Engine.DecideBatch(Items);
    Expect<Boolean>(BatchResult.Ok).ToBe(True);
    Expect<Integer>(Length(BatchResult.Results)).ToBe(2);
    Expect<Boolean>(BatchResult.Results[1].Usage.InputTokens >
      BatchResult.Results[0].Usage.InputTokens).ToBe(True);
  finally
    Stream.Free;
  end;
end;

procedure TLayaSuite.TestSyntheticLayaMetalMatchesCPU;
var
  Stream: TMemoryStream;
  CPUModel: ITaktModel;
  MetalModel: ITaktModel;
  CPUEngine: IDecisionEngine;
  MetalEngine: IDecisionEngine;
  Questions: TTaktQuestionArray;
  CPUResult: TTaktDecisionResult;
  MetalResult: TTaktDecisionResult;
  QuestionIndex: Integer;
  ProbabilityIndex: Integer;
  Difference: Double;
begin
  Stream := BuildSyntheticLayaGGUFStream;
  try
    CPUModel := TTaktLayaModel.CreateFromStream(Stream, tlbCPU, False);
    Stream.Position := 0;
    MetalModel := TTaktLayaModel.CreateFromStream(Stream, tlbMetal, False);
    Expect<string>(string(MetalModel.Info.Backend)).ToBe('metal-mps');

    CPUEngine := CPUModel.CreateEngine;
    MetalEngine := MetalModel.CreateEngine;
    Questions := BuildStandardQuestions;

    CPUResult := CPUEngine.Decide('abcdefghi', Questions);
    MetalResult := MetalEngine.Decide('abcdefghi', Questions);

    Expect<Boolean>(CPUResult.Ok).ToBe(True);
    Expect<Boolean>(MetalResult.Ok).ToBe(True);
    for QuestionIndex := 0 to High(Questions) do
    begin
      Expect<string>(string(MetalResult.Answers[QuestionIndex].ChoiceKey))
        .ToBe(string(CPUResult.Answers[QuestionIndex].ChoiceKey));
      for ProbabilityIndex := 0 to High(CPUResult.Answers[QuestionIndex].Probabilities) do
      begin
        Difference := Abs(
          MetalResult.Answers[QuestionIndex].Probabilities[ProbabilityIndex].Probability -
          CPUResult.Answers[QuestionIndex].Probabilities[ProbabilityIndex].Probability);
        Expect<Boolean>(Difference < 1e-2).ToBe(True);
      end;
    end;
    Expect<Boolean>(
      Abs(MetalResult.Answers[1].ScoreValue - CPUResult.Answers[1].ScoreValue) < 1e-2
    ).ToBe(True);
    Expect<Boolean>(
      Abs(MetalResult.Answers[2].NoulProbability -
        CPUResult.Answers[2].NoulProbability) < 1e-2
    ).ToBe(True);
  finally
    Stream.Free;
  end;
end;

procedure TLayaSuite.TestMalformedTensorShapeRejected;
var
  Stream: TMemoryStream;
  ErrorMessage: string;
begin
  Stream := BuildSyntheticLayaGGUFStream(True);
  try
    ErrorMessage := '';
    try
      TTaktLayaModel.CreateFromStream(Stream, tlbCPU, False);
    except
      on Error: Exception do
        ErrorMessage := Error.Message;
    end;
    Expect<Boolean>(Pos('shape mismatch', ErrorMessage) > 0).ToBe(True);
  finally
    Stream.Free;
  end;
end;

function ExpectValidateRaises(const AConfig: TLayaConfig;
  const AEncoded: TLayaEncodedQuestion; const ASubstring: string): Boolean;
begin
  Result := False;
  try
    TaktValidateLayaInput(AConfig, AEncoded);
  except
    on Error: Exception do
      Result := Pos(ASubstring, Error.Message) > 0;
  end;
end;

procedure TLayaSuite.TestValidateLayaInputGuards;
var
  Config: TLayaConfig;
  Encoded: TLayaEncodedQuestion;
begin
  Config := Default(TLayaConfig);
  Config.VocabSize := 32;
  Config.MaxSequenceLength := 4;

  // Empty sequence
  Encoded := Default(TLayaEncodedQuestion);
  Expect<Boolean>(ExpectValidateRaises(Config, Encoded, 'empty sequence'))
    .ToBe(True);

  // Exceeds context length
  Encoded.Tokens := [1, 2, 3, 4, 5];
  Expect<Boolean>(ExpectValidateRaises(Config, Encoded, 'context length'))
    .ToBe(True);

  // Invalid question type index
  Encoded.Tokens := [1, 2];
  Encoded.QuestionTypeIndex := 3;
  Expect<Boolean>(ExpectValidateRaises(Config, Encoded, 'Question type index'))
    .ToBe(True);

  // Out-of-vocab token id
  Encoded.QuestionTypeIndex := 0;
  Encoded.Tokens := [1, 32];
  Expect<Boolean>(ExpectValidateRaises(Config, Encoded, 'vocab range'))
    .ToBe(True);

  // Out-of-bounds marker position
  Encoded.Tokens := [1, 4];
  Encoded.MarkerPositions := [2];
  Expect<Boolean>(ExpectValidateRaises(Config, Encoded, 'Marker position'))
    .ToBe(True);
end;

procedure TLayaSuite.TestUnloadRefusesSubsequentDecide;
var
  Stream: TMemoryStream;
  Model: ITaktModel;
  Engine: IDecisionEngine;
  Questions: TTaktQuestionArray;
  Decision: TTaktDecisionResult;
begin
  Stream := BuildSyntheticLayaGGUFStream;
  try
    Model := TTaktLayaModel.CreateFromStream(Stream, tlbAuto, False);
    Engine := Model.CreateEngine;
    Model.Unload;
    Expect<Boolean>(Model.IsLoaded).ToBe(False);

    SetLength(Questions, 1);
    Questions[0] := TaktCreateNoulQuestion('flag', 'ok');
    Decision := Engine.Decide('abc', Questions);
    Expect<Boolean>(Decision.Ok).ToBe(False);
  finally
    Stream.Free;
  end;
end;

procedure TLayaSuite.SetupTests;
begin
  Test('synthetic Laya Q8_0/F16/BF16 GGUF runs end-to-end on CPU reference backend',
    TestSyntheticLayaCPUForwardAndBatch);
  if TTaktMetalContext.IsAvailable then
    Test('synthetic Laya head_dim=64 GGUF on Metal MPS matches CPU reference',
      TestSyntheticLayaMetalMatchesCPU)
  else
    Skip('synthetic Laya head_dim=64 GGUF on Metal MPS matches CPU reference',
      TestSyntheticLayaMetalMatchesCPU, 'Metal GPU unavailable on this platform');
  Test('malformed GGUF tensor shape is rejected on load',
    TestMalformedTensorShapeRejected);
  Test('TaktValidateLayaInput rejects invalid sequence, token, type, and marker bounds',
    TestValidateLayaInputGuards);
  Test('unloaded Laya model safely refuses subsequent calls',
    TestUnloadRefusesSubsequentDecide);
end;

begin
  TestRunnerProgram.AddSuite(
    TLayaSuite.Create('Takt.Laya: end-to-end CPU and Metal parity'));
  TestRunnerProgram.Run;
end.
