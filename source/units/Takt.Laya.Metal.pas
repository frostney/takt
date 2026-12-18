unit Takt.Laya.Metal;

{$I Takt.Shared.inc}

interface

uses
  Takt.Engine,
  Takt.GGUF,
  Takt.Laya.Prompt,
  Takt.Laya.Weights,
  Takt.Metal;

type
  TMetalWeightMatrix = record
    Buffer: TTaktMetalBuffer;
    IsQ8: Boolean;
    ByteSize: Int64;
  end;

  TMetalEncoderLayer = record
    HasAttentionNorm: Boolean;
    AttentionNorm: TTaktMetalBuffer;
    AttentionQKV: TMetalWeightMatrix;
    AttentionOutput: TMetalWeightMatrix;
    FFNNorm: TTaktMetalBuffer;
    FFNUp: TMetalWeightMatrix;
    FFNDown: TMetalWeightMatrix;
  end;

  TMetalDecisionLayer = record
    AttentionNorm: TTaktMetalBuffer;
    AttentionNormBias: TTaktMetalBuffer;
    AttentionQKV: TMetalWeightMatrix;
    AttentionQKVBias: TTaktMetalBuffer;
    AttentionOutput: TMetalWeightMatrix;
    AttentionOutputBias: TTaktMetalBuffer;
    FFNNorm: TTaktMetalBuffer;
    FFNNormBias: TTaktMetalBuffer;
    FFNUp: TMetalWeightMatrix;
    FFNUpBias: TTaktMetalBuffer;
    FFNDown: TMetalWeightMatrix;
    FFNDownBias: TTaktMetalBuffer;
  end;

  TLayaMetalWeights = class(TInterfacedObject)
  private
    FMetal: TTaktMetalContext;
    FConfig: TLayaConfig;
    FTokenEmbedding: TMetalWeightMatrix;
    FTokenEmbeddingNorm: TTaktMetalBuffer;
    FOutputNorm: TTaktMetalBuffer;
    FTokenTypeBuffers: array[0..LAYA_TOKEN_TYPE_COUNT - 1] of TTaktMetalBuffer;
    FEncoderLayers: array of TMetalEncoderLayer;
    FDecisionLayers: array of TMetalDecisionLayer;
    FScorer: TLayaScorerWeights;
    FDummyBuffer: TTaktMetalBuffer;
    FMaxWeightElements: Int64;
    FResidentBytes: Int64;
    function UploadFloat32Tensor(const AGGUF: TTaktGGUFFile;
      const AName: UTF8String; const ADimensionZero: UInt64;
      const ADimensionOne: UInt64 = 0): TTaktMetalBuffer;
    function UploadMatrixTensor(const AGGUF: TTaktGGUFFile;
      const AName: UTF8String; const ADimensionZero,
      ADimensionOne: UInt64): TMetalWeightMatrix;
    procedure ReleaseMatrix(var AMatrix: TMetalWeightMatrix);
  public
    constructor CreateFromGGUF(const AGGUF: TTaktGGUFFile;
      const AConfig: TLayaConfig);
    destructor Destroy; override;

    property Metal: TTaktMetalContext read FMetal;
    property Config: TLayaConfig read FConfig;
    property TokenEmbedding: TMetalWeightMatrix read FTokenEmbedding;
    property TokenEmbeddingNorm: TTaktMetalBuffer read FTokenEmbeddingNorm;
    property OutputNorm: TTaktMetalBuffer read FOutputNorm;
    property Scorer: TLayaScorerWeights read FScorer;
    property DummyBuffer: TTaktMetalBuffer read FDummyBuffer;
    property MaxWeightElements: Int64 read FMaxWeightElements;
    property ResidentBytes: Int64 read FResidentBytes;
    function TokenTypeBuffer(const ATypeIndex: Integer): TTaktMetalBuffer;
    function EncoderLayer(const AIndex: Integer): TMetalEncoderLayer;
    function DecisionLayer(const AIndex: Integer): TMetalDecisionLayer;
  end;

  TLayaMetalWorkspace = class
  private
    FWeights: TLayaMetalWeights;
    FWeightsInterface: IInterface;
    FCapacitySequenceLength: Integer;
    FTokenIdsBuffer: TTaktMetalBuffer;
    FWeightScratchF16: TTaktMetalBuffer;
    FHiddenBuffer: TTaktMetalBuffer;
    FNormedBuffer: TTaktMetalBuffer;
    FQKVBuffer: TTaktMetalBuffer;
    FQueryBuffer: TTaktMetalBuffer;
    FKeyBuffer: TTaktMetalBuffer;
    FValueBuffer: TTaktMetalBuffer;
    FAttentionOutputBuffer: TTaktMetalBuffer;
    FProjectionBuffer: TTaktMetalBuffer;
    FFFNUpBuffer: TTaktMetalBuffer;
    FFFNGatedBuffer: TTaktMetalBuffer;
    procedure ReleaseSequenceBuffers;
    procedure EnsureCapacity(const ASequenceLength: Integer);
    procedure EncodeEmbedAndNorm(const ACommandBuffer: TTaktMetalCommandBuffer;
      const ASequenceLength: UInt32);
    procedure EncodeLayerNorm(const ACommandBuffer: TTaktMetalCommandBuffer;
      const AInput, AWeight, ABias, AOutput: TTaktMetalBuffer;
      const ARows, AColumns: UInt32; const AHasBias: Boolean);
    procedure EncodeBiasResidualReLU(
      const ACommandBuffer: TTaktMetalCommandBuffer;
      const ATarget, AResidual, ABias: TTaktMetalBuffer;
      const ARows, AColumns, AMode, AApplyReLU: UInt32);
    procedure EncodeSplitQKVAndAttention(
      const ACommandBuffer: TTaktMetalCommandBuffer;
      const ABias: TTaktMetalBuffer; const AHasBias, AApplyRoPE: Boolean;
      const ARoPETheta: Single; const AWindowHalfWidth,
      ASequenceLength: UInt32);
    procedure EncodeGeGLU(const ACommandBuffer: TTaktMetalCommandBuffer;
      const ASequenceLength, AIntermediateSize: UInt32);
    procedure EncodeEncoderLayer(const ACommandBuffer: TTaktMetalCommandBuffer;
      const ALayerIndex: Integer; const ASequenceLength: UInt32);
    procedure EncodeDecisionLayer(const ACommandBuffer: TTaktMetalCommandBuffer;
      const ALayerIndex: Integer; const ASequenceLength: UInt32);
  public
    constructor Create(const AWeights: TLayaMetalWeights);
    destructor Destroy; override;
    function RunForward(const AEncoded: TLayaEncodedQuestion): TDoubleArray;
  end;

