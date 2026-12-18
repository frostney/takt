unit Takt.Laya.CPU;

{$I Takt.Shared.inc}

interface

uses
  Takt.CPU.Math,
  Takt.Engine,
  Takt.GGUF,
  Takt.Laya.Prompt,
  Takt.Laya.Weights;

function TaktScoreLayaMarkersCPU(const AScorer: TLayaScorerWeights;
  const AMarkerHidden: TSingleArray; const AMarkerCount, AHiddenSize: Integer;
  const AEpsilon: Single): TDoubleArray;

function TaktRunLayaCPUForward(const AWeights: TLayaCPUWeights;
  const AEncoded: TLayaEncodedQuestion): TDoubleArray;

implementation

uses
  SysUtils;

procedure AddVectorInPlace(const ATarget, ASource: PSingle;
  const ACount: Integer);
var
  I: Integer;
begin
  for I := 0 to ACount - 1 do
    ATarget[I] := ATarget[I] + ASource[I];
end;

procedure ApplyReLUInPlace(const AData: PSingle; const ACount: Integer);
var
  I: Integer;
begin
  for I := 0 to ACount - 1 do
    if AData[I] < 0.0 then
      AData[I] := 0.0;
end;

procedure SplitFusedQKV(const AQKV: TSingleArray; const ASequenceLength,
  AHiddenSize: Integer; var AQuery, AKey, AValue: TSingleArray);
var
  TokenIndex: Integer;
  QKVOffset: Integer;
  RowOffset: Integer;
begin
  SetLength(AQuery, ASequenceLength * AHiddenSize);
  SetLength(AKey, ASequenceLength * AHiddenSize);
  SetLength(AValue, ASequenceLength * AHiddenSize);
  for TokenIndex := 0 to ASequenceLength - 1 do
  begin
    QKVOffset := TokenIndex * (3 * AHiddenSize);
    RowOffset := TokenIndex * AHiddenSize;
    Move(AQKV[QKVOffset], AQuery[RowOffset], AHiddenSize * SizeOf(Single));
    Move(AQKV[QKVOffset + AHiddenSize], AKey[RowOffset],
      AHiddenSize * SizeOf(Single));
    Move(AQKV[QKVOffset + 2 * AHiddenSize], AValue[RowOffset],
      AHiddenSize * SizeOf(Single));
  end;
end;

procedure RunEncoderLayer(const AWeights: TLayaCPUWeights;
  const ALayerIndex, ASequenceLength: Integer; var AHidden: TSingleArray);
var
  Config: TLayaConfig;
  Layer: TLayaEncoderLayerCPU;
  HiddenSize: Integer;
  InterSize: Integer;
  Normed: TSingleArray;
  QKV: TSingleArray;
  Query: TSingleArray;
  Key: TSingleArray;
  Value: TSingleArray;
  AttentionOut: TSingleArray;
  Projected: TSingleArray;
  FFNUp: TSingleArray;
  FFNGated: TSingleArray;
  FFNDown: TSingleArray;
  IsLocal: Boolean;
  RoPETheta: Double;
  WindowHalfWidth: Integer;
begin
  Config := AWeights.Config;
  Layer := AWeights.EncoderLayers[ALayerIndex];
  HiddenSize := Config.HiddenSize;
  InterSize := Config.EncoderIntermediateSize;

  SetLength(Normed, ASequenceLength * HiddenSize);
  if Layer.HasAttentionNorm then
    TaktCPULayerNorm(@AHidden[0], @Layer.AttentionNormWeight[0], nil,
      @Normed[0], ASequenceLength, HiddenSize, Config.LayerNormEpsilon)
  else
    Move(AHidden[0], Normed[0], Length(AHidden) * SizeOf(Single));

  SetLength(QKV, ASequenceLength * 3 * HiddenSize);
  TaktCPUMatMul(@Normed[0], @Layer.AttentionQKVWeight[0], @QKV[0],
    ASequenceLength, HiddenSize, 3 * HiddenSize);
  SplitFusedQKV(QKV, ASequenceLength, HiddenSize, Query, Key, Value);

  IsLocal := TaktLayaIsLocalLayer(Config, ALayerIndex);
  if IsLocal then
  begin
    RoPETheta := Config.LocalRoPETheta;
    WindowHalfWidth := Config.SlidingWindow div 2;
  end
  else
  begin
    RoPETheta := Config.GlobalRoPETheta;
    WindowHalfWidth := 0;
  end;

  TaktCPUApplyRoPE(@Query[0], ASequenceLength, Config.HeadCount,
    Config.HeadDimension, RoPETheta);
  TaktCPUApplyRoPE(@Key[0], ASequenceLength, Config.HeadCount,
    Config.HeadDimension, RoPETheta);

  SetLength(AttentionOut, ASequenceLength * HiddenSize);
  TaktCPUAttention(@Query[0], @Key[0], @Value[0], @AttentionOut[0],
    ASequenceLength, Config.HeadCount, Config.HeadDimension, WindowHalfWidth);

  SetLength(Projected, ASequenceLength * HiddenSize);
  TaktCPUMatMul(@AttentionOut[0], @Layer.AttentionOutputWeight[0],
    @Projected[0], ASequenceLength, HiddenSize, HiddenSize);
  AddVectorInPlace(@AHidden[0], @Projected[0], Length(AHidden));

  TaktCPULayerNorm(@AHidden[0], @Layer.FFNNormWeight[0], nil, @Normed[0],
    ASequenceLength, HiddenSize, Config.LayerNormEpsilon);

  SetLength(FFNUp, ASequenceLength * 2 * InterSize);
  TaktCPUMatMul(@Normed[0], @Layer.FFNUpWeight[0], @FFNUp[0], ASequenceLength,
    HiddenSize, 2 * InterSize);

  SetLength(FFNGated, ASequenceLength * InterSize);
  TaktCPUGeGLU(@FFNUp[0], @FFNGated[0], ASequenceLength, InterSize);

  SetLength(FFNDown, ASequenceLength * HiddenSize);
  TaktCPUMatMul(@FFNGated[0], @Layer.FFNDownWeight[0], @FFNDown[0],
    ASequenceLength, InterSize, HiddenSize);
  AddVectorInPlace(@AHidden[0], @FFNDown[0], Length(AHidden));
