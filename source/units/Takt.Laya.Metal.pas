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
    FTokenTypeBuffers: array[0..2] of TTaktMetalBuffer;
    FEncoderLayers: array of TMetalEncoderLayer;
    FDecisionLayers: array of TMetalDecisionLayer;
    FScorer: TLayaScorerWeights;
    FDummyBuffer: TTaktMetalBuffer;
    FMaxWeightElements: Int64;
    FResidentBytes: Int64;
    function UploadFloat32Tensor(const AGGUF: TTaktGGUFFile;
      const AName: UTF8String): TTaktMetalBuffer;
    function UploadMatrixTensor(const AGGUF: TTaktGGUFFile;
      const AName: UTF8String): TMetalWeightMatrix;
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
    FWeightsRef: IInterface;
    FCapacitySeqLen: Integer;
    FTokenIdsBuffer: TTaktMetalBuffer;
    FWeightScratchF16: TTaktMetalBuffer;
    FHiddenBuffer: TTaktMetalBuffer;
    FNormedBuffer: TTaktMetalBuffer;
    FQKVBuffer: TTaktMetalBuffer;
    FQueryBuffer: TTaktMetalBuffer;
    FKeyBuffer: TTaktMetalBuffer;
    FValueBuffer: TTaktMetalBuffer;
    FAttnOutBuffer: TTaktMetalBuffer;
    FProjBuffer: TTaktMetalBuffer;
    FFFNUpBuffer: TTaktMetalBuffer;
    FFFNGatedBuffer: TTaktMetalBuffer;
    procedure ReleaseSequenceBuffers;
    procedure EnsureCapacity(const ASequenceLength: Integer);
    procedure EncodeEmbedAndNorm(const ACmd: TTaktMetalCommandBuffer;
      const ASeqLen: UInt32);
    procedure EncodeLayerNorm(const ACmd: TTaktMetalCommandBuffer;
      const AInput, AWeight, ABias, AOutput: TTaktMetalBuffer;
      const ARows, ACols: UInt32; const AHasBias: Boolean);
    procedure EncodeBiasResidualReLU(const ACmd: TTaktMetalCommandBuffer;
      const ATarget, AResidual, ABias: TTaktMetalBuffer;
      const ARows, ACols, AMode, AApplyReLU: UInt32);
    procedure EncodeSplitQKVAndAttention(const ACmd: TTaktMetalCommandBuffer;
      const ABias: TTaktMetalBuffer; const AHasBias, AApplyRoPE: Boolean;
      const ARoPETheta: Single; const AWindowHalf, ASeqLen: UInt32);
    procedure EncodeGeGLU(const ACmd: TTaktMetalCommandBuffer;
      const ASeqLen, AInterSize: UInt32);
    procedure EncodeEncoderLayer(const ACmd: TTaktMetalCommandBuffer;
      const ALayerIndex: Integer; const ASeqLen: UInt32);
    procedure EncodeDecisionLayer(const ACmd: TTaktMetalCommandBuffer;
      const ALayerIndex: Integer; const ASeqLen: UInt32);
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
  TEmbedParams = packed record
    SeqLen: UInt32;
    Hidden: UInt32;
    IsQ8: UInt32;
    Epsilon: Single;
  end;

  TNormParams = packed record
    Rows: UInt32;
    Cols: UInt32;
    HasBias: UInt32;
    Epsilon: Single;
  end;

  TBiasParams = packed record
    Rows: UInt32;
    Cols: UInt32;
    AddResidual: UInt32;
    ApplyReLU: UInt32;
  end;

  TRoPEParams = packed record
    SeqLen: UInt32;
    NumHeads: UInt32;
    HeadDim: UInt32;
    HasBias: UInt32;
    ApplyRoPE: UInt32;
    RoPETheta: Single;
  end;

  TAttnParams = packed record
    SeqLen: UInt32;
    NumHeads: UInt32;
    HeadDim: UInt32;
    WindowHalf: UInt32;
    Scale: Single;
  end;

  TGeGLUParams = packed record
    Rows: UInt32;
    Inter: UInt32;
  end;