implementation

uses
  Math,
  SysUtils,

  Takt.CPU.Math,
  Takt.Laya.CPU,
  Takt.Quant;

type
  TEmbedParameters = packed record
    SequenceLength: UInt32;
    HiddenSize: UInt32;
    IsQ8: UInt32;
    Epsilon: Single;
  end;

  TNormParameters = packed record
    Rows: UInt32;
    Columns: UInt32;
    HasBias: UInt32;
    Epsilon: Single;
  end;

  TBiasParameters = packed record
    Rows: UInt32;
    Columns: UInt32;
    AddResidual: UInt32;
    ApplyReLU: UInt32;
  end;

  TRoPEParameters = packed record
    SequenceLength: UInt32;
    HeadCount: UInt32;
    HeadDimension: UInt32;
    HasBias: UInt32;
    ApplyRoPE: UInt32;
    RoPETheta: Single;
  end;

  TAttentionParameters = packed record
    SequenceLength: UInt32;
    HeadCount: UInt32;
    HeadDimension: UInt32;
    WindowHalfWidth: UInt32;
    Scale: Single;
  end;

  TGeGLUParameters = packed record
    Rows: UInt32;
    IntermediateSize: UInt32;
  end;

function TLayaMetalWeights.UploadFloat32Tensor(const AGGUF: TTaktGGUFFile;
  const AName: UTF8String; const ADimensionZero,
  ADimensionOne: UInt64): TTaktMetalBuffer;
var
  TensorInfo: TGGUFTensorInfo;
  Values: TSingleArray;
  ByteCount: Int64;
begin
  TensorInfo := TaktRequireTensorShape(AGGUF, AName, ADimensionZero,
    ADimensionOne);
  if (not AGGUF.ReadTensorFloat32(AName, Values)) or
    (Int64(Length(Values)) <> TensorInfo.ElementCount) then
    raise Exception.CreateFmt('Laya GGUF failed to read tensor "%s"',
      [string(AName)]);
  ByteCount := Int64(Length(Values)) * SizeOf(Single);
  Result := FMetal.CreateBufferWithBytes(@Values[0], NativeUInt(ByteCount));
  Inc(FResidentBytes, ByteCount);
end;

function TLayaMetalWeights.UploadMatrixTensor(const AGGUF: TTaktGGUFFile;
  const AName: UTF8String; const ADimensionZero,
  ADimensionOne: UInt64): TMetalWeightMatrix;
var
  TensorInfo: TGGUFTensorInfo;
  RawBytes: TBytes;
  FloatValues: TSingleArray;
  HalfValues: array of UInt16;
  I: Integer;
begin
  Result := Default(TMetalWeightMatrix);
  TensorInfo := TaktRequireTensorShape(AGGUF, AName, ADimensionZero,
    ADimensionOne);

  if TensorInfo.ElementCount > FMaxWeightElements then
    FMaxWeightElements := TensorInfo.ElementCount;

  if (TensorInfo.TensorType = GGML_TYPE_Q8_0) or
    (TensorInfo.TensorType = GGML_TYPE_F16) then
  begin
    if not AGGUF.ReadTensorRaw(AName, RawBytes) then
      raise Exception.CreateFmt('Failed to read tensor "%s"', [string(AName)]);
    Result.IsQ8 := TensorInfo.TensorType = GGML_TYPE_Q8_0;
    Result.ByteSize := Length(RawBytes);
    Result.Buffer := FMetal.CreateBufferWithBytes(@RawBytes[0],
      NativeUInt(Result.ByteSize));
    Inc(FResidentBytes, Result.ByteSize);
    Exit;
  end;

  // Convert F32/BF16 matrices to FP16 for native MPSMatrixMultiplication.
  if (not AGGUF.ReadTensorFloat32(AName, FloatValues)) or
    (Int64(Length(FloatValues)) <> TensorInfo.ElementCount) then
    raise Exception.CreateFmt('Failed to read tensor "%s"', [string(AName)]);
  SetLength(HalfValues, Length(FloatValues));
  for I := 0 to High(FloatValues) do
    HalfValues[I] := TaktSingleToHalf(FloatValues[I]);
  Result.IsQ8 := False;
  Result.ByteSize := Int64(Length(HalfValues)) * SizeOf(UInt16);
  Result.Buffer := FMetal.CreateBufferWithBytes(@HalfValues[0],
    NativeUInt(Result.ByteSize));
  Inc(FResidentBytes, Result.ByteSize);
end;

procedure TLayaMetalWeights.ReleaseMatrix(var AMatrix: TMetalWeightMatrix);
begin
  FMetal.ReleaseObject(AMatrix.Buffer);
  AMatrix.Buffer := nil;
