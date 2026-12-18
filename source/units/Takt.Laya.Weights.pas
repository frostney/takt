unit Takt.Laya.Weights;

{$I Takt.Shared.inc}

interface

uses
  Takt.CPU.Math,
  Takt.Engine,
  Takt.GGUF,
  Takt.Laya.Prompt;

const
  LAYA_TOKEN_TYPE_COUNT = 3;

type
  TLayaTemperatureEntry = record
    Key: UTF8String;
    Value: Double;
  end;
  TLayaTemperatureArray = array of TLayaTemperatureEntry;

  TLayaConfig = record
    ModelName: UTF8String;
    Architecture: UTF8String;
    Quantization: UTF8String;
    VocabSize: Integer;
    HiddenSize: Integer;
    TotalLayerCount: Integer;
    DecisionLayerCount: Integer;
    EncoderLayerCount: Integer;
    HeadCount: Integer;
    HeadDimension: Integer;
    EncoderIntermediateSize: Integer;
    DecisionIntermediateSize: Integer;
    MaxSequenceLength: Integer;
    MaxHeadTokens: Integer;
    LayerNormEpsilon: Single;
    GlobalRoPETheta: Double;
    LocalRoPETheta: Double;
    SlidingWindow: Integer;
    GlobalAttentionEveryN: Integer;
    ParameterCount: Int64;
    Temperatures: TLayaTemperatureArray;
  end;

  TLayaEncoderLayerCPU = record
    HasAttentionNorm: Boolean;
    AttentionNormWeight: TSingleArray;
    AttentionQKVWeight: TSingleArray;
    AttentionOutputWeight: TSingleArray;
    FFNNormWeight: TSingleArray;
    FFNUpWeight: TSingleArray;
    FFNDownWeight: TSingleArray;
  end;

  TLayaDecisionLayerCPU = record
    AttentionNormWeight: TSingleArray;
    AttentionNormBias: TSingleArray;
    AttentionQKVWeight: TSingleArray;
    AttentionQKVBias: TSingleArray;
    AttentionOutputWeight: TSingleArray;
    AttentionOutputBias: TSingleArray;
    FFNNormWeight: TSingleArray;
    FFNNormBias: TSingleArray;
    FFNUpWeight: TSingleArray;
    FFNUpBias: TSingleArray;
    FFNDownWeight: TSingleArray;
    FFNDownBias: TSingleArray;
  end;

  TLayaScorerWeights = record
    NormWeight: TSingleArray;
    NormBias: TSingleArray;
    HiddenWeight: TSingleArray;
    HiddenBias: TSingleArray;
    OutputWeight: TSingleArray;
    OutputBias: TSingleArray;
  end;

  TLayaCPUWeights = class(TInterfacedObject)
  public
    Config: TLayaConfig;
    TokenEmbedding: TSingleArray;
    TokenEmbeddingNorm: TSingleArray;
    OutputNorm: TSingleArray;
    TokenTypeEmbedding: TSingleArray;
    EncoderLayers: array of TLayaEncoderLayerCPU;
    DecisionLayers: array of TLayaDecisionLayerCPU;
    Scorer: TLayaScorerWeights;
    ResidentBytes: Int64;
    constructor CreateFromGGUF(const AGGUF: TTaktGGUFFile;
      const AConfig: TLayaConfig);
  end;

function TaktParseLayaConfig(const AGGUF: TTaktGGUFFile): TLayaConfig;
function TaktLayaTemperature(const AConfig: TLayaConfig;
  const AKind: TTaktQuestionKind; const AOptionCount: Integer): Double;
procedure TaktLayaLayerAttentionParameters(const AConfig: TLayaConfig;
  const ALayerIndex: Integer; out ARoPETheta: Double;
  out AWindowHalfWidth: Integer);
function TaktLayaBlockTensorName(const ALayerIndex: Integer;
  const ASuffix: UTF8String): UTF8String;