end;

procedure RunDecisionLayer(const AWeights: TLayaCPUWeights;
  const ALayerIndex, ASequenceLength: Integer; var AHidden: TSingleArray);
var
  Config: TLayaConfig;
  Layer: TLayaDecisionLayerCPU;
  HiddenSize: Integer;
  InterSize: Integer;
  Normed: TSingleArray;
  QKV: TSingleArray;
  Query: TSingleArray;
  Key: TSingleArray;
  Value: TSingleArray;
  AttentionOut: TSingleArray;
  Projected: TSingleArray;
  FFNUp: TSingleArray;
  FFNDown: TSingleArray;
begin
  Config := AWeights.Config;
  Layer := AWeights.DecisionLayers[ALayerIndex];
  HiddenSize := Config.HiddenSize;
  InterSize := Config.DecisionIntermediateSize;

  SetLength(Normed, ASequenceLength * HiddenSize);
  TaktCPULayerNorm(@AHidden[0], @Layer.AttentionNormWeight[0],
    @Layer.AttentionNormBias[0], @Normed[0], ASequenceLength, HiddenSize,
    Config.LayerNormEpsilon);

  SetLength(QKV, ASequenceLength * 3 * HiddenSize);
  TaktCPUMatMul(@Normed[0], @Layer.AttentionQKVWeight[0], @QKV[0],
    ASequenceLength, HiddenSize, 3 * HiddenSize);
  TaktCPUAddBias(@QKV[0], @Layer.AttentionQKVBias[0], ASequenceLength,
    3 * HiddenSize);
  SplitFusedQKV(QKV, ASequenceLength, HiddenSize, Query, Key, Value);

  // Decision head blocks use full bidirectional attention with NO RoPE.
  SetLength(AttentionOut, ASequenceLength * HiddenSize);
  TaktCPUAttention(@Query[0], @Key[0], @Value[0], @AttentionOut[0],
    ASequenceLength, Config.HeadCount, Config.HeadDimension, 0);

  SetLength(Projected, ASequenceLength * HiddenSize);
  TaktCPUMatMul(@AttentionOut[0], @Layer.AttentionOutputWeight[0],
    @Projected[0], ASequenceLength, HiddenSize, HiddenSize);
  TaktCPUAddBias(@Projected[0], @Layer.AttentionOutputBias[0], ASequenceLength,
    HiddenSize);
  AddVectorInPlace(@AHidden[0], @Projected[0], Length(AHidden));

  TaktCPULayerNorm(@AHidden[0], @Layer.FFNNormWeight[0],
    @Layer.FFNNormBias[0], @Normed[0], ASequenceLength, HiddenSize,
    Config.LayerNormEpsilon);

  SetLength(FFNUp, ASequenceLength * InterSize);
  TaktCPUMatMul(@Normed[0], @Layer.FFNUpWeight[0], @FFNUp[0], ASequenceLength,
    HiddenSize, InterSize);
  TaktCPUAddBias(@FFNUp[0], @Layer.FFNUpBias[0], ASequenceLength, InterSize);
  ApplyReLUInPlace(@FFNUp[0], Length(FFNUp));

  SetLength(FFNDown, ASequenceLength * HiddenSize);
  TaktCPUMatMul(@FFNUp[0], @Layer.FFNDownWeight[0], @FFNDown[0],
    ASequenceLength, InterSize, HiddenSize);
  TaktCPUAddBias(@FFNDown[0], @Layer.FFNDownBias[0], ASequenceLength,
    HiddenSize);
  AddVectorInPlace(@AHidden[0], @FFNDown[0], Length(AHidden));
end;

function TaktScoreLayaMarkersCPU(const AScorer: TLayaScorerWeights;
  const AMarkerHidden: TSingleArray; const AMarkerCount, AHiddenSize: Integer;
  const AEpsilon: Single): TDoubleArray;