end;

constructor TLayaMetalWeights.CreateFromGGUF(const AGGUF: TTaktGGUFFile;
  const AConfig: TLayaConfig);
var
  I: Integer;
  GlobalLayer: Integer;
  Hidden: UInt64;
  EncoderIntermediate: UInt64;
  DecisionIntermediate: UInt64;
  TokenTypes: TSingleArray;
  HiddenBytes: NativeUInt;
  OptionalInfo: TGGUFTensorInfo;
begin
  inherited Create;
  if AConfig.HeadDimension > LAYA_METAL_MAX_HEAD_DIMENSION then
    raise Exception.CreateFmt(
      'Laya Metal backend supports head dimension <= %d (got %d)',
      [LAYA_METAL_MAX_HEAD_DIMENSION, AConfig.HeadDimension]);

  FConfig := AConfig;
  FMetal := TTaktMetalContext.Create;
  FMaxWeightElements := 0;
  FResidentBytes := 0;

  Hidden := UInt64(AConfig.HiddenSize);
  EncoderIntermediate := UInt64(AConfig.EncoderIntermediateSize);
  DecisionIntermediate := UInt64(AConfig.DecisionIntermediateSize);

  FDummyBuffer := FMetal.CreateBuffer(64);
  FTokenEmbedding := UploadMatrixTensor(AGGUF, 'token_embd.weight', Hidden,
    UInt64(AConfig.VocabSize));
  // Do not let token_embd (vocab * hidden) inflate per-layer scratch buffer.
  FMaxWeightElements := 0;

  FTokenEmbeddingNorm := UploadFloat32Tensor(AGGUF, 'token_embd_norm.weight',
    Hidden);
  FOutputNorm := UploadFloat32Tensor(AGGUF, 'output_norm.weight', Hidden);

  TaktRequireTensorShape(AGGUF, 'token_types.weight', Hidden,
    LAYA_TOKEN_TYPE_COUNT);
  if (not AGGUF.ReadTensorFloat32('token_types.weight', TokenTypes)) or
    (Int64(Length(TokenTypes)) <> Int64(Hidden * LAYA_TOKEN_TYPE_COUNT)) then
    raise Exception.Create('Laya GGUF failed to read token_types.weight');
  HiddenBytes := NativeUInt(AConfig.HiddenSize) * SizeOf(Single);
  for I := 0 to LAYA_TOKEN_TYPE_COUNT - 1 do
  begin
    FTokenTypeBuffers[I] := FMetal.CreateBufferWithBytes(
      @TokenTypes[I * AConfig.HiddenSize], HiddenBytes);
    Inc(FResidentBytes, Int64(HiddenBytes));
  end;

  TaktLoadLayaScorerWeights(AGGUF, AConfig.HiddenSize, FScorer);

  SetLength(FEncoderLayers, AConfig.EncoderLayerCount);
  for I := 0 to AConfig.EncoderLayerCount - 1 do
  begin
    if AGGUF.TryFindTensor(TaktLayaBlockTensorName(I, 'attn_norm.weight'),
      OptionalInfo) then
    begin
      FEncoderLayers[I].HasAttentionNorm := True;
      FEncoderLayers[I].AttentionNorm := UploadFloat32Tensor(AGGUF,
        TaktLayaBlockTensorName(I, 'attn_norm.weight'), Hidden);
    end
    else
      FEncoderLayers[I].HasAttentionNorm := False;

    FEncoderLayers[I].AttentionQKV := UploadMatrixTensor(AGGUF,
      TaktLayaBlockTensorName(I, 'attn_qkv.weight'), Hidden, 3 * Hidden);
    FEncoderLayers[I].AttentionOutput := UploadMatrixTensor(AGGUF,
      TaktLayaBlockTensorName(I, 'attn_output.weight'), Hidden, Hidden);
    FEncoderLayers[I].FFNNorm := UploadFloat32Tensor(AGGUF,
      TaktLayaBlockTensorName(I, 'ffn_norm.weight'), Hidden);
    FEncoderLayers[I].FFNUp := UploadMatrixTensor(AGGUF,
      TaktLayaBlockTensorName(I, 'ffn_up.weight'), Hidden,
      2 * EncoderIntermediate);
    FEncoderLayers[I].FFNDown := UploadMatrixTensor(AGGUF,
      TaktLayaBlockTensorName(I, 'ffn_down.weight'), EncoderIntermediate,
      Hidden);
  end;

  SetLength(FDecisionLayers, AConfig.DecisionLayerCount);
  for I := 0 to AConfig.DecisionLayerCount - 1 do
  begin
    GlobalLayer := AConfig.EncoderLayerCount + I;
    FDecisionLayers[I].AttentionNorm := UploadFloat32Tensor(AGGUF,
      TaktLayaBlockTensorName(GlobalLayer, 'attn_norm.weight'), Hidden);
    FDecisionLayers[I].AttentionNormBias := UploadFloat32Tensor(AGGUF,
      TaktLayaBlockTensorName(GlobalLayer, 'attn_norm.bias'), Hidden);
    FDecisionLayers[I].AttentionQKV := UploadMatrixTensor(AGGUF,
      TaktLayaBlockTensorName(GlobalLayer, 'attn_qkv.weight'), Hidden,
      3 * Hidden);
    FDecisionLayers[I].AttentionQKVBias := UploadFloat32Tensor(AGGUF,
      TaktLayaBlockTensorName(GlobalLayer, 'attn_qkv.bias'), 3 * Hidden);
    FDecisionLayers[I].AttentionOutput := UploadMatrixTensor(AGGUF,
      TaktLayaBlockTensorName(GlobalLayer, 'attn_output.weight'), Hidden,
      Hidden);
    FDecisionLayers[I].AttentionOutputBias := UploadFloat32Tensor(AGGUF,
      TaktLayaBlockTensorName(GlobalLayer, 'attn_output.bias'), Hidden);
    FDecisionLayers[I].FFNNorm := UploadFloat32Tensor(AGGUF,
      TaktLayaBlockTensorName(GlobalLayer, 'ffn_norm.weight'), Hidden);
    FDecisionLayers[I].FFNNormBias := UploadFloat32Tensor(AGGUF,
      TaktLayaBlockTensorName(GlobalLayer, 'ffn_norm.bias'), Hidden);
    FDecisionLayers[I].FFNUp := UploadMatrixTensor(AGGUF,
      TaktLayaBlockTensorName(GlobalLayer, 'ffn_up.weight'), Hidden,
      DecisionIntermediate);
    FDecisionLayers[I].FFNUpBias := UploadFloat32Tensor(AGGUF,
      TaktLayaBlockTensorName(GlobalLayer, 'ffn_up.bias'),
      DecisionIntermediate);
    FDecisionLayers[I].FFNDown := UploadMatrixTensor(AGGUF,
      TaktLayaBlockTensorName(GlobalLayer, 'ffn_down.weight'),
      DecisionIntermediate, Hidden);
    FDecisionLayers[I].FFNDownBias := UploadFloat32Tensor(AGGUF,
      TaktLayaBlockTensorName(GlobalLayer, 'ffn_down.bias'), Hidden);
  end;
