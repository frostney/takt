program Takt.Laya.Test;

{$I Takt.Shared.inc}

uses
  Classes,
  Math,
  SysUtils,

  Takt.Engine,
  Takt.GGUF,
  Takt.Laya,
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

procedure WriteGGUFStr(const AStream: TStream; const AText: UTF8String);
begin
  WriteUInt64(AStream, UInt64(Length(AText)));
  if Length(AText) > 0 then
    AStream.WriteBuffer(AText[1], Length(AText));
end;

procedure AlignStream(const AStream: TStream; const AAlignment: UInt64);
var
  ZeroByte: Byte;
  Remainder: UInt64;
  I: Int64;
begin
  Remainder := UInt64(AStream.Position) mod AAlignment;
  if Remainder = 0 then
    Exit;
  ZeroByte := 0;
  for I := 0 to Int64(AAlignment - Remainder) - 1 do
    AStream.WriteBuffer(ZeroByte, 1);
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

procedure AddFloat32Tensor(var ATensors: TTensorBlobArray;
  const AName: UTF8String; const ADimZero, ADimOne: UInt64;
  const ASeed: Integer; const AScale: Single; const AOffsetBias: Single = 0.0);
var
  Index: Integer;
  Count: Int64;
  I: Integer;
  Val: Single;
begin
  Index := Length(ATensors);
  SetLength(ATensors, Index + 1);
  ATensors[Index].Name := AName;
  if ADimOne > 0 then
  begin
    ATensors[Index].DimensionCount := 2;
    ATensors[Index].Dimensions[0] := ADimZero;
    ATensors[Index].Dimensions[1] := ADimOne;
    Count := Int64(ADimZero * ADimOne);
  end
  else
  begin
    ATensors[Index].DimensionCount := 1;
    ATensors[Index].Dimensions[0] := ADimZero;
    ATensors[Index].Dimensions[1] := 0;
    Count := Int64(ADimZero);
  end;
  ATensors[Index].TensorType := GGML_TYPE_F32;
  SetLength(ATensors[Index].Bytes, Count * SizeOf(Single));
  for I := 0 to Count - 1 do
  begin
    Val := AOffsetBias + MakeDeterministicFloat(ASeed, I, AScale);
    Move(Val, ATensors[Index].Bytes[I * 4], 4);
  end;
end;

procedure AddQ8MatrixTensor(var ATensors: TTensorBlobArray;
  const AName: UTF8String; const ACols, ARows: UInt64;
  const ASeed: Integer; const AScale: Single);
var
  Index: Integer;
  ElementCount: Int64;
  BlockCount: Int64;
  BlockIndex: Int64;
  Lane: Integer;
  ScaleBits: UInt16;
  QuantVal: ShortInt;
  BlockOffset: Int64;
begin
  Index := Length(ATensors);
  SetLength(ATensors, Index + 1);
  ATensors[Index].Name := AName;
  ATensors[Index].DimensionCount := 2;
  ATensors[Index].Dimensions[0] := ACols;
  ATensors[Index].Dimensions[1] := ARows;
  ATensors[Index].TensorType := GGML_TYPE_Q8_0;
  ElementCount := Int64(ACols * ARows);
  BlockCount := ElementCount div Q8_0_BLOCK_ELEMENTS;
  SetLength(ATensors[Index].Bytes, BlockCount * Q8_0_BLOCK_BYTES);

  ScaleBits := TaktSingleToHalf(AScale / 64.0);
  for BlockIndex := 0 to BlockCount - 1 do
  begin
    BlockOffset := BlockIndex * Q8_0_BLOCK_BYTES;
    Move(ScaleBits, ATensors[Index].Bytes[BlockOffset], 2);
    for Lane := 0 to Q8_0_BLOCK_ELEMENTS - 1 do
    begin
      QuantVal := ShortInt(Round(MakeDeterministicFloat(ASeed,
        Integer(BlockIndex * 32 + Lane), 60.0)));
      ATensors[Index].Bytes[BlockOffset + 2 + Lane] := Byte(QuantVal);
    end;
  end;
end;

procedure AddBFloat16Tensor(var ATensors: TTensorBlobArray;
  const AName: UTF8String; const ADimZero: UInt64; const ASeed: Integer;
  const AScale: Single);