function TLayaMetalWeights.UploadFloat32Tensor(const AGGUF: TTaktGGUFFile;
  const AName: UTF8String): TTaktMetalBuffer;
var
  Values: TSingleArray;
  ByteCount: Int64;
begin
  if not AGGUF.ReadTensorFloat32(AName, Values) then
    raise Exception.CreateFmt('Laya GGUF missing required tensor "%s"',
      [string(AName)]);
  ByteCount := Int64(Length(Values)) * SizeOf(Single);
  Result := FMetal.CreateBufferWithBytes(@Values[0], NativeUInt(ByteCount));
  Inc(FResidentBytes, ByteCount);
end;

function TLayaMetalWeights.UploadMatrixTensor(const AGGUF: TTaktGGUFFile;
  const AName: UTF8String): TMetalWeightMatrix;
var
  TensorInfo: TGGUFTensorInfo;
  RawBytes: TBytes;
  FloatValues: TSingleArray;
  HalfValues: array of UInt16;
  I: Integer;
begin
  Result := Default(TMetalWeightMatrix);
  if not AGGUF.TryFindTensor(AName, TensorInfo) then
    raise Exception.CreateFmt('Laya GGUF missing required tensor "%s"',
      [string(AName)]);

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
  if not AGGUF.ReadTensorFloat32(AName, FloatValues) then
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
  Prefix: UTF8String;
  TokenTypes: TSingleArray;
  HiddenBytes: NativeUInt;
  OptionalInfo: TGGUFTensorInfo;