end;

destructor TLayaMetalWeights.Destroy;
var
  I: Integer;
begin
  if FMetal <> nil then
  begin
    for I := 0 to High(FDecisionLayers) do
    begin
      FMetal.ReleaseObject(FDecisionLayers[I].AttentionNorm);
      FMetal.ReleaseObject(FDecisionLayers[I].AttentionNormBias);
      ReleaseMatrix(FDecisionLayers[I].AttentionQKV);
      FMetal.ReleaseObject(FDecisionLayers[I].AttentionQKVBias);
      ReleaseMatrix(FDecisionLayers[I].AttentionOutput);
      FMetal.ReleaseObject(FDecisionLayers[I].AttentionOutputBias);
      FMetal.ReleaseObject(FDecisionLayers[I].FFNNorm);
      FMetal.ReleaseObject(FDecisionLayers[I].FFNNormBias);
      ReleaseMatrix(FDecisionLayers[I].FFNUp);
      FMetal.ReleaseObject(FDecisionLayers[I].FFNUpBias);
      ReleaseMatrix(FDecisionLayers[I].FFNDown);
      FMetal.ReleaseObject(FDecisionLayers[I].FFNDownBias);
    end;
    for I := 0 to High(FEncoderLayers) do
    begin
      FMetal.ReleaseObject(FEncoderLayers[I].AttentionNorm);
      ReleaseMatrix(FEncoderLayers[I].AttentionQKV);
      ReleaseMatrix(FEncoderLayers[I].AttentionOutput);
      FMetal.ReleaseObject(FEncoderLayers[I].FFNNorm);
      ReleaseMatrix(FEncoderLayers[I].FFNUp);
      ReleaseMatrix(FEncoderLayers[I].FFNDown);
    end;
    for I := 0 to LAYA_TOKEN_TYPE_COUNT - 1 do
      FMetal.ReleaseObject(FTokenTypeBuffers[I]);
    FMetal.ReleaseObject(FOutputNorm);
    FMetal.ReleaseObject(FTokenEmbeddingNorm);
    ReleaseMatrix(FTokenEmbedding);
    FMetal.ReleaseObject(FDummyBuffer);
    FMetal.Free;
  end;
  inherited Destroy;
end;

function TLayaMetalWeights.TokenTypeBuffer(
  const ATypeIndex: Integer): TTaktMetalBuffer;
begin
  Result := FTokenTypeBuffers[ATypeIndex];
end;

function TLayaMetalWeights.EncoderLayer(
  const AIndex: Integer): TMetalEncoderLayer;
begin
  Result := FEncoderLayers[AIndex];
end;

function TLayaMetalWeights.DecisionLayer(
  const AIndex: Integer): TMetalDecisionLayer;
begin
  Result := FDecisionLayers[AIndex];
end;

constructor TLayaMetalWorkspace.Create(const AWeights: TLayaMetalWeights);
var
  ScratchBytes: NativeUInt;
begin
  inherited Create;
  FWeights := AWeights;
  FWeightsInterface := AWeights;
  FCapacitySequenceLength := 0;
  ScratchBytes := NativeUInt(Max(Int64(64), AWeights.MaxWeightElements)) * 2;
  FWeightScratchF16 := AWeights.Metal.CreateBuffer(ScratchBytes);
end;

destructor TLayaMetalWorkspace.Destroy;
begin
  ReleaseSequenceBuffers;
  FWeights.Metal.ReleaseObject(FWeightScratchF16);
  FWeightsInterface := nil;
  inherited Destroy;
end;