function TaktRequireTensorShape(const AGGUF: TTaktGGUFFile;
  const AName: UTF8String; const ADimensionZero: UInt64;
  const ADimensionOne: UInt64 = 0): TGGUFTensorInfo;
function TaktRequireTensorFloat32Shaped(const AGGUF: TTaktGGUFFile;
  const AName: UTF8String; const ADimensionZero: UInt64;
  const ADimensionOne: UInt64 = 0): TSingleArray;
procedure TaktValidateLayaInput(const AConfig: TLayaConfig;
  const AEncoded: TLayaEncodedQuestion);
procedure TaktLoadLayaScorerWeights(const AGGUF: TTaktGGUFFile;
  const AHiddenSize: Integer; out AScorer: TLayaScorerWeights);

implementation

uses
  SysUtils,

  Takt.Quant;

const
  TEMPERATURE_PREFIX = 'modern-bert.decision.temperature.';

function SafeUInt32ToInteger(const AKey: UTF8String;
  const AValue: UInt32): Integer;
begin
  if AValue > UInt32(MaxInt) then
    raise Exception.CreateFmt('Laya GGUF metadata "%s" exceeds Integer range',
      [string(AKey)]);
  Result := Integer(AValue);
end;

function RequirePositiveUInt32(const AGGUF: TTaktGGUFFile;
  const AKey: UTF8String): Integer;
var
  RawValue: UInt32;
begin
  if (not AGGUF.TryGetUInt32(AKey, RawValue)) or (RawValue = 0) then
    raise Exception.CreateFmt('Laya GGUF missing positive metadata "%s"',
      [string(AKey)]);
  Result := SafeUInt32ToInteger(AKey, RawValue);
end;

function ReadOptionalPositiveUInt32(const AGGUF: TTaktGGUFFile;
  const AKey: UTF8String; const ADefault: Integer): Integer;
var
  RawValue: UInt32;
begin
  if AGGUF.TryGetUInt32(AKey, RawValue) and (RawValue > 0) then
    Exit(SafeUInt32ToInteger(AKey, RawValue));
  Result := ADefault;
end;

function TaktLayaBlockTensorName(const ALayerIndex: Integer;
  const ASuffix: UTF8String): UTF8String;
begin
  Result := UTF8String('blk.' + IntToStr(ALayerIndex) + '.') + ASuffix;
end;

function TaktRequireTensorShape(const AGGUF: TTaktGGUFFile;
  const AName: UTF8String; const ADimensionZero: UInt64;
  const ADimensionOne: UInt64): TGGUFTensorInfo;
var
  ExpectedElements: UInt64;
  ShapeMatches: Boolean;
begin
  if not AGGUF.TryFindTensor(AName, Result) then
    raise Exception.CreateFmt('Laya GGUF missing required tensor "%s"',
      [string(AName)]);

  if ADimensionOne = 0 then
  begin
    ExpectedElements := ADimensionZero;
    ShapeMatches :=
      ((Result.DimensionCount = 1) and (Result.Dimensions[0] = ADimensionZero)) or
      ((Result.DimensionCount = 2) and (Result.Dimensions[0] = ADimensionZero) and
       (Result.Dimensions[1] = 1));
  end
  else
  begin
    ExpectedElements := ADimensionZero * ADimensionOne;
    ShapeMatches := (Result.DimensionCount = 2) and
      (Result.Dimensions[0] = ADimensionZero) and
      (Result.Dimensions[1] = ADimensionOne);
  end;

  if (not ShapeMatches) or (Result.ElementCount <> Int64(ExpectedElements)) then
    raise Exception.CreateFmt(
      'Laya GGUF tensor "%s" shape mismatch (expected %dx%d, elements=%d)',
      [string(AName), ADimensionZero, ADimensionOne, Result.ElementCount]);
end;

function TaktRequireTensorFloat32Shaped(const AGGUF: TTaktGGUFFile;
  const AName: UTF8String; const ADimensionZero: UInt64;
  const ADimensionOne: UInt64): TSingleArray;