begin
  inherited Create;
  FConfig := AConfig;
  FMetal := TTaktMetalContext.Create;
  FMaxWeightElements := 0;
  FResidentBytes := 0;

  FDummyBuffer := FMetal.CreateBuffer(64);
  FTokenEmbedding := UploadMatrixTensor(AGGUF, 'token_embd.weight');
  // Do not let token_embd (vocab * hidden) inflate per-layer scratch buffer.
  FMaxWeightElements := 0;

  FTokenEmbeddingNorm := UploadFloat32Tensor(AGGUF, 'token_embd_norm.weight');
  FOutputNorm := UploadFloat32Tensor(AGGUF, 'output_norm.weight');

  if not AGGUF.ReadTensorFloat32('token_types.weight', TokenTypes) then
    raise Exception.Create('Laya GGUF missing token_types.weight');
  HiddenBytes := NativeUInt(AConfig.HiddenSize) * SizeOf(Single);
  for I := 0 to 2 do
  begin
    FTokenTypeBuffers[I] := FMetal.CreateBufferWithBytes(
      @TokenTypes[I * AConfig.HiddenSize], HiddenBytes);
    Inc(FResidentBytes, Int64(HiddenBytes));
  end;

  TaktLoadLayaScorerWeights(AGGUF, FScorer);

  SetLength(FEncoderLayers, AConfig.EncoderLayerCount);
  for I := 0 to AConfig.EncoderLayerCount - 1 do
  begin
    Prefix := UTF8String('blk.' + IntToStr(I) + '.');
    if AGGUF.TryFindTensor(Prefix + 'attn_norm.weight', OptionalInfo) then
    begin
      FEncoderLayers[I].HasAttentionNorm := True;
      FEncoderLayers[I].AttentionNorm :=
        UploadFloat32Tensor(AGGUF, Prefix + 'attn_norm.weight');
    end
    else
      FEncoderLayers[I].HasAttentionNorm := False;

    FEncoderLayers[I].AttentionQKV :=
      UploadMatrixTensor(AGGUF, Prefix + 'attn_qkv.weight');
    FEncoderLayers[I].AttentionOutput :=
      UploadMatrixTensor(AGGUF, Prefix + 'attn_output.weight');
    FEncoderLayers[I].FFNNorm :=
      UploadFloat32Tensor(AGGUF, Prefix + 'ffn_norm.weight');
    FEncoderLayers[I].FFNUp :=
      UploadMatrixTensor(AGGUF, Prefix + 'ffn_up.weight');
    FEncoderLayers[I].FFNDown :=
      UploadMatrixTensor(AGGUF, Prefix + 'ffn_down.weight');
  end;

  SetLength(FDecisionLayers, AConfig.DecisionLayerCount);
  for I := 0 to AConfig.DecisionLayerCount - 1 do
  begin
    GlobalLayer := AConfig.EncoderLayerCount + I;
    Prefix := UTF8String('blk.' + IntToStr(GlobalLayer) + '.');
    FDecisionLayers[I].AttentionNorm :=
      UploadFloat32Tensor(AGGUF, Prefix + 'attn_norm.weight');
    FDecisionLayers[I].AttentionNormBias :=
      UploadFloat32Tensor(AGGUF, Prefix + 'attn_norm.bias');
    FDecisionLayers[I].AttentionQKV :=
      UploadMatrixTensor(AGGUF, Prefix + 'attn_qkv.weight');
    FDecisionLayers[I].AttentionQKVBias :=
      UploadFloat32Tensor(AGGUF, Prefix + 'attn_qkv.bias');
    FDecisionLayers[I].AttentionOutput :=
      UploadMatrixTensor(AGGUF, Prefix + 'attn_output.weight');
    FDecisionLayers[I].AttentionOutputBias :=
      UploadFloat32Tensor(AGGUF, Prefix + 'attn_output.bias');
    FDecisionLayers[I].FFNNorm :=
      UploadFloat32Tensor(AGGUF, Prefix + 'ffn_norm.weight');
    FDecisionLayers[I].FFNNormBias :=
      UploadFloat32Tensor(AGGUF, Prefix + 'ffn_norm.bias');
    FDecisionLayers[I].FFNUp :=
      UploadMatrixTensor(AGGUF, Prefix + 'ffn_up.weight');
    FDecisionLayers[I].FFNUpBias :=
      UploadFloat32Tensor(AGGUF, Prefix + 'ffn_up.bias');
    FDecisionLayers[I].FFNDown :=
      UploadMatrixTensor(AGGUF, Prefix + 'ffn_down.weight');
    FDecisionLayers[I].FFNDownBias :=
      UploadFloat32Tensor(AGGUF, Prefix + 'ffn_down.bias');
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
    for I := 0 to 2 do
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
  FWeightsRef := AWeights;
  FCapacitySeqLen := 0;
  ScratchBytes := NativeUInt(Max(Int64(64), AWeights.MaxWeightElements)) * 2;
  FWeightScratchF16 := AWeights.Metal.CreateBuffer(ScratchBytes);
end;

destructor TLayaMetalWorkspace.Destroy;
begin
  ReleaseSequenceBuffers;
  FWeights.Metal.ReleaseObject(FWeightScratchF16);
  FWeightsRef := nil;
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
  FWeights.Metal.ReleaseObject(FAttnOutBuffer);
  FWeights.Metal.ReleaseObject(FProjBuffer);
  FWeights.Metal.ReleaseObject(FFFNUpBuffer);
  FWeights.Metal.ReleaseObject(FFFNGatedBuffer);
  FTokenIdsBuffer := nil;
  FHiddenBuffer := nil;
  FNormedBuffer := nil;
  FQKVBuffer := nil;
  FQueryBuffer := nil;
  FKeyBuffer := nil;
  FValueBuffer := nil;
  FAttnOutBuffer := nil;
  FProjBuffer := nil;
  FFFNUpBuffer := nil;
  FFFNGatedBuffer := nil;
  FCapacitySeqLen := 0;
end;

procedure TLayaMetalWorkspace.EnsureCapacity(const ASequenceLength: Integer);
var
  NewCap: Integer;
  Hidden: NativeUInt;
  MaxUp: NativeUInt;
  MaxGate: NativeUInt;
  Metal: TTaktMetalContext;