procedure TLayaMetalWorkspace.ReleaseSequenceBuffers;
begin
  FWeights.Metal.ReleaseObject(FTokenIdsBuffer);
  FWeights.Metal.ReleaseObject(FHiddenBuffer);
  FWeights.Metal.ReleaseObject(FNormedBuffer);
  FWeights.Metal.ReleaseObject(FQKVBuffer);
  FWeights.Metal.ReleaseObject(FQueryBuffer);
  FWeights.Metal.ReleaseObject(FKeyBuffer);
  FWeights.Metal.ReleaseObject(FValueBuffer);
  FWeights.Metal.ReleaseObject(FAttentionOutputBuffer);
  FWeights.Metal.ReleaseObject(FProjectionBuffer);
  FWeights.Metal.ReleaseObject(FFFNUpBuffer);
  FWeights.Metal.ReleaseObject(FFFNGatedBuffer);
  FTokenIdsBuffer := nil;
  FHiddenBuffer := nil;
  FNormedBuffer := nil;
  FQKVBuffer := nil;
  FQueryBuffer := nil;
  FKeyBuffer := nil;
  FValueBuffer := nil;
  FAttentionOutputBuffer := nil;
  FProjectionBuffer := nil;
  FFFNUpBuffer := nil;
  FFFNGatedBuffer := nil;
  FCapacitySequenceLength := 0;
end;

procedure TLayaMetalWorkspace.EnsureCapacity(const ASequenceLength: Integer);
var
  PreviousCapacity: Integer;
  NewCapacity: Integer;
  Hidden: NativeUInt;
  MaxUpWidth: NativeUInt;
  MaxGateWidth: NativeUInt;
  Metal: TTaktMetalContext;
begin
  if ASequenceLength <= FCapacitySequenceLength then
    Exit;
  PreviousCapacity := FCapacitySequenceLength;
  ReleaseSequenceBuffers;

  NewCapacity := Max(64, ASequenceLength);
  if NewCapacity < PreviousCapacity * 2 then
    NewCapacity := PreviousCapacity * 2;

  Hidden := NativeUInt(FWeights.Config.HiddenSize);
  MaxUpWidth := NativeUInt(Max(FWeights.Config.EncoderIntermediateSize * 2,
    FWeights.Config.DecisionIntermediateSize));
  MaxGateWidth := NativeUInt(Max(FWeights.Config.EncoderIntermediateSize,
    FWeights.Config.DecisionIntermediateSize));

  Metal := FWeights.Metal;
  FTokenIdsBuffer := Metal.CreateBuffer(NativeUInt(NewCapacity) * SizeOf(Int32));
  FHiddenBuffer := Metal.CreateBuffer(NativeUInt(NewCapacity) * Hidden * 2);
  FNormedBuffer := Metal.CreateBuffer(NativeUInt(NewCapacity) * Hidden * 2);
  FQKVBuffer := Metal.CreateBuffer(NativeUInt(NewCapacity) * Hidden * 3 * 2);
  FQueryBuffer := Metal.CreateBuffer(NativeUInt(NewCapacity) * Hidden * 2);
  FKeyBuffer := Metal.CreateBuffer(NativeUInt(NewCapacity) * Hidden * 2);
  FValueBuffer := Metal.CreateBuffer(NativeUInt(NewCapacity) * Hidden * 2);
  FAttentionOutputBuffer := Metal.CreateBuffer(
    NativeUInt(NewCapacity) * Hidden * 2);
  FProjectionBuffer := Metal.CreateBuffer(NativeUInt(NewCapacity) * Hidden * 2);
  FFFNUpBuffer := Metal.CreateBuffer(NativeUInt(NewCapacity) * MaxUpWidth * 2);
  FFFNGatedBuffer := Metal.CreateBuffer(
    NativeUInt(NewCapacity) * MaxGateWidth * 2);
  FCapacitySequenceLength := NewCapacity;
end;

procedure TLayaMetalWorkspace.EncodeEmbedAndNorm(
  const ACommandBuffer: TTaktMetalCommandBuffer; const ASequenceLength: UInt32);
var
  Encoder: TTaktMetalComputeEncoder;
  Parameters: TEmbedParameters;
  Metal: TTaktMetalContext;
begin
  Metal := FWeights.Metal;
  Parameters.SequenceLength := ASequenceLength;
  Parameters.HiddenSize := UInt32(FWeights.Config.HiddenSize);
  Parameters.IsQ8 := Ord(FWeights.TokenEmbedding.IsQ8);
  Parameters.Epsilon := FWeights.Config.LayerNormEpsilon;

  Encoder := Metal.BeginComputeEncoder(ACommandBuffer);
  Metal.SetComputePipeline(Encoder, Metal.EmbedNormPipeline);
  Metal.SetComputeBuffer(Encoder, FTokenIdsBuffer, 0, 0);
  Metal.SetComputeBuffer(Encoder, FWeights.TokenEmbedding.Buffer, 0, 1);
  Metal.SetComputeBuffer(Encoder, FWeights.TokenEmbeddingNorm, 0, 2);
  Metal.SetComputeBuffer(Encoder, FHiddenBuffer, 0, 3);
  Metal.SetComputeBytes(Encoder, @Parameters, SizeOf(Parameters), 4);
  Metal.DispatchThreadgroups(Encoder, TaktMTLSizeMake(ASequenceLength),
    TaktMTLSizeMake(256));
  Metal.EndComputeEncoder(Encoder);
end;

procedure TLayaMetalWorkspace.EncodeLayerNorm(
  const ACommandBuffer: TTaktMetalCommandBuffer;
  const AInput, AWeight, ABias, AOutput: TTaktMetalBuffer;
  const ARows, AColumns: UInt32; const AHasBias: Boolean);
var
  Encoder: TTaktMetalComputeEncoder;
  Parameters: TNormParameters;
  BiasBuffer: TTaktMetalBuffer;
  Metal: TTaktMetalContext;