var
  TensorInfo: TGGUFTensorInfo;
begin
  TensorInfo := TaktRequireTensorShape(AGGUF, AName, ADimensionZero,
    ADimensionOne);
  if (not AGGUF.ReadTensorFloat32(AName, Result)) or
    (Int64(Length(Result)) <> TensorInfo.ElementCount) then
    raise Exception.CreateFmt('Laya GGUF failed to read tensor "%s"',
      [string(AName)]);
end;

function DetectPrimaryQuantization(const AGGUF: TTaktGGUFFile): UTF8String;
var
  TensorInfo: TGGUFTensorInfo;
begin
  if AGGUF.TryFindTensor(TaktLayaBlockTensorName(0, 'attn_qkv.weight'),
    TensorInfo) then
    case TensorInfo.TensorType of
      GGML_TYPE_F32:
        Exit('F32');
      GGML_TYPE_F16:
        Exit('F16');
      GGML_TYPE_Q8_0:
        Exit('Q8_0');
      GGML_TYPE_BF16:
        Exit('BF16');
    end;
  Result := 'UNKNOWN';
end;

procedure LoadTemperatureTable(const AGGUF: TTaktGGUFFile;
  var AConfig: TLayaConfig);
var
  Keys: TUTF8StringArray;
  I: Integer;
  Count: Integer;
  TemperatureValue: Single;
  PrefixLength: Integer;
begin
  Keys := AGGUF.FindMetadataKeysWithPrefix(TEMPERATURE_PREFIX);
  PrefixLength := Length(TEMPERATURE_PREFIX);
  SetLength(AConfig.Temperatures, Length(Keys));
  Count := 0;
  for I := 0 to High(Keys) do
    if AGGUF.TryGetFloat32(Keys[I], TemperatureValue) then
    begin
      AConfig.Temperatures[Count].Key :=
        Copy(Keys[I], PrefixLength + 1, Length(Keys[I]) - PrefixLength);
      AConfig.Temperatures[Count].Value := TemperatureValue;
      Inc(Count);
    end;
  SetLength(AConfig.Temperatures, Count);
end;

procedure ParseFeedForwardSizes(const AGGUF: TTaktGGUFFile;
  var AConfig: TLayaConfig);
var
  FeedForwardArray: TInt32Array;
  FeedForwardScalar: UInt32;
  I: Integer;
begin
  if AGGUF.TryGetInt32Array('modern-bert.feed_forward_length',
    FeedForwardArray) and (Length(FeedForwardArray) >= AConfig.TotalLayerCount) then
  begin
    AConfig.EncoderIntermediateSize := FeedForwardArray[0];
    AConfig.DecisionIntermediateSize :=
      FeedForwardArray[AConfig.EncoderLayerCount];
    for I := 0 to AConfig.EncoderLayerCount - 1 do
      if FeedForwardArray[I] <> AConfig.EncoderIntermediateSize then
        raise Exception.Create(
          'Laya GGUF encoder layers must share one feed_forward_length');
    for I := AConfig.EncoderLayerCount to AConfig.TotalLayerCount - 1 do
      if FeedForwardArray[I] <> AConfig.DecisionIntermediateSize then
        raise Exception.Create(
          'Laya GGUF decision layers must share one feed_forward_length');
  end
  else if AGGUF.TryGetUInt32('modern-bert.feed_forward_length',
    FeedForwardScalar) and (FeedForwardScalar > 0) then
  begin
    AConfig.EncoderIntermediateSize := SafeUInt32ToInteger(
      'modern-bert.feed_forward_length', FeedForwardScalar);
    AConfig.DecisionIntermediateSize := AConfig.HiddenSize * 4;
  end
  else
    raise Exception.Create('Laya GGUF missing modern-bert.feed_forward_length');

  if (AConfig.EncoderIntermediateSize <= 0) or
    (AConfig.DecisionIntermediateSize <= 0) then
    raise Exception.Create('Laya GGUF feed_forward_length must be positive');