var
  Normed: TSingleArray;
  HiddenOut: TSingleArray;
  LogitsSingle: TSingleArray;
  I: Integer;
begin
  SetLength(Result, AMarkerCount);
  if AMarkerCount = 0 then
    Exit;

  SetLength(Normed, AMarkerCount * AHiddenSize);
  TaktCPULayerNorm(@AMarkerHidden[0], @AScorer.NormWeight[0],
    @AScorer.NormBias[0], @Normed[0], AMarkerCount, AHiddenSize, AEpsilon);

  SetLength(HiddenOut, AMarkerCount * AHiddenSize);
  TaktCPUMatMul(@Normed[0], @AScorer.HiddenWeight[0], @HiddenOut[0],
    AMarkerCount, AHiddenSize, AHiddenSize);
  TaktCPUAddBias(@HiddenOut[0], @AScorer.HiddenBias[0], AMarkerCount,
    AHiddenSize);
  for I := 0 to High(HiddenOut) do
    HiddenOut[I] := TaktCPUGELUPrecise(HiddenOut[I]);

  SetLength(LogitsSingle, AMarkerCount);
  TaktCPUMatMul(@HiddenOut[0], @AScorer.OutputWeight[0], @LogitsSingle[0],
    AMarkerCount, AHiddenSize, 1);
  TaktCPUAddBias(@LogitsSingle[0], @AScorer.OutputBias[0], AMarkerCount, 1);

  for I := 0 to AMarkerCount - 1 do
    Result[I] := Double(LogitsSingle[I]);
end;

function TaktRunLayaCPUForward(const AWeights: TLayaCPUWeights;
  const AEncoded: TLayaEncodedQuestion): TDoubleArray;
var
  Config: TLayaConfig;
  SequenceLength: Integer;
  HiddenSize: Integer;
  Hidden: TSingleArray;
  Normed: TSingleArray;
  MarkerHidden: TSingleArray;
  TokenIndex: Integer;
  TokenId: Int32;
  LayerIndex: Integer;
  TypeOffset: Integer;
  MarkerIndex: Integer;
  MarkerPos: Integer;
begin
  Config := AWeights.Config;
  SequenceLength := Length(AEncoded.Tokens);
  HiddenSize := Config.HiddenSize;
  if SequenceLength = 0 then
    raise Exception.Create('Cannot run Laya forward pass on empty sequence');

  SetLength(Hidden, SequenceLength * HiddenSize);
  for TokenIndex := 0 to SequenceLength - 1 do
  begin
    TokenId := AEncoded.Tokens[TokenIndex];
    if (TokenId < 0) or (TokenId >= Config.VocabSize) then
      raise Exception.CreateFmt('Token id %d out of vocab range', [TokenId]);
    Move(AWeights.TokenEmbedding[TokenId * HiddenSize],
      Hidden[TokenIndex * HiddenSize], HiddenSize * SizeOf(Single));
  end;

  SetLength(Normed, Length(Hidden));
  TaktCPULayerNorm(@Hidden[0], @AWeights.TokenEmbeddingNorm[0], nil, @Normed[0],
    SequenceLength, HiddenSize, Config.LayerNormEpsilon);
  Hidden := Normed;

  for LayerIndex := 0 to Config.EncoderLayerCount - 1 do
    RunEncoderLayer(AWeights, LayerIndex, SequenceLength, Hidden);

  SetLength(Normed, Length(Hidden));
  TaktCPULayerNorm(@Hidden[0], @AWeights.OutputNorm[0], nil, @Normed[0],
    SequenceLength, HiddenSize, Config.LayerNormEpsilon);
  Hidden := Normed;

  // Add learned question-type embedding (0=choice, 1=score, 2=noul).
  TypeOffset := AEncoded.QuestionTypeIndex * HiddenSize;
  for TokenIndex := 0 to SequenceLength - 1 do
    AddVectorInPlace(@Hidden[TokenIndex * HiddenSize],
      @AWeights.TokenTypeEmbedding[TypeOffset], HiddenSize);

  for LayerIndex := 0 to Config.DecisionLayerCount - 1 do
    RunDecisionLayer(AWeights, LayerIndex, SequenceLength, Hidden);

  SetLength(MarkerHidden, Length(AEncoded.MarkerPositions) * HiddenSize);
  for MarkerIndex := 0 to High(AEncoded.MarkerPositions) do
  begin
    MarkerPos := AEncoded.MarkerPositions[MarkerIndex];
    if (MarkerPos < 0) or (MarkerPos >= SequenceLength) then
      raise Exception.Create('Marker position out of sequence bounds');
    Move(Hidden[MarkerPos * HiddenSize],
      MarkerHidden[MarkerIndex * HiddenSize], HiddenSize * SizeOf(Single));
  end;

  Result := TaktScoreLayaMarkersCPU(AWeights.Scorer, MarkerHidden,
    Length(AEncoded.MarkerPositions), HiddenSize, Config.LayerNormEpsilon);
end;

end.