begin
  if ASequenceLength <= FCapacitySeqLen then
    Exit;
  ReleaseSequenceBuffers;

  NewCap := Max(64, ASequenceLength);
  if NewCap < FCapacitySeqLen * 2 then
    NewCap := FCapacitySeqLen * 2;

  Hidden := NativeUInt(FWeights.Config.HiddenSize);
  MaxUp := NativeUInt(Max(FWeights.Config.EncoderIntermediateSize * 2,
    FWeights.Config.DecisionIntermediateSize));
  MaxGate := NativeUInt(Max(FWeights.Config.EncoderIntermediateSize,
    FWeights.Config.DecisionIntermediateSize));

  Metal := FWeights.Metal;
  FTokenIdsBuffer := Metal.CreateBuffer(NativeUInt(NewCap) * SizeOf(Int32));
  FHiddenBuffer := Metal.CreateBuffer(NativeUInt(NewCap) * Hidden * 2);
  FNormedBuffer := Metal.CreateBuffer(NativeUInt(NewCap) * Hidden * 2);
  FQKVBuffer := Metal.CreateBuffer(NativeUInt(NewCap) * Hidden * 3 * 2);
  FQueryBuffer := Metal.CreateBuffer(NativeUInt(NewCap) * Hidden * 2);
  FKeyBuffer := Metal.CreateBuffer(NativeUInt(NewCap) * Hidden * 2);
  FValueBuffer := Metal.CreateBuffer(NativeUInt(NewCap) * Hidden * 2);
  FAttnOutBuffer := Metal.CreateBuffer(NativeUInt(NewCap) * Hidden * 2);
  FProjBuffer := Metal.CreateBuffer(NativeUInt(NewCap) * Hidden * 2);
  FFFNUpBuffer := Metal.CreateBuffer(NativeUInt(NewCap) * MaxUp * 2);
  FFFNGatedBuffer := Metal.CreateBuffer(NativeUInt(NewCap) * MaxGate * 2);
  FCapacitySeqLen := NewCap;
end;

procedure TLayaMetalWorkspace.EncodeEmbedAndNorm(
  const ACmd: TTaktMetalCommandBuffer; const ASeqLen: UInt32);
var
  Encoder: TTaktMetalComputeEncoder;
  Params: TEmbedParams;
  Metal: TTaktMetalContext;
begin
  Metal := FWeights.Metal;
  Params.SeqLen := ASeqLen;
  Params.Hidden := UInt32(FWeights.Config.HiddenSize);
  Params.IsQ8 := Ord(FWeights.TokenEmbedding.IsQ8);
  Params.Epsilon := FWeights.Config.LayerNormEpsilon;

  Encoder := Metal.BeginComputeEncoder(ACmd);
  Metal.SetComputePipeline(Encoder, Metal.EmbedNormPipeline);
  Metal.SetComputeBuffer(Encoder, FTokenIdsBuffer, 0, 0);
  Metal.SetComputeBuffer(Encoder, FWeights.TokenEmbedding.Buffer, 0, 1);
  Metal.SetComputeBuffer(Encoder, FWeights.TokenEmbeddingNorm, 0, 2);
  Metal.SetComputeBuffer(Encoder, FHiddenBuffer, 0, 3);
  Metal.SetComputeBytes(Encoder, @Params, SizeOf(Params), 4);
  Metal.DispatchThreadgroups(Encoder, TaktMTLSizeMake(ASeqLen),
    TaktMTLSizeMake(256));
  Metal.EndComputeEncoder(Encoder);
end;

procedure TLayaMetalWorkspace.EncodeLayerNorm(
  const ACmd: TTaktMetalCommandBuffer;
  const AInput, AWeight, ABias, AOutput: TTaktMetalBuffer;
  const ARows, ACols: UInt32; const AHasBias: Boolean);
var
  Encoder: TTaktMetalComputeEncoder;
  Params: TNormParams;
  BiasBuf: TTaktMetalBuffer;
  Metal: TTaktMetalContext;