begin
  Metal := FWeights.Metal;
  Parameters.Rows := ARows;
  Parameters.Columns := AColumns;
  Parameters.HasBias := Ord(AHasBias);
  Parameters.Epsilon := FWeights.Config.LayerNormEpsilon;
  if AHasBias then
    BiasBuffer := ABias
  else
    BiasBuffer := FWeights.DummyBuffer;

  Encoder := Metal.BeginComputeEncoder(ACommandBuffer);
  Metal.SetComputePipeline(Encoder, Metal.LayerNormPipeline);
  Metal.SetComputeBuffer(Encoder, AInput, 0, 0);
  Metal.SetComputeBuffer(Encoder, AWeight, 0, 1);
  Metal.SetComputeBuffer(Encoder, BiasBuffer, 0, 2);
  Metal.SetComputeBuffer(Encoder, AOutput, 0, 3);
  Metal.SetComputeBytes(Encoder, @Parameters, SizeOf(Parameters), 4);
  Metal.DispatchThreadgroups(Encoder, TaktMTLSizeMake(ARows),
    TaktMTLSizeMake(256));
  Metal.EndComputeEncoder(Encoder);
end;

procedure TLayaMetalWorkspace.EncodeBiasResidualReLU(
  const ACommandBuffer: TTaktMetalCommandBuffer;
  const ATarget, AResidual, ABias: TTaktMetalBuffer;
  const ARows, AColumns, AMode, AApplyReLU: UInt32);
var
  Encoder: TTaktMetalComputeEncoder;
  Parameters: TBiasParameters;
  ResidualBuffer: TTaktMetalBuffer;
  BiasBuffer: TTaktMetalBuffer;
  Metal: TTaktMetalContext;
begin
  Metal := FWeights.Metal;
  Parameters.Rows := ARows;
  Parameters.Columns := AColumns;
  Parameters.AddResidual := AMode;
  Parameters.ApplyReLU := AApplyReLU;
  if AResidual <> nil then
    ResidualBuffer := AResidual
  else
    ResidualBuffer := FWeights.DummyBuffer;
  if ABias <> nil then
    BiasBuffer := ABias
  else
    BiasBuffer := FWeights.DummyBuffer;

  Encoder := Metal.BeginComputeEncoder(ACommandBuffer);
  Metal.SetComputePipeline(Encoder, Metal.BiasResidualReLUPipeline);
  Metal.SetComputeBuffer(Encoder, ATarget, 0, 0);
  Metal.SetComputeBuffer(Encoder, ResidualBuffer, 0, 1);
  Metal.SetComputeBuffer(Encoder, BiasBuffer, 0, 2);
  Metal.SetComputeBytes(Encoder, @Parameters, SizeOf(Parameters), 3);
  Metal.DispatchThreads(Encoder, TaktMTLSizeMake(NativeUInt(ARows) * AColumns),
    TaktMTLSizeMake(256));
  Metal.EndComputeEncoder(Encoder);
end;

procedure TLayaMetalWorkspace.EncodeSplitQKVAndAttention(
  const ACommandBuffer: TTaktMetalCommandBuffer; const ABias: TTaktMetalBuffer;
  const AHasBias, AApplyRoPE: Boolean; const ARoPETheta: Single;
  const AWindowHalfWidth, ASequenceLength: UInt32);
var
  Encoder: TTaktMetalComputeEncoder;
  RoPEParameters: TRoPEParameters;
  AttentionParameters: TAttentionParameters;
  BiasBuffer: TTaktMetalBuffer;
  Metal: TTaktMetalContext;
  HeadDimension: UInt32;
  HeadCount: UInt32;
begin
  Metal := FWeights.Metal;
  HeadDimension := UInt32(FWeights.Config.HeadDimension);
  HeadCount := UInt32(FWeights.Config.HeadCount);
  if AHasBias then
    BiasBuffer := ABias
  else
    BiasBuffer := FWeights.DummyBuffer;

  RoPEParameters.SequenceLength := ASequenceLength;
  RoPEParameters.HeadCount := HeadCount;
  RoPEParameters.HeadDimension := HeadDimension;
  RoPEParameters.HasBias := Ord(AHasBias);
  RoPEParameters.ApplyRoPE := Ord(AApplyRoPE);
  RoPEParameters.RoPETheta := ARoPETheta;

  Encoder := Metal.BeginComputeEncoder(ACommandBuffer);
  Metal.SetComputePipeline(Encoder, Metal.SplitQKVRoPEPipeline);
  Metal.SetComputeBuffer(Encoder, FQKVBuffer, 0, 0);
  Metal.SetComputeBuffer(Encoder, BiasBuffer, 0, 1);
  Metal.SetComputeBuffer(Encoder, FQueryBuffer, 0, 2);
  Metal.SetComputeBuffer(Encoder, FKeyBuffer, 0, 3);
  Metal.SetComputeBuffer(Encoder, FValueBuffer, 0, 4);
  Metal.SetComputeBytes(Encoder, @RoPEParameters, SizeOf(RoPEParameters), 5);
  Metal.DispatchThreads(Encoder,
    TaktMTLSizeMake(HeadDimension div 2, HeadCount, ASequenceLength),
    TaktMTLSizeMake(Min(UInt32(32), HeadDimension div 2), 1, 1));
  Metal.EndComputeEncoder(Encoder);

  AttentionParameters.SequenceLength := ASequenceLength;
  AttentionParameters.HeadCount := HeadCount;
  AttentionParameters.HeadDimension := HeadDimension;
  AttentionParameters.WindowHalfWidth := AWindowHalfWidth;
  AttentionParameters.Scale := 1.0 / Sqrt(Double(HeadDimension));

  Encoder := Metal.BeginComputeEncoder(ACommandBuffer);
  Metal.SetComputePipeline(Encoder, Metal.OnlineAttentionPipeline);
  Metal.SetComputeBuffer(Encoder, FQueryBuffer, 0, 0);
  Metal.SetComputeBuffer(Encoder, FKeyBuffer, 0, 1);
  Metal.SetComputeBuffer(Encoder, FValueBuffer, 0, 2);
  Metal.SetComputeBuffer(Encoder, FAttentionOutputBuffer, 0, 3);
  Metal.SetComputeBytes(Encoder, @AttentionParameters,
    SizeOf(AttentionParameters), 4);
  Metal.DispatchThreadgroups(Encoder,
    TaktMTLSizeMake(ASequenceLength, HeadCount, 1),
    TaktMTLSizeMake(LAYA_METAL_MAX_HEAD_DIMENSION, 1, 1));
  Metal.EndComputeEncoder(Encoder);