var
  Index: Integer;
  I: Integer;
  Val: Single;
  Bits: UInt32;
  BFloat: UInt16;
begin
  Index := Length(ATensors);
  SetLength(ATensors, Index + 1);
  ATensors[Index].Name := AName;
  ATensors[Index].DimensionCount := 1;
  ATensors[Index].Dimensions[0] := ADimZero;
  ATensors[Index].Dimensions[1] := 0;
  ATensors[Index].TensorType := GGML_TYPE_BF16;
  SetLength(ATensors[Index].Bytes, ADimZero * 2);
  for I := 0 to Integer(ADimZero) - 1 do
  begin
    Val := MakeDeterministicFloat(ASeed, I, AScale);
    Bits := PUInt32(@Val)^;
    BFloat := UInt16(Bits shr 16);
    Move(BFloat, ATensors[Index].Bytes[I * 2], 2);
  end;
end;

function BuildSyntheticLayaGGUFStream: TMemoryStream;
const
  VOCAB_SIZE = 32;
  HIDDEN = 64;
  HEADS = 2;
  ENC_LAYERS = 2;
  DEC_LAYERS = 1;
  TOTAL_LAYERS = ENC_LAYERS + DEC_LAYERS;
  ENC_INTER = 64;
  DEC_INTER = 128;
var
  Tensors: TTensorBlobArray;
  I: Integer;
  Prefix: UTF8String;
  OffsetCursor: UInt64;
  Remainder: UInt64;
  VocabTokens: array[0..VOCAB_SIZE - 1] of UTF8String;