begin
  Metal := FWeights.Metal;
  Params.Rows := ARows;
  Params.Cols := ACols;
  Params.HasBias := Ord(AHasBias);
  Params.Epsilon := FWeights.Config.LayerNormEpsilon;
  if AHasBias then
    BiasBuf := ABias
  else
    BiasBuf := FWeights.DummyBuffer;

  Encoder := Metal.BeginComputeEncoder(ACmd);
  Metal.SetComputePipeline(Encoder, Metal.LayerNormPipeline);
  Metal.SetComputeBuffer(Encoder, AInput, 0, 0);
  Metal.SetComputeBuffer(Encoder, AWeight, 0, 1);
  Metal.SetComputeBuffer(Encoder, BiasBuf, 0, 2);
  Metal.SetComputeBuffer(Encoder, AOutput, 0, 3);
  Metal.SetComputeBytes(Encoder, @Params, SizeOf(Params), 4);
  Metal.DispatchThreadgroups(Encoder, TaktMTLSizeMake(ARows),
    TaktMTLSizeMake(256));
  Metal.EndComputeEncoder(Encoder);
end;

procedure TLayaMetalWorkspace.EncodeBiasResidualReLU(
  const ACmd: TTaktMetalCommandBuffer;
  const ATarget, AResidual, ABias: TTaktMetalBuffer;
  const ARows, ACols, AMode, AApplyReLU: UInt32);
var
  Encoder: TTaktMetalComputeEncoder;
  Params: TBiasParams;
  ResBuf: TTaktMetalBuffer;
  BiasBuf: TTaktMetalBuffer;
  Metal: TTaktMetalContext;
begin
  Metal := FWeights.Metal;
  Params.Rows := ARows;
  Params.Cols := ACols;
  Params.AddResidual := AMode;
  Params.ApplyReLU := AApplyReLU;
  if AResidual <> nil then
    ResBuf := AResidual
  else
    ResBuf := FWeights.DummyBuffer;
  if ABias <> nil then
    BiasBuf := ABias
  else
    BiasBuf := FWeights.DummyBuffer;

  Encoder := Metal.BeginComputeEncoder(ACmd);
  Metal.SetComputePipeline(Encoder, Metal.BiasResReLUPipeline);
  Metal.SetComputeBuffer(Encoder, ATarget, 0, 0);
  Metal.SetComputeBuffer(Encoder, ResBuf, 0, 1);
  Metal.SetComputeBuffer(Encoder, BiasBuf, 0, 2);
  Metal.SetComputeBytes(Encoder, @Params, SizeOf(Params), 3);
  Metal.DispatchThreads(Encoder, TaktMTLSizeMake(NativeUInt(ARows) * ACols),
    TaktMTLSizeMake(256));
  Metal.EndComputeEncoder(Encoder);
end;

procedure TLayaMetalWorkspace.EncodeSplitQKVAndAttention(
  const ACmd: TTaktMetalCommandBuffer; const ABias: TTaktMetalBuffer;
  const AHasBias, AApplyRoPE: Boolean; const ARoPETheta: Single;
  const AWindowHalf, ASeqLen: UInt32);
var
  Encoder: TTaktMetalComputeEncoder;
  RoPEParams: TRoPEParams;
  AttnParams: TAttnParams;
  BiasBuf: TTaktMetalBuffer;
  Metal: TTaktMetalContext;
  HeadDim: UInt32;
  NumHeads: UInt32;