end;

procedure TLayaMetalWorkspace.EncodeGeGLU(
  const ACommandBuffer: TTaktMetalCommandBuffer;
  const ASequenceLength, AIntermediateSize: UInt32);
var
  Encoder: TTaktMetalComputeEncoder;
  Parameters: TGeGLUParameters;
  Metal: TTaktMetalContext;
begin
  Metal := FWeights.Metal;
  Parameters.Rows := ASequenceLength;
  Parameters.IntermediateSize := AIntermediateSize;
  Encoder := Metal.BeginComputeEncoder(ACommandBuffer);
  Metal.SetComputePipeline(Encoder, Metal.GeGLUPipeline);
  Metal.SetComputeBuffer(Encoder, FFFNUpBuffer, 0, 0);
  Metal.SetComputeBuffer(Encoder, FFFNGatedBuffer, 0, 1);
  Metal.SetComputeBytes(Encoder, @Parameters, SizeOf(Parameters), 2);
  Metal.DispatchThreads(Encoder,
    TaktMTLSizeMake(AIntermediateSize, ASequenceLength, 1),
    TaktMTLSizeMake(64, 1, 1));
  Metal.EndComputeEncoder(Encoder);
end;

procedure TLayaMetalWorkspace.EncodeEncoderLayer(
  const ACommandBuffer: TTaktMetalCommandBuffer; const ALayerIndex: Integer;
  const ASequenceLength: UInt32);
var
  Layer: TMetalEncoderLayer;
  Config: TLayaConfig;
  Metal: TTaktMetalContext;
  Hidden: UInt32;
  IntermediateSize: UInt32;
  QKVInput: TTaktMetalBuffer;
  RoPETheta: Double;
  WindowHalfWidth: Integer;
begin
  Layer := FWeights.EncoderLayer(ALayerIndex);
  Config := FWeights.Config;
  Metal := FWeights.Metal;
  Hidden := UInt32(Config.HiddenSize);
  IntermediateSize := UInt32(Config.EncoderIntermediateSize);

  if Layer.HasAttentionNorm then
  begin
    EncodeLayerNorm(ACommandBuffer, FHiddenBuffer, Layer.AttentionNorm, nil,
      FNormedBuffer, ASequenceLength, Hidden, False);
    QKVInput := FNormedBuffer;
  end
  else
    QKVInput := FHiddenBuffer;

  Metal.EncodeLinearF16OrQ8(ACommandBuffer, QKVInput, Layer.AttentionQKV.Buffer,
    Layer.AttentionQKV.IsQ8, FWeightScratchF16, FQKVBuffer, ASequenceLength,
    Hidden, 3 * Hidden);

  TaktLayaLayerAttentionParameters(Config, ALayerIndex, RoPETheta,
    WindowHalfWidth);

  EncodeSplitQKVAndAttention(ACommandBuffer, nil, False, True,
    Single(RoPETheta), UInt32(WindowHalfWidth), ASequenceLength);

  Metal.EncodeLinearF16OrQ8(ACommandBuffer, FAttentionOutputBuffer,
    Layer.AttentionOutput.Buffer, Layer.AttentionOutput.IsQ8,
    FWeightScratchF16, FProjectionBuffer, ASequenceLength, Hidden, Hidden);
  EncodeBiasResidualReLU(ACommandBuffer, FHiddenBuffer, FProjectionBuffer, nil,
    ASequenceLength, Hidden, 1, 0);

  EncodeLayerNorm(ACommandBuffer, FHiddenBuffer, Layer.FFNNorm, nil,
    FNormedBuffer, ASequenceLength, Hidden, False);
  Metal.EncodeLinearF16OrQ8(ACommandBuffer, FNormedBuffer, Layer.FFNUp.Buffer,
    Layer.FFNUp.IsQ8, FWeightScratchF16, FFFNUpBuffer, ASequenceLength, Hidden,
    2 * IntermediateSize);
  EncodeGeGLU(ACommandBuffer, ASequenceLength, IntermediateSize);
  Metal.EncodeLinearF16OrQ8(ACommandBuffer, FFFNGatedBuffer,
    Layer.FFNDown.Buffer, Layer.FFNDown.IsQ8, FWeightScratchF16,
    FProjectionBuffer, ASequenceLength, IntermediateSize, Hidden);
  EncodeBiasResidualReLU(ACommandBuffer, FHiddenBuffer, FProjectionBuffer, nil,
    ASequenceLength, Hidden, 1, 0);
end;

procedure TLayaMetalWorkspace.EncodeDecisionLayer(
  const ACommandBuffer: TTaktMetalCommandBuffer; const ALayerIndex: Integer;
  const ASequenceLength: UInt32);
var
  Layer: TMetalDecisionLayer;
  Config: TLayaConfig;
  Metal: TTaktMetalContext;
  Hidden: UInt32;
  IntermediateSize: UInt32;