end;

function TaktParseLayaConfig(const AGGUF: TTaktGGUFFile): TLayaConfig;
var
  Architecture: UTF8String;
  DecisionType: UTF8String;
  RawUInt: UInt32;
  RawFloat: Single;
  I: Integer;
  TensorInfo: TGGUFTensorInfo;
begin
  Result := Default(TLayaConfig);
  if not AGGUF.TryGetString('general.architecture', Architecture) then
    raise Exception.Create('GGUF missing general.architecture');
  if Architecture <> 'modern-bert' then
    raise Exception.CreateFmt(
      'Unsupported architecture "%s" for Takt.Laya (expected "modern-bert")',
      [string(Architecture)]);
  if AGGUF.TryGetString('modern-bert.decision.type', DecisionType) and
    (DecisionType <> 'laya') then
    raise Exception.CreateFmt(
      'Unsupported decision model type "%s" (expected "laya")',
      [string(DecisionType)]);

  Result.Architecture := Architecture;
  if not AGGUF.TryGetString('general.name', Result.ModelName) then
    Result.ModelName := 'Laya';
  Result.Quantization := DetectPrimaryQuantization(AGGUF);

  Result.VocabSize := RequirePositiveUInt32(AGGUF, 'modern-bert.vocab_size');
  Result.HiddenSize := RequirePositiveUInt32(AGGUF,
    'modern-bert.embedding_length');
  Result.TotalLayerCount := RequirePositiveUInt32(AGGUF,
    'modern-bert.block_count');
  Result.DecisionLayerCount := RequirePositiveUInt32(AGGUF,
    'modern-bert.decision.block_count');
  if Result.DecisionLayerCount >= Result.TotalLayerCount then
    raise Exception.Create('Invalid Laya decision block count');
  Result.EncoderLayerCount := Result.TotalLayerCount -
    Result.DecisionLayerCount;

  Result.HeadCount := RequirePositiveUInt32(AGGUF,
    'modern-bert.attention.head_count');
  if (Result.HiddenSize mod Result.HeadCount) <> 0 then
    raise Exception.Create('Hidden size is not divisible by head count');
  Result.HeadDimension := Result.HiddenSize div Result.HeadCount;
  if (Result.HeadDimension < 2) or ((Result.HeadDimension mod 2) <> 0) then
    raise Exception.CreateFmt(
      'Laya head dimension %d must be an even integer >= 2',
      [Result.HeadDimension]);

  ParseFeedForwardSizes(AGGUF, Result);

  Result.MaxSequenceLength := ReadOptionalPositiveUInt32(AGGUF,
    'modern-bert.context_length', LAYA_DEFAULT_MAX_SEQUENCE_LENGTH);
  Result.MaxHeadTokens := ReadOptionalPositiveUInt32(AGGUF,
    'modern-bert.decision.max_head_tokens', LAYA_DEFAULT_MAX_HEAD_TOKENS);

  if AGGUF.TryGetFloat32('modern-bert.attention.layer_norm_epsilon',
    RawFloat) and (RawFloat > 0.0) then
    Result.LayerNormEpsilon := RawFloat
  else
    Result.LayerNormEpsilon := 1e-5;

  if AGGUF.TryGetFloat32('modern-bert.rope.freq_base', RawFloat) and
    (RawFloat > 0.0) then
    Result.GlobalRoPETheta := RawFloat
  else
    Result.GlobalRoPETheta := 160000.0;

  if AGGUF.TryGetFloat32('modern-bert.rope.freq_base_swa', RawFloat) and
    (RawFloat > 0.0) then
    Result.LocalRoPETheta := RawFloat
  else
    Result.LocalRoPETheta := 10000.0;

  if AGGUF.TryGetUInt32('modern-bert.attention.sliding_window', RawUInt) then
  begin
    Result.SlidingWindow := SafeUInt32ToInteger(
      'modern-bert.attention.sliding_window', RawUInt);
    if Result.SlidingWindow = 1 then
      raise Exception.Create(
        'Laya GGUF modern-bert.attention.sliding_window must be 0 or >= 2');
  end
  else
    Result.SlidingWindow := 128;

  Result.GlobalAttentionEveryN := ReadOptionalPositiveUInt32(AGGUF,
    'modern-bert.attention.sliding_window_pattern', 3);

  Result.ParameterCount := 0;
  for I := 0 to AGGUF.TensorCount - 1 do
  begin
    TensorInfo := AGGUF.GetTensorByIndex(I);
    Inc(Result.ParameterCount, TensorInfo.ElementCount);
  end;

  LoadTemperatureTable(AGGUF, Result);