begin
  SetLength(Tensors, 0);

  // Core embeddings & norms
  AddQ8MatrixTensor(Tensors, 'token_embd.weight', HIDDEN, VOCAB_SIZE, 11, 0.4);
  AddFloat32Tensor(Tensors, 'token_embd_norm.weight', HIDDEN, 0, 12, 0.05, 1.0);
  AddFloat32Tensor(Tensors, 'output_norm.weight', HIDDEN, 0, 13, 0.05, 1.0);
  AddFloat32Tensor(Tensors, 'token_types.weight', HIDDEN, 3, 14, 0.1, 0.0);

  // Scorer tensors (including BF16 cls.output.weight matching real Laya-Q8_0!)
  AddFloat32Tensor(Tensors, 'cls.norm.weight', HIDDEN, 0, 21, 0.05, 1.0);
  AddFloat32Tensor(Tensors, 'cls.norm.bias', HIDDEN, 0, 22, 0.05, 0.0);
  AddQ8MatrixTensor(Tensors, 'cls.weight', HIDDEN, HIDDEN, 23, 0.2);
  AddFloat32Tensor(Tensors, 'cls.bias', HIDDEN, 0, 24, 0.05, 0.0);
  AddBFloat16Tensor(Tensors, 'cls.output.weight', HIDDEN, 25, 0.3);
  AddFloat32Tensor(Tensors, 'cls.output.bias', 1, 0, 26, 0.05, 0.0);

  // Encoder layers 0..1 (layer 0 has no attn_norm, layer 1 has local SWA)
  for I := 0 to ENC_LAYERS - 1 do
  begin
    Prefix := UTF8String('blk.' + IntToStr(I) + '.');
    if I > 0 then
      AddFloat32Tensor(Tensors, Prefix + 'attn_norm.weight', HIDDEN, 0,
        100 + I, 0.05, 1.0);
    AddQ8MatrixTensor(Tensors, Prefix + 'attn_qkv.weight', HIDDEN, 3 * HIDDEN,
      110 + I, 0.15);
    AddQ8MatrixTensor(Tensors, Prefix + 'attn_output.weight', HIDDEN, HIDDEN,
      120 + I, 0.15);
    AddFloat32Tensor(Tensors, Prefix + 'ffn_norm.weight', HIDDEN, 0,
      130 + I, 0.05, 1.0);
    AddQ8MatrixTensor(Tensors, Prefix + 'ffn_up.weight', HIDDEN, 2 * ENC_INTER,
      140 + I, 0.15);
    AddQ8MatrixTensor(Tensors, Prefix + 'ffn_down.weight', ENC_INTER, HIDDEN,
      150 + I, 0.15);
  end;

  // Decision layer 2 (full Pre-LN with biases, ReLU FFN)
  Prefix := 'blk.2.';
  AddFloat32Tensor(Tensors, Prefix + 'attn_norm.weight', HIDDEN, 0, 201, 0.05, 1.0);
  AddFloat32Tensor(Tensors, Prefix + 'attn_norm.bias', HIDDEN, 0, 202, 0.05, 0.0);
  AddQ8MatrixTensor(Tensors, Prefix + 'attn_qkv.weight', HIDDEN, 3 * HIDDEN, 203, 0.15);
  AddFloat32Tensor(Tensors, Prefix + 'attn_qkv.bias', 3 * HIDDEN, 0, 204, 0.05, 0.0);
  AddQ8MatrixTensor(Tensors, Prefix + 'attn_output.weight', HIDDEN, HIDDEN, 205, 0.15);
  AddFloat32Tensor(Tensors, Prefix + 'attn_output.bias', HIDDEN, 0, 206, 0.05, 0.0);
  AddFloat32Tensor(Tensors, Prefix + 'ffn_norm.weight', HIDDEN, 0, 207, 0.05, 1.0);
  AddFloat32Tensor(Tensors, Prefix + 'ffn_norm.bias', HIDDEN, 0, 208, 0.05, 0.0);
  AddQ8MatrixTensor(Tensors, Prefix + 'ffn_up.weight', HIDDEN, DEC_INTER, 209, 0.15);
  AddFloat32Tensor(Tensors, Prefix + 'ffn_up.bias', DEC_INTER, 0, 210, 0.05, 0.0);
  AddQ8MatrixTensor(Tensors, Prefix + 'ffn_down.weight', DEC_INTER, HIDDEN, 211, 0.15);
  AddFloat32Tensor(Tensors, Prefix + 'ffn_down.bias', HIDDEN, 0, 212, 0.05, 0.0);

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
  // Header: magic, version 3, tensor count, 23 KV metadata entries
  WriteUInt32(Result, $46554747);
  WriteUInt32(Result, 3);
  WriteUInt64(Result, UInt64(Length(Tensors)));
  WriteUInt64(Result, 23);

  WriteGGUFStr(Result, 'general.architecture');
  WriteUInt32(Result, Ord(gvtString));
  WriteGGUFStr(Result, 'modern-bert');

  WriteGGUFStr(Result, 'general.name');
  WriteUInt32(Result, Ord(gvtString));
  WriteGGUFStr(Result, 'SyntheticLaya');

  WriteGGUFStr(Result, 'modern-bert.decision.type');
  WriteUInt32(Result, Ord(gvtString));
  WriteGGUFStr(Result, 'laya');

  WriteGGUFStr(Result, 'modern-bert.vocab_size');
  WriteUInt32(Result, Ord(gvtUInt32));
  WriteUInt32(Result, VOCAB_SIZE);

  WriteGGUFStr(Result, 'modern-bert.embedding_length');
  WriteUInt32(Result, Ord(gvtUInt32));
  WriteUInt32(Result, HIDDEN);

  WriteGGUFStr(Result, 'modern-bert.block_count');
  WriteUInt32(Result, Ord(gvtUInt32));
  WriteUInt32(Result, TOTAL_LAYERS);

  WriteGGUFStr(Result, 'modern-bert.decision.block_count');
  WriteUInt32(Result, Ord(gvtUInt32));
  WriteUInt32(Result, DEC_LAYERS);

  WriteGGUFStr(Result, 'modern-bert.attention.head_count');
  WriteUInt32(Result, Ord(gvtUInt32));
  WriteUInt32(Result, HEADS);

  WriteGGUFStr(Result, 'modern-bert.feed_forward_length');
  WriteUInt32(Result, Ord(gvtArray));
  WriteUInt32(Result, Ord(gvtInt32));
  WriteUInt64(Result, TOTAL_LAYERS);
  WriteUInt32(Result, ENC_INTER);
  WriteUInt32(Result, ENC_INTER);
  WriteUInt32(Result, DEC_INTER);

  WriteGGUFStr(Result, 'modern-bert.context_length');
  WriteUInt32(Result, Ord(gvtUInt32));
  WriteUInt32(Result, 512);

  WriteGGUFStr(Result, 'modern-bert.decision.max_head_tokens');
  WriteUInt32(Result, Ord(gvtUInt32));
  WriteUInt32(Result, 192);

  WriteGGUFStr(Result, 'modern-bert.attention.layer_norm_epsilon');
  WriteUInt32(Result, Ord(gvtFloat32));
  WriteFloat32(Result, 1e-5);

  WriteGGUFStr(Result, 'modern-bert.rope.freq_base');
  WriteUInt32(Result, Ord(gvtFloat32));
  WriteFloat32(Result, 160000.0);

  WriteGGUFStr(Result, 'modern-bert.rope.freq_base_swa');
  WriteUInt32(Result, Ord(gvtFloat32));
  WriteFloat32(Result, 10000.0);

  WriteGGUFStr(Result, 'modern-bert.attention.sliding_window');
  WriteUInt32(Result, Ord(gvtUInt32));
  WriteUInt32(Result, 128);

  WriteGGUFStr(Result, 'modern-bert.attention.sliding_window_pattern');
  WriteUInt32(Result, Ord(gvtUInt32));
  WriteUInt32(Result, 3);

  WriteGGUFStr(Result, 'modern-bert.decision.temperature.choice');
  WriteUInt32(Result, Ord(gvtFloat32));
  WriteFloat32(Result, 1.5);

  WriteGGUFStr(Result, 'tokenizer.ggml.model');
  WriteUInt32(Result, Ord(gvtString));
  WriteGGUFStr(Result, 'gpt2');

  WriteGGUFStr(Result, 'tokenizer.ggml.tokens');
  WriteUInt32(Result, Ord(gvtArray));
  WriteUInt32(Result, Ord(gvtString));
  WriteUInt64(Result, VOCAB_SIZE);
  for I := 0 to VOCAB_SIZE - 1 do
    WriteGGUFStr(Result, VocabTokens[I]);

  WriteGGUFStr(Result, 'tokenizer.ggml.merges');
  WriteUInt32(Result, Ord(gvtArray));
  WriteUInt32(Result, Ord(gvtString));
  WriteUInt64(Result, 0);

  WriteGGUFStr(Result, 'tokenizer.ggml.bos_token_id');
  WriteUInt32(Result, Ord(gvtUInt32));
  WriteUInt32(Result, 1);

  WriteGGUFStr(Result, 'tokenizer.ggml.eos_token_id');
  WriteUInt32(Result, Ord(gvtUInt32));
  WriteUInt32(Result, 2);

  WriteGGUFStr(Result, 'tokenizer.ggml.padding_token_id');
  WriteUInt32(Result, Ord(gvtUInt32));
  WriteUInt32(Result, 3);

  // Wait: add mask & unknown keys too -> 25 KV entries! Patch KV count below.
  WriteGGUFStr(Result, 'tokenizer.ggml.mask_token_id');
  WriteUInt32(Result, Ord(gvtUInt32));
  WriteUInt32(Result, 4);

  WriteGGUFStr(Result, 'tokenizer.ggml.unknown_token_id');
  WriteUInt32(Result, Ord(gvtUInt32));
  WriteUInt32(Result, 0);

  // Patch exact KV count (25) at offset 16
  Result.Position := 16;
  WriteUInt64(Result, 25);
  Result.Position := Result.Size;

  // Tensor directory
  for I := 0 to High(Tensors) do
  begin
    WriteGGUFStr(Result, Tensors[I].Name);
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