begin
  Layer := FWeights.DecisionLayer(ALayerIndex);
  Config := FWeights.Config;
  Metal := FWeights.Metal;
  Hidden := UInt32(Config.HiddenSize);
  IntermediateSize := UInt32(Config.DecisionIntermediateSize);

  EncodeLayerNorm(ACommandBuffer, FHiddenBuffer, Layer.AttentionNorm,
    Layer.AttentionNormBias, FNormedBuffer, ASequenceLength, Hidden, True);

  Metal.EncodeLinearF16OrQ8(ACommandBuffer, FNormedBuffer,
    Layer.AttentionQKV.Buffer, Layer.AttentionQKV.IsQ8, FWeightScratchF16,
    FQKVBuffer, ASequenceLength, Hidden, 3 * Hidden);

  EncodeSplitQKVAndAttention(ACommandBuffer, Layer.AttentionQKVBias, True,
    False, 1.0, 0, ASequenceLength);

  Metal.EncodeLinearF16OrQ8(ACommandBuffer, FAttentionOutputBuffer,
    Layer.AttentionOutput.Buffer, Layer.AttentionOutput.IsQ8,
    FWeightScratchF16, FProjectionBuffer, ASequenceLength, Hidden, Hidden);
  EncodeBiasResidualReLU(ACommandBuffer, FHiddenBuffer, FProjectionBuffer,
    Layer.AttentionOutputBias, ASequenceLength, Hidden, 2, 0);

  EncodeLayerNorm(ACommandBuffer, FHiddenBuffer, Layer.FFNNorm,
    Layer.FFNNormBias, FNormedBuffer, ASequenceLength, Hidden, True);
  Metal.EncodeLinearF16OrQ8(ACommandBuffer, FNormedBuffer, Layer.FFNUp.Buffer,
    Layer.FFNUp.IsQ8, FWeightScratchF16, FFFNUpBuffer, ASequenceLength, Hidden,
    IntermediateSize);
  EncodeBiasResidualReLU(ACommandBuffer, FFFNUpBuffer, nil, Layer.FFNUpBias,
    ASequenceLength, IntermediateSize, 3, 1);
  Metal.EncodeLinearF16OrQ8(ACommandBuffer, FFFNUpBuffer, Layer.FFNDown.Buffer,
    Layer.FFNDown.IsQ8, FWeightScratchF16, FProjectionBuffer, ASequenceLength,
    IntermediateSize, Hidden);
  EncodeBiasResidualReLU(ACommandBuffer, FHiddenBuffer, FProjectionBuffer,
    Layer.FFNDownBias, ASequenceLength, Hidden, 2, 0);
end;

function TLayaMetalWorkspace.RunForward(
  const AEncoded: TLayaEncodedQuestion): TDoubleArray;
var
  SequenceLength: Integer;
  Hidden: Integer;
  Pool: Pointer;
  CommandBuffer: TTaktMetalCommandBuffer;
  LayerIndex: Integer;
  TokenPointer: PInt32;
  HiddenHalfPointer: PUInt16;
  MarkerHidden: TSingleArray;
  MarkerIndex: Integer;
  MarkerPosition: Integer;
  ColumnIndex: Integer;
begin
  TaktValidateLayaInput(FWeights.Config, AEncoded);
  SequenceLength := Length(AEncoded.Tokens);
  Hidden := FWeights.Config.HiddenSize;

  EnsureCapacity(SequenceLength);
  TokenPointer := PInt32(FWeights.Metal.BufferContents(FTokenIdsBuffer));
  Move(AEncoded.Tokens[0], TokenPointer^, SequenceLength * SizeOf(Int32));

  Pool := FWeights.Metal.BeginAutoreleasePool;
  try
    CommandBuffer := FWeights.Metal.BeginCommandBuffer;

    EncodeEmbedAndNorm(CommandBuffer, UInt32(SequenceLength));
    for LayerIndex := 0 to FWeights.Config.EncoderLayerCount - 1 do
      EncodeEncoderLayer(CommandBuffer, LayerIndex, UInt32(SequenceLength));

    EncodeLayerNorm(CommandBuffer, FHiddenBuffer, FWeights.OutputNorm, nil,
      FHiddenBuffer, UInt32(SequenceLength), UInt32(Hidden), False);
    EncodeBiasResidualReLU(CommandBuffer, FHiddenBuffer, nil,
      FWeights.TokenTypeBuffer(AEncoded.QuestionTypeIndex),
      UInt32(SequenceLength), UInt32(Hidden), 3, 0);

    for LayerIndex := 0 to FWeights.Config.DecisionLayerCount - 1 do
      EncodeDecisionLayer(CommandBuffer, LayerIndex, UInt32(SequenceLength));

    FWeights.Metal.CommitAndWait(CommandBuffer);
  finally
    FWeights.Metal.EndAutoreleasePool(Pool);
  end;

  HiddenHalfPointer := PUInt16(FWeights.Metal.BufferContents(FHiddenBuffer));
  SetLength(MarkerHidden, Length(AEncoded.MarkerPositions) * Hidden);
  for MarkerIndex := 0 to High(AEncoded.MarkerPositions) do
  begin
    MarkerPosition := AEncoded.MarkerPositions[MarkerIndex];
    for ColumnIndex := 0 to Hidden - 1 do
      MarkerHidden[MarkerIndex * Hidden + ColumnIndex] :=
        TaktHalfToSingle(HiddenHalfPointer[MarkerPosition * Hidden + ColumnIndex]);
  end;

  Result := TaktScoreLayaMarkersCPU(FWeights.Scorer, MarkerHidden,
    Length(AEncoded.MarkerPositions), Hidden, FWeights.Config.LayerNormEpsilon);
end;

end.