end;

function TaktLayaTemperature(const AConfig: TLayaConfig;
  const AKind: TTaktQuestionKind; const AOptionCount: Integer): Double;
var
  TypeName: UTF8String;
  Bucket: UTF8String;
  BucketKey: UTF8String;
  I: Integer;
begin
  TypeName := TaktQuestionKindToString(AKind);
  if AOptionCount <= 2 then
    Bucket := '2'
  else if AOptionCount <= 5 then
    Bucket := '3_5'
  else if AOptionCount <= 10 then
    Bucket := '6_10'
  else
    Bucket := '11';

  BucketKey := TypeName + '.' + Bucket;
  for I := 0 to High(AConfig.Temperatures) do
    if AConfig.Temperatures[I].Key = BucketKey then
      Exit(AConfig.Temperatures[I].Value);

  for I := 0 to High(AConfig.Temperatures) do
    if AConfig.Temperatures[I].Key = TypeName then
      Exit(AConfig.Temperatures[I].Value);

  Result := 1.0;
end;

function IsLocalLayer(const AConfig: TLayaConfig;
  const ALayerIndex: Integer): Boolean;
begin
  if (AConfig.SlidingWindow <= 0) or (AConfig.GlobalAttentionEveryN <= 1) then
    Exit(False);
  Result := (ALayerIndex mod AConfig.GlobalAttentionEveryN) <> 0;
end;

procedure TaktLayaLayerAttentionParameters(const AConfig: TLayaConfig;
  const ALayerIndex: Integer; out ARoPETheta: Double;
  out AWindowHalfWidth: Integer);
begin
  if IsLocalLayer(AConfig, ALayerIndex) then
  begin
    ARoPETheta := AConfig.LocalRoPETheta;
    AWindowHalfWidth := AConfig.SlidingWindow div 2;
  end
  else
  begin
    ARoPETheta := AConfig.GlobalRoPETheta;
    AWindowHalfWidth := 0;
  end;
end;

procedure TaktValidateLayaInput(const AConfig: TLayaConfig;
  const AEncoded: TLayaEncodedQuestion);
var
  SequenceLength: Integer;
  I: Integer;
  TokenId: Int32;
  MarkerPosition: Integer;
begin
  SequenceLength := Length(AEncoded.Tokens);
  if SequenceLength = 0 then
    raise Exception.Create('Cannot run Laya forward pass on empty sequence');
  if SequenceLength > AConfig.MaxSequenceLength then
    raise Exception.CreateFmt(
      'Encoded sequence length %d exceeds model context length %d',
      [SequenceLength, AConfig.MaxSequenceLength]);
  if (AEncoded.QuestionTypeIndex < 0) or
    (AEncoded.QuestionTypeIndex >= LAYA_TOKEN_TYPE_COUNT) then
    raise Exception.CreateFmt('Question type index %d out of range',
      [AEncoded.QuestionTypeIndex]);

  for I := 0 to SequenceLength - 1 do
  begin
    TokenId := AEncoded.Tokens[I];
    if (TokenId < 0) or (TokenId >= AConfig.VocabSize) then
      raise Exception.CreateFmt('Token id %d out of vocab range [0..%d)',
        [TokenId, AConfig.VocabSize]);
  end;

  for I := 0 to High(AEncoded.MarkerPositions) do
  begin
    MarkerPosition := AEncoded.MarkerPositions[I];
    if (MarkerPosition < 0) or (MarkerPosition >= SequenceLength) then
      raise Exception.CreateFmt('Marker position %d out of sequence bounds [0..%d)',
        [MarkerPosition, SequenceLength]);
  end;
