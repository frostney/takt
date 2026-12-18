unit Takt.Laya.Weights;

{$I Takt.Shared.inc}

interface

uses
  Takt.CPU.Math,
  Takt.Engine,
  Takt.GGUF;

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
function TaktLayaIsLocalLayer(const AConfig: TLayaConfig;
  const ALayerIndex: Integer): Boolean;
procedure TaktLoadLayaScorerWeights(const AGGUF: TTaktGGUFFile;
  out AScorer: TLayaScorerWeights);

implementation

uses
  SysUtils,

  Takt.Quant;

const
  TEMPERATURE_PREFIX = 'modern-bert.decision.temperature.';

function RequireTensorFloat32(const AGGUF: TTaktGGUFFile;
  const AName: UTF8String): TSingleArray;
begin
  if not AGGUF.ReadTensorFloat32(AName, Result) then
    raise Exception.CreateFmt('Laya GGUF missing required tensor "%s"',
      [string(AName)]);
end;

function RequirePositiveUInt32(const AGGUF: TTaktGGUFFile;
  const AKey: UTF8String): Integer;
var
  RawValue: UInt32;
begin
  if (not AGGUF.TryGetUInt32(AKey, RawValue)) or (RawValue = 0) then
    raise Exception.CreateFmt('Laya GGUF missing positive metadata "%s"',
      [string(AKey)]);
  Result := Integer(RawValue);
end;

function DetectPrimaryQuantization(const AGGUF: TTaktGGUFFile): UTF8String;
var
  TensorInfo: TGGUFTensorInfo;
begin
  if AGGUF.TryFindTensor('blk.0.attn_qkv.weight', TensorInfo) then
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
  TempValue: Single;
  PrefixLength: Integer;
begin
  Keys := AGGUF.FindMetadataKeysWithPrefix(TEMPERATURE_PREFIX);
  PrefixLength := Length(TEMPERATURE_PREFIX);
  SetLength(AConfig.Temperatures, Length(Keys));
  Count := 0;
  for I := 0 to High(Keys) do
    if AGGUF.TryGetFloat32(Keys[I], TempValue) then
    begin
      AConfig.Temperatures[Count].Key :=
        Copy(Keys[I], PrefixLength + 1, Length(Keys[I]) - PrefixLength);
      AConfig.Temperatures[Count].Value := TempValue;
      Inc(Count);
    end;
  SetLength(AConfig.Temperatures, Count);
end;

function TaktParseLayaConfig(const AGGUF: TTaktGGUFFile): TLayaConfig;
var
  Architecture: UTF8String;
  DecisionType: UTF8String;
  FeedForwardArray: TInt32Array;
  FeedForwardScalar: UInt32;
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

  if AGGUF.TryGetInt32Array('modern-bert.feed_forward_length',
    FeedForwardArray) and (Length(FeedForwardArray) >= Result.TotalLayerCount) then
  begin
    Result.EncoderIntermediateSize := FeedForwardArray[0];
    Result.DecisionIntermediateSize :=
      FeedForwardArray[Result.EncoderLayerCount];
  end
  else if AGGUF.TryGetUInt32('modern-bert.feed_forward_length',
    FeedForwardScalar) and (FeedForwardScalar > 0) then
  begin
    Result.EncoderIntermediateSize := Integer(FeedForwardScalar);
    Result.DecisionIntermediateSize := Result.HiddenSize * 4;
  end
  else
    raise Exception.Create('Laya GGUF missing modern-bert.feed_forward_length');

  if AGGUF.TryGetUInt32('modern-bert.context_length', RawUInt) and
    (RawUInt > 0) then
    Result.MaxSequenceLength := Integer(RawUInt)
  else
    Result.MaxSequenceLength := 8192;

  if AGGUF.TryGetUInt32('modern-bert.decision.max_head_tokens', RawUInt) and
    (RawUInt > 0) then
    Result.MaxHeadTokens := Integer(RawUInt)
  else
    Result.MaxHeadTokens := 192;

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
    Result.SlidingWindow := Integer(RawUInt)
  else
    Result.SlidingWindow := 128;

  if AGGUF.TryGetUInt32('modern-bert.attention.sliding_window_pattern',
    RawUInt) and (RawUInt > 0) then
    Result.GlobalAttentionEveryN := Integer(RawUInt)
  else
    Result.GlobalAttentionEveryN := 3;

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

function TaktLayaIsLocalLayer(const AConfig: TLayaConfig;
  const ALayerIndex: Integer): Boolean;
begin
  if (AConfig.SlidingWindow <= 0) or (AConfig.GlobalAttentionEveryN <= 1) then
    Exit(False);
  Result := (ALayerIndex mod AConfig.GlobalAttentionEveryN) <> 0;
end;

procedure TaktLoadLayaScorerWeights(const AGGUF: TTaktGGUFFile;
  out AScorer: TLayaScorerWeights);