begin
  Metal := FWeights.Metal;
  HeadDim := UInt32(FWeights.Config.HeadDimension);
  NumHeads := UInt32(FWeights.Config.HeadCount);
  if AHasBias then
    BiasBuf := ABias
  else
    BiasBuf := FWeights.DummyBuffer;

  RoPEParams.SeqLen := ASeqLen;
  RoPEParams.NumHeads := NumHeads;
  RoPEParams.HeadDim := HeadDim;
  RoPEParams.HasBias := Ord(AHasBias);
  RoPEParams.ApplyRoPE := Ord(AApplyRoPE);
  RoPEParams.RoPETheta := ARoPETheta;

  Encoder := Metal.BeginComputeEncoder(ACmd);
  Metal.SetComputePipeline(Encoder, Metal.SplitQKVRoPEPipeline);
  Metal.SetComputeBuffer(Encoder, FQKVBuffer, 0, 0);
  Metal.SetComputeBuffer(Encoder, BiasBuf, 0, 1);
  Metal.SetComputeBuffer(Encoder, FQueryBuffer, 0, 2);
  Metal.SetComputeBuffer(Encoder, FKeyBuffer, 0, 3);
  Metal.SetComputeBuffer(Encoder, FValueBuffer, 0, 4);
  Metal.SetComputeBytes(Encoder, @RoPEParams, SizeOf(RoPEParams), 5);
  Metal.DispatchThreads(Encoder,
    TaktMTLSizeMake(HeadDim div 2, NumHeads, ASeqLen),
    TaktMTLSizeMake(Min(UInt32(32), HeadDim div 2), 1, 1));
  Metal.EndComputeEncoder(Encoder);

  AttnParams.SeqLen := ASeqLen;
  AttnParams.NumHeads := NumHeads;
  AttnParams.HeadDim := HeadDim;
  AttnParams.WindowHalf := AWindowHalf;
  AttnParams.Scale := 1.0 / Sqrt(Double(HeadDim));

  Encoder := Metal.BeginComputeEncoder(ACmd);
  Metal.SetComputePipeline(Encoder, Metal.FlashAttentionPipeline);
  Metal.SetComputeBuffer(Encoder, FQueryBuffer, 0, 0);
  Metal.SetComputeBuffer(Encoder, FKeyBuffer, 0, 1);
  Metal.SetComputeBuffer(Encoder, FValueBuffer, 0, 2);
  Metal.SetComputeBuffer(Encoder, FAttnOutBuffer, 0, 3);
  Metal.SetComputeBytes(Encoder, @AttnParams, SizeOf(AttnParams), 4);
  Metal.DispatchThreadgroups(Encoder, TaktMTLSizeMake(ASeqLen, NumHeads, 1),
    TaktMTLSizeMake(64, 1, 1));
  Metal.EndComputeEncoder(Encoder);
end;

procedure TLayaMetalWorkspace.EncodeGeGLU(const ACmd: TTaktMetalCommandBuffer;
  const ASeqLen, AInterSize: UInt32);
var
  Encoder: TTaktMetalComputeEncoder;
  Params: TGeGLUParams;
  Metal: TTaktMetalContext;
begin
  Metal := FWeights.Metal;
  Params.Rows := ASeqLen;
  Params.Inter := AInterSize;
  Encoder := Metal.BeginComputeEncoder(ACmd);
  Metal.SetComputePipeline(Encoder, Metal.GeGLUPipeline);
  Metal.SetComputeBuffer(Encoder, FFFNUpBuffer, 0, 0);
  Metal.SetComputeBuffer(Encoder, FFFNGatedBuffer, 0, 1);
  Metal.SetComputeBytes(Encoder, @Params, SizeOf(Params), 2);
  Metal.DispatchThreads(Encoder, TaktMTLSizeMake(AInterSize, ASeqLen, 1),
    TaktMTLSizeMake(64, 1, 1));
  Metal.EndComputeEncoder(Encoder);
end;

procedure TLayaMetalWorkspace.EncodeEncoderLayer(
  const ACmd: TTaktMetalCommandBuffer; const ALayerIndex: Integer;
  const ASeqLen: UInt32);
var
  Layer: TMetalEncoderLayer;
  Config: TLayaConfig;
  Metal: TTaktMetalContext;
  Hidden: UInt32;
  Inter: UInt32;
  QKVInput: TTaktMetalBuffer;
  IsLocal: Boolean;
  RoPETheta: Single;
  WindowHalf: UInt32;