procedure TLayaSuite.TestSyntheticLayaCPUForwardAndBatch;
var
  Stream: TMemoryStream;
  Model: ITaktModel;
  Engine: IDecisionEngine;
  Questions: TTaktQuestionArray;
  Decision: TTaktDecisionResult;
  Items: TTaktBatchItemArray;
  BatchRes: TTaktBatchResult;
  ProbSum: Double;
begin
  Stream := BuildSyntheticLayaGGUFStream;
  try
    Model := TTaktLayaModel.CreateFromStream(Stream, tlbCPU, False);
    Expect<string>(string(Model.Info.Name)).ToBe('SyntheticLaya');
    Expect<string>(string(Model.Info.Backend)).ToBe('cpu-reference');
    Expect<string>(string(Model.Info.Quantization)).ToBe('Q8_0');
    Expect<Integer>(Model.Info.LayerCount).ToBe(3);

    Engine := Model.CreateEngine;
    SetLength(Questions, 3);
    Questions[0] := TaktCreateChoiceQuestion('bucket', 'pick', [
      TaktCreateOption('alpha', 'abc'),
      TaktCreateOption('beta', 'def'),
      TaktCreateOption('gamma', 'ghi')
    ]);
    Questions[1] := TaktCreateScoreQuestion('rank', 'score', ['low', 'high']);
    Questions[2] := TaktCreateNoulQuestion('flag', 'holds');

    Decision := Engine.Decide('abcdefghi', Questions);
    Expect<Boolean>(Decision.Ok).ToBe(True);
    Expect<Integer>(Length(Decision.Answers)).ToBe(3);
    Expect<Boolean>(Decision.Usage.InputTokens > 15).ToBe(True);

    ProbSum := Decision.Answers[0].Probabilities[0].Probability +
      Decision.Answers[0].Probabilities[1].Probability +
      Decision.Answers[0].Probabilities[2].Probability;
    Expect<Boolean>(Abs(ProbSum - 1.0) < 1e-6).ToBe(True);

    SetLength(Items, 2);
    Items[0].State := 'abcdefghijklmnop';
    Items[0].Questions := Questions;
    Items[1].State := 'ab';
    Items[1].Questions := Questions;
    BatchRes := Engine.DecideBatch(Items);
    Expect<Boolean>(BatchRes.Ok).ToBe(True);
    Expect<Integer>(Length(BatchRes.Results)).ToBe(2);
    Expect<Boolean>(BatchRes.Results[0].Usage.InputTokens >
      BatchRes.Results[1].Usage.InputTokens).ToBe(True);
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
  QIndex: Integer;
  PIndex: Integer;
  Diff: Double;