end;

procedure TaktLoadLayaScorerWeights(const AGGUF: TTaktGGUFFile;
  const AHiddenSize: Integer; out AScorer: TLayaScorerWeights);
var
  Hidden: UInt64;
begin
  Hidden := UInt64(AHiddenSize);
  AScorer := Default(TLayaScorerWeights);
  AScorer.NormWeight := TaktRequireTensorFloat32Shaped(AGGUF, 'cls.norm.weight',
    Hidden);
  AScorer.NormBias := TaktRequireTensorFloat32Shaped(AGGUF, 'cls.norm.bias',
    Hidden);
  AScorer.HiddenWeight := TaktRequireTensorFloat32Shaped(AGGUF, 'cls.weight',
    Hidden, Hidden);
  AScorer.HiddenBias := TaktRequireTensorFloat32Shaped(AGGUF, 'cls.bias',
    Hidden);
  AScorer.OutputWeight := TaktRequireTensorFloat32Shaped(AGGUF,
    'cls.output.weight', Hidden);
  AScorer.OutputBias := TaktRequireTensorFloat32Shaped(AGGUF,
    'cls.output.bias', 1);
end;

constructor TLayaCPUWeights.CreateFromGGUF(const AGGUF: TTaktGGUFFile;
  const AConfig: TLayaConfig);
var
  I: Integer;
  GlobalLayer: Integer;
  Hidden: UInt64;
  EncoderIntermediate: UInt64;
  DecisionIntermediate: UInt64;
  OptionalInfo: TGGUFTensorInfo;