begin
  Layer := FWeights.EncoderLayer(ALayerIndex);
  Config := FWeights.Config;
  Metal := FWeights.Metal;
  Hidden := UInt32(Config.HiddenSize);
  Inter := UInt32(Config.EncoderIntermediateSize);

  if Layer.HasAttentionNorm then
  begin
    EncodeLayerNorm(ACmd, FHiddenBuffer, Layer.AttentionNorm, nil,
      FNormedBuffer, ASeqLen, Hidden, False);
    QKVInput := FNormedBuffer;
  end
  else
    QKVInput := FHiddenBuffer;

  Metal.EncodeLinearF16OrQ8(ACmd, QKVInput, Layer.AttentionQKV.Buffer,
    Layer.AttentionQKV.IsQ8, FWeightScratchF16, FQKVBuffer, ASeqLen, Hidden,
    3 * Hidden);

  IsLocal := TaktLayaIsLocalLayer(Config, ALayerIndex);
  if IsLocal then
  begin
    RoPETheta := Single(Config.LocalRoPETheta);
    WindowHalf := UInt32(Config.SlidingWindow div 2);
  end
  else
  begin
    RoPETheta := Single(Config.GlobalRoPETheta);
    WindowHalf := 0;
  end;

  EncodeSplitQKVAndAttention(ACmd, nil, False, True, RoPETheta, WindowHalf,
    ASeqLen);

  Metal.EncodeLinearF16OrQ8(ACmd, FAttnOutBuffer, Layer.AttentionOutput.Buffer,
    Layer.AttentionOutput.IsQ8, FWeightScratchF16, FProjBuffer, ASeqLen, Hidden,
    Hidden);
  EncodeBiasResidualReLU(ACmd, FHiddenBuffer, FProjBuffer, nil, ASeqLen, Hidden,
    1, 0);

  EncodeLayerNorm(ACmd, FHiddenBuffer, Layer.FFNNorm, nil, FNormedBuffer,
    ASeqLen, Hidden, False);
  Metal.EncodeLinearF16OrQ8(ACmd, FNormedBuffer, Layer.FFNUp.Buffer,
    Layer.FFNUp.IsQ8, FWeightScratchF16, FFFNUpBuffer, ASeqLen, Hidden,
    2 * Inter);
  EncodeGeGLU(ACmd, ASeqLen, Inter);
  Metal.EncodeLinearF16OrQ8(ACmd, FFFNGatedBuffer, Layer.FFNDown.Buffer,
    Layer.FFNDown.IsQ8, FWeightScratchF16, FProjBuffer, ASeqLen, Inter, Hidden);
  EncodeBiasResidualReLU(ACmd, FHiddenBuffer, FProjBuffer, nil, ASeqLen, Hidden,
    1, 0);
end;

procedure TLayaMetalWorkspace.EncodeDecisionLayer(
  const ACmd: TTaktMetalCommandBuffer; const ALayerIndex: Integer;
  const ASeqLen: UInt32);
var
  Layer: TMetalDecisionLayer;
  Config: TLayaConfig;
  Metal: TTaktMetalContext;
  Hidden: UInt32;
  Inter: UInt32;
begin
  Layer := FWeights.DecisionLayer(ALayerIndex);
  Config := FWeights.Config;
  Metal := FWeights.Metal;
  Hidden := UInt32(Config.HiddenSize);
  Inter := UInt32(Config.DecisionIntermediateSize);

  EncodeLayerNorm(ACmd, FHiddenBuffer, Layer.AttentionNorm,
    Layer.AttentionNormBias, FNormedBuffer, ASeqLen, Hidden, True);

  Metal.EncodeLinearF16OrQ8(ACmd, FNormedBuffer, Layer.AttentionQKV.Buffer,
    Layer.AttentionQKV.IsQ8, FWeightScratchF16, FQKVBuffer, ASeqLen, Hidden,
    3 * Hidden);

  EncodeSplitQKVAndAttention(ACmd, Layer.AttentionQKVBias, True, False, 1.0, 0,
    ASeqLen);

  Metal.EncodeLinearF16OrQ8(ACmd, FAttnOutBuffer, Layer.AttentionOutput.Buffer,
    Layer.AttentionOutput.IsQ8, FWeightScratchF16, FProjBuffer, ASeqLen, Hidden,
    Hidden);
  EncodeBiasResidualReLU(ACmd, FHiddenBuffer, FProjBuffer,
    Layer.AttentionOutputBias, ASeqLen, Hidden, 2, 0);

  EncodeLayerNorm(ACmd, FHiddenBuffer, Layer.FFNNorm, Layer.FFNNormBias,
    FNormedBuffer, ASeqLen, Hidden, True);
  Metal.EncodeLinearF16OrQ8(ACmd, FNormedBuffer, Layer.FFNUp.Buffer,
    Layer.FFNUp.IsQ8, FWeightScratchF16, FFFNUpBuffer, ASeqLen, Hidden, Inter);
  EncodeBiasResidualReLU(ACmd, FFFNUpBuffer, nil, Layer.FFNUpBias, ASeqLen,
    Inter, 3, 1);
  Metal.EncodeLinearF16OrQ8(ACmd, FFFNUpBuffer, Layer.FFNDown.Buffer,
    Layer.FFNDown.IsQ8, FWeightScratchF16, FProjBuffer, ASeqLen, Inter, Hidden);
  EncodeBiasResidualReLU(ACmd, FHiddenBuffer, FProjBuffer, Layer.FFNDownBias,
    ASeqLen, Hidden, 2, 0);