begin
  AScorer := Default(TLayaScorerWeights);
  AScorer.NormWeight := RequireTensorFloat32(AGGUF, 'cls.norm.weight');
  AScorer.NormBias := RequireTensorFloat32(AGGUF, 'cls.norm.bias');
  AScorer.HiddenWeight := RequireTensorFloat32(AGGUF, 'cls.weight');
  AScorer.HiddenBias := RequireTensorFloat32(AGGUF, 'cls.bias');
  AScorer.OutputWeight := RequireTensorFloat32(AGGUF, 'cls.output.weight');
  AScorer.OutputBias := RequireTensorFloat32(AGGUF, 'cls.output.bias');
end;

constructor TLayaCPUWeights.CreateFromGGUF(const AGGUF: TTaktGGUFFile;
  const AConfig: TLayaConfig);
var
  I: Integer;
  GlobalLayer: Integer;
  Prefix: UTF8String;
  OptionalNorm: TSingleArray;
begin
  inherited Create;
  Config := AConfig;
  TokenEmbedding := RequireTensorFloat32(AGGUF, 'token_embd.weight');
  TokenEmbeddingNorm := RequireTensorFloat32(AGGUF, 'token_embd_norm.weight');
  OutputNorm := RequireTensorFloat32(AGGUF, 'output_norm.weight');
  TokenTypeEmbedding := RequireTensorFloat32(AGGUF, 'token_types.weight');
  TaktLoadLayaScorerWeights(AGGUF, Scorer);

  SetLength(EncoderLayers, AConfig.EncoderLayerCount);
  for I := 0 to AConfig.EncoderLayerCount - 1 do
  begin
    Prefix := UTF8String('blk.' + IntToStr(I) + '.');
    if AGGUF.ReadTensorFloat32(Prefix + 'attn_norm.weight', OptionalNorm) then
    begin
      EncoderLayers[I].HasAttentionNorm := True;
      EncoderLayers[I].AttentionNormWeight := OptionalNorm;
    end
    else
      EncoderLayers[I].HasAttentionNorm := False;

    EncoderLayers[I].AttentionQKVWeight :=
      RequireTensorFloat32(AGGUF, Prefix + 'attn_qkv.weight');
    EncoderLayers[I].AttentionOutputWeight :=
      RequireTensorFloat32(AGGUF, Prefix + 'attn_output.weight');
    EncoderLayers[I].FFNNormWeight :=
      RequireTensorFloat32(AGGUF, Prefix + 'ffn_norm.weight');
    EncoderLayers[I].FFNUpWeight :=
      RequireTensorFloat32(AGGUF, Prefix + 'ffn_up.weight');
    EncoderLayers[I].FFNDownWeight :=
      RequireTensorFloat32(AGGUF, Prefix + 'ffn_down.weight');
  end;

  SetLength(DecisionLayers, AConfig.DecisionLayerCount);
  for I := 0 to AConfig.DecisionLayerCount - 1 do
  begin
    GlobalLayer := AConfig.EncoderLayerCount + I;
    Prefix := UTF8String('blk.' + IntToStr(GlobalLayer) + '.');
    DecisionLayers[I].AttentionNormWeight :=
      RequireTensorFloat32(AGGUF, Prefix + 'attn_norm.weight');
    DecisionLayers[I].AttentionNormBias :=
      RequireTensorFloat32(AGGUF, Prefix + 'attn_norm.bias');
    DecisionLayers[I].AttentionQKVWeight :=
      RequireTensorFloat32(AGGUF, Prefix + 'attn_qkv.weight');
    DecisionLayers[I].AttentionQKVBias :=
      RequireTensorFloat32(AGGUF, Prefix + 'attn_qkv.bias');
    DecisionLayers[I].AttentionOutputWeight :=
      RequireTensorFloat32(AGGUF, Prefix + 'attn_output.weight');
    DecisionLayers[I].AttentionOutputBias :=
      RequireTensorFloat32(AGGUF, Prefix + 'attn_output.bias');
    DecisionLayers[I].FFNNormWeight :=
      RequireTensorFloat32(AGGUF, Prefix + 'ffn_norm.weight');
    DecisionLayers[I].FFNNormBias :=
      RequireTensorFloat32(AGGUF, Prefix + 'ffn_norm.bias');
    DecisionLayers[I].FFNUpWeight :=
      RequireTensorFloat32(AGGUF, Prefix + 'ffn_up.weight');
    DecisionLayers[I].FFNUpBias :=
      RequireTensorFloat32(AGGUF, Prefix + 'ffn_up.bias');
    DecisionLayers[I].FFNDownWeight :=
      RequireTensorFloat32(AGGUF, Prefix + 'ffn_down.weight');
    DecisionLayers[I].FFNDownBias :=
      RequireTensorFloat32(AGGUF, Prefix + 'ffn_down.bias');
  end;

  ResidentBytes := AConfig.ParameterCount * SizeOf(Single);
end;

end.