begin
  if not TTaktMetalContext.IsAvailable then
    Exit;

  Stream := BuildSyntheticLayaGGUFStream;
  try
    CPUModel := TTaktLayaModel.CreateFromStream(Stream, tlbCPU, False);
    Stream.Position := 0;
    MetalModel := TTaktLayaModel.CreateFromStream(Stream, tlbMetal, False);
    Expect<string>(string(MetalModel.Info.Backend)).ToBe('metal-mps');

    CPUEngine := CPUModel.CreateEngine;
    MetalEngine := MetalModel.CreateEngine;

    SetLength(Questions, 3);
    Questions[0] := TaktCreateChoiceQuestion('bucket', 'pick', [
      TaktCreateOption('alpha', 'abc'),
      TaktCreateOption('beta', 'def'),
      TaktCreateOption('gamma', 'ghi')
    ]);
    Questions[1] := TaktCreateScoreQuestion('rank', 'score', ['low', 'high']);
    Questions[2] := TaktCreateNoulQuestion('flag', 'holds');

    CPUResult := CPUEngine.Decide('abcdefghi', Questions);
    MetalResult := MetalEngine.Decide('abcdefghi', Questions);

    Expect<Boolean>(CPUResult.Ok).ToBe(True);
    Expect<Boolean>(MetalResult.Ok).ToBe(True);
    for QIndex := 0 to High(Questions) do
    begin
      Expect<string>(string(MetalResult.Answers[QIndex].ChoiceKey))
        .ToBe(string(CPUResult.Answers[QIndex].ChoiceKey));
      for PIndex := 0 to High(CPUResult.Answers[QIndex].Probabilities) do
      begin
        Diff := Abs(MetalResult.Answers[QIndex].Probabilities[PIndex].Probability
          - CPUResult.Answers[QIndex].Probabilities[PIndex].Probability);
        Expect<Boolean>(Diff < 1e-2).ToBe(True);
      end;
    end;
  finally
    Stream.Free;
  end;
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
  Test('synthetic Laya Q8_0 GGUF runs end-to-end on CPU reference backend',
    TestSyntheticLayaCPUForwardAndBatch);
  Test('synthetic Laya Q8_0 GGUF on Metal MPS matches CPU reference',
    TestSyntheticLayaMetalMatchesCPU);
  Test('unloaded Laya model safely refuses subsequent calls',
    TestUnloadRefusesSubsequentDecide);
end;

begin
  TestRunnerProgram.AddSuite(
    TLayaSuite.Create('Takt.Laya: end-to-end CPU and Metal parity'));
  TestRunnerProgram.Run;
end.