end;

function TLayaMetalWorkspace.RunForward(
  const AEncoded: TLayaEncodedQuestion): TDoubleArray;
var
  SeqLen: Integer;
  Hidden: Integer;
  Pool: Pointer;
  Cmd: TTaktMetalCommandBuffer;
  LayerIndex: Integer;
  TokenPtr: PInt32;
  HiddenHalfPtr: PUInt16;
  MarkerHidden: TSingleArray;
  MarkerIndex: Integer;
  MarkerPos: Integer;
  Col: Integer;
begin
  SeqLen := Length(AEncoded.Tokens);
  Hidden := FWeights.Config.HiddenSize;
  if SeqLen = 0 then
    raise Exception.Create('Cannot run Metal forward pass on empty sequence');

  EnsureCapacity(SeqLen);
  TokenPtr := PInt32(FWeights.Metal.BufferContents(FTokenIdsBuffer));
  Move(AEncoded.Tokens[0], TokenPtr^, SeqLen * SizeOf(Int32));

  Pool := FWeights.Metal.BeginAutoreleasePool;
  try
    Cmd := FWeights.Metal.BeginCommandBuffer;

    EncodeEmbedAndNorm(Cmd, UInt32(SeqLen));
    for LayerIndex := 0 to FWeights.Config.EncoderLayerCount - 1 do
      EncodeEncoderLayer(Cmd, LayerIndex, UInt32(SeqLen));

    EncodeLayerNorm(Cmd, FHiddenBuffer, FWeights.OutputNorm, nil, FHiddenBuffer,
      UInt32(SeqLen), UInt32(Hidden), False);
    EncodeBiasResidualReLU(Cmd, FHiddenBuffer, nil,
      FWeights.TokenTypeBuffer(AEncoded.QuestionTypeIndex), UInt32(SeqLen),
      UInt32(Hidden), 3, 0);

    for LayerIndex := 0 to FWeights.Config.DecisionLayerCount - 1 do
      EncodeDecisionLayer(Cmd, LayerIndex, UInt32(SeqLen));

    FWeights.Metal.CommitAndWait(Cmd);
  finally
    FWeights.Metal.EndAutoreleasePool(Pool);
  end;

  HiddenHalfPtr := PUInt16(FWeights.Metal.BufferContents(FHiddenBuffer));
  SetLength(MarkerHidden, Length(AEncoded.MarkerPositions) * Hidden);
  for MarkerIndex := 0 to High(AEncoded.MarkerPositions) do
  begin
    MarkerPos := AEncoded.MarkerPositions[MarkerIndex];
    for Col := 0 to Hidden - 1 do
      MarkerHidden[MarkerIndex * Hidden + Col] :=
        TaktHalfToSingle(HiddenHalfPtr[MarkerPos * Hidden + Col]);
  end;

  Result := TaktScoreLayaMarkersCPU(FWeights.Scorer, MarkerHidden,
    Length(AEncoded.MarkerPositions), Hidden, FWeights.Config.LayerNormEpsilon);
end;

end.