begin
  inherited Create;
  Config := AConfig;
  Hidden := UInt64(AConfig.HiddenSize);
  EncoderIntermediate := UInt64(AConfig.EncoderIntermediateSize);
  DecisionIntermediate := UInt64(AConfig.DecisionIntermediateSize);

  TokenEmbedding := TaktRequireTensorFloat32Shaped(AGGUF, 'token_embd.weight',
    Hidden, UInt64(AConfig.VocabSize));
  TokenEmbeddingNorm := TaktRequireTensorFloat32Shaped(AGGUF,
    'token_embd_norm.weight', Hidden);
  OutputNorm := TaktRequireTensorFloat32Shaped(AGGUF, 'output_norm.weight',
    Hidden);
  TokenTypeEmbedding := TaktRequireTensorFloat32Shaped(AGGUF,
    'token_types.weight', Hidden, LAYA_TOKEN_TYPE_COUNT);
  TaktLoadLayaScorerWeights(AGGUF, AConfig.HiddenSize, Scorer);

  SetLength(EncoderLayers, AConfig.EncoderLayerCount);
  for I := 0 to AConfig.EncoderLayerCount - 1 do
  begin
    if AGGUF.TryFindTensor(TaktLayaBlockTensorName(I, 'attn_norm.weight'),
      OptionalInfo) then
    begin
      EncoderLayers[I].HasAttentionNorm := True;
      EncoderLayers[I].AttentionNormWeight := TaktRequireTensorFloat32Shaped(
        AGGUF, TaktLayaBlockTensorName(I, 'attn_norm.weight'), Hidden);
    end
    else
      EncoderLayers[I].HasAttentionNorm := False;

    EncoderLayers[I].AttentionQKVWeight := TaktRequireTensorFloat32Shaped(AGGUF,
      TaktLayaBlockTensorName(I, 'attn_qkv.weight'), Hidden, 3 * Hidden);
    EncoderLayers[I].AttentionOutputWeight := TaktRequireTensorFloat32Shaped(
      AGGUF, TaktLayaBlockTensorName(I, 'attn_output.weight'), Hidden, Hidden);
    EncoderLayers[I].FFNNormWeight := TaktRequireTensorFloat32Shaped(AGGUF,
      TaktLayaBlockTensorName(I, 'ffn_norm.weight'), Hidden);
    EncoderLayers[I].FFNUpWeight := TaktRequireTensorFloat32Shaped(AGGUF,
      TaktLayaBlockTensorName(I, 'ffn_up.weight'), Hidden,
      2 * EncoderIntermediate);
    EncoderLayers[I].FFNDownWeight := TaktRequireTensorFloat32Shaped(AGGUF,
      TaktLayaBlockTensorName(I, 'ffn_down.weight'), EncoderIntermediate,
      Hidden);
  end;

  SetLength(DecisionLayers, AConfig.DecisionLayerCount);
  for I := 0 to AConfig.DecisionLayerCount - 1 do
  begin
    GlobalLayer := AConfig.EncoderLayerCount + I;
    DecisionLayers[I].AttentionNormWeight := TaktRequireTensorFloat32Shaped(
      AGGUF, TaktLayaBlockTensorName(GlobalLayer, 'attn_norm.weight'), Hidden);
    DecisionLayers[I].AttentionNormBias := TaktRequireTensorFloat32Shaped(AGGUF,
      TaktLayaBlockTensorName(GlobalLayer, 'attn_norm.bias'), Hidden);
    DecisionLayers[I].AttentionQKVWeight := TaktRequireTensorFloat32Shaped(
      AGGUF, TaktLayaBlockTensorName(GlobalLayer, 'attn_qkv.weight'), Hidden,
      3 * Hidden);
    DecisionLayers[I].AttentionQKVBias := TaktRequireTensorFloat32Shaped(AGGUF,
      TaktLayaBlockTensorName(GlobalLayer, 'attn_qkv.bias'), 3 * Hidden);
    DecisionLayers[I].AttentionOutputWeight := TaktRequireTensorFloat32Shaped(
      AGGUF, TaktLayaBlockTensorName(GlobalLayer, 'attn_output.weight'), Hidden,
      Hidden);
    DecisionLayers[I].AttentionOutputBias := TaktRequireTensorFloat32Shaped(
      AGGUF, TaktLayaBlockTensorName(GlobalLayer, 'attn_output.bias'), Hidden);
    DecisionLayers[I].FFNNormWeight := TaktRequireTensorFloat32Shaped(AGGUF,
      TaktLayaBlockTensorName(GlobalLayer, 'ffn_norm.weight'), Hidden);
    DecisionLayers[I].FFNNormBias := TaktRequireTensorFloat32Shaped(AGGUF,
      TaktLayaBlockTensorName(GlobalLayer, 'ffn_norm.bias'), Hidden);
    DecisionLayers[I].FFNUpWeight := TaktRequireTensorFloat32Shaped(AGGUF,
      TaktLayaBlockTensorName(GlobalLayer, 'ffn_up.weight'), Hidden,
      DecisionIntermediate);
    DecisionLayers[I].FFNUpBias := TaktRequireTensorFloat32Shaped(AGGUF,
      TaktLayaBlockTensorName(GlobalLayer, 'ffn_up.bias'),
      DecisionIntermediate);
    DecisionLayers[I].FFNDownWeight := TaktRequireTensorFloat32Shaped(AGGUF,
      TaktLayaBlockTensorName(GlobalLayer, 'ffn_down.weight'),
      DecisionIntermediate, Hidden);
    DecisionLayers[I].FFNDownBias := TaktRequireTensorFloat32Shaped(AGGUF,
      TaktLayaBlockTensorName(GlobalLayer, 'ffn_down.bias'), Hidden);
  end;

  ResidentBytes := AConfig.ParameterCount * SizeOf(Single);
end;

end.
