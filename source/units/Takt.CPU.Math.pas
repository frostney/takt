unit Takt.CPU.Math;

{$I Takt.Shared.inc}

interface

type
  TSingleArray = array of Single;

procedure TaktCPUMatMul(const AInput, AWeight: PSingle; const AOutput: PSingle;
  const ARows, AInnerDim, AOutCols: Integer);
procedure TaktCPUAddBias(const AData, ABias: PSingle;
  const ARows, ACols: Integer);
procedure TaktCPULayerNorm(const AInput, AWeight, ABias: PSingle;
  const AOutput: PSingle; const ARows, ACols: Integer; const AEps: Single);
function TaktCPUGELUPrecise(const AValue: Single): Single; inline;
procedure TaktCPUGeGLU(const AInput: PSingle; const AOutput: PSingle;
  const ARows, AIntermediateSize: Integer);
procedure TaktCPUApplyRoPE(const AData: PSingle;
  const ASequenceLength, ANumHeads, AHeadDim: Integer;
  const ARopeTheta: Double);
procedure TaktCPUAttention(const AQuery, AKey, AValue: PSingle;
  const AOutput: PSingle; const ASequenceLength, ANumHeads, AHeadDim: Integer;
  const AWindowHalfWidth: Integer);

implementation

uses
  Math;

const
  INV_SQRT_TWO = 0.70710678118654752440;

function ErfApprox(const AValue: Double): Double;
var
  Sign: Double;
  AbsValue: Double;
  Term: Double;
  Poly: Double;
begin
  // Abramowitz & Stegun 7.1.26 (max error 1.5e-7, well within FP32 tolerance).
  if AValue < 0.0 then
  begin
    Sign := -1.0;
    AbsValue := -AValue;
  end
  else
  begin
    Sign := 1.0;
    AbsValue := AValue;
  end;
  Term := 1.0 / (1.0 + 0.3275911 * AbsValue);
  Poly := (((((1.061405429 * Term - 1.453152027) * Term) + 1.421413741) * Term
    - 0.284496736) * Term + 0.254829592) * Term;
  Result := Sign * (1.0 - Poly * Exp(-AbsValue * AbsValue));
end;

function TaktCPUGELUPrecise(const AValue: Single): Single;
begin
  Result := Single(0.5 * Double(AValue) *
    (1.0 + ErfApprox(Double(AValue) * INV_SQRT_TWO)));
end;

procedure TaktCPUMatMul(const AInput, AWeight: PSingle; const AOutput: PSingle;
  const ARows, AInnerDim, AOutCols: Integer);
var
  I: Integer;
  J: Integer;
  K: Integer;
  InputRow: PSingle;
  WeightRow: PSingle;
  Accumulator: Double;
begin
  // Computes Output[Row, Col] = dot(Input[Row, :], Weight[Col, :]).
  for I := 0 to ARows - 1 do
  begin
    InputRow := @AInput[I * AInnerDim];
    for J := 0 to AOutCols - 1 do
    begin
      WeightRow := @AWeight[J * AInnerDim];
      Accumulator := 0.0;
      for K := 0 to AInnerDim - 1 do
        Accumulator := Accumulator + Double(InputRow[K]) * Double(WeightRow[K]);
      AOutput[I * AOutCols + J] := Single(Accumulator);
    end;
  end;
end;

procedure TaktCPUAddBias(const AData, ABias: PSingle;
  const ARows, ACols: Integer);
var
  I: Integer;
  J: Integer;
  RowOffset: Integer;
begin
  if ABias = nil then
    Exit;
  for I := 0 to ARows - 1 do
  begin
    RowOffset := I * ACols;
    for J := 0 to ACols - 1 do
      AData[RowOffset + J] := AData[RowOffset + J] + ABias[J];
  end;
end;

procedure TaktCPULayerNorm(const AInput, AWeight, ABias: PSingle;
  const AOutput: PSingle; const ARows, ACols: Integer; const AEps: Single);
var
  I: Integer;
  J: Integer;
  RowOffset: Integer;
  Mean: Double;
  Variance: Double;
  Delta: Double;
  InvStd: Double;
  Normalized: Double;
begin
  for I := 0 to ARows - 1 do
  begin
    RowOffset := I * ACols;
    Mean := 0.0;
    for J := 0 to ACols - 1 do
      Mean := Mean + Double(AInput[RowOffset + J]);
    Mean := Mean / ACols;

    Variance := 0.0;
    for J := 0 to ACols - 1 do
    begin
      Delta := Double(AInput[RowOffset + J]) - Mean;
      Variance := Variance + Delta * Delta;
    end;
    InvStd := 1.0 / Sqrt((Variance / ACols) + Double(AEps));

    for J := 0 to ACols - 1 do
    begin
      Normalized := (Double(AInput[RowOffset + J]) - Mean) * InvStd;
      if AWeight <> nil then
        Normalized := Normalized * Double(AWeight[J]);
      if ABias <> nil then
        Normalized := Normalized + Double(ABias[J]);
      AOutput[RowOffset + J] := Single(Normalized);
    end;
  end;
end;

procedure TaktCPUGeGLU(const AInput: PSingle; const AOutput: PSingle;
  const ARows, AIntermediateSize: Integer);
var
  I: Integer;
  J: Integer;
  InputOffset: Integer;
  OutputOffset: Integer;
  ValuePart: Single;
  GatePart: Single;
begin
  for I := 0 to ARows - 1 do
  begin
    InputOffset := I * (AIntermediateSize * 2);
    OutputOffset := I * AIntermediateSize;
    for J := 0 to AIntermediateSize - 1 do
    begin
      ValuePart := AInput[InputOffset + J];
      GatePart := AInput[InputOffset + AIntermediateSize + J];
      AOutput[OutputOffset + J] := TaktCPUGELUPrecise(ValuePart) * GatePart;
    end;
  end;
end;

procedure TaktCPUApplyRoPE(const AData: PSingle;
  const ASequenceLength, ANumHeads, AHeadDim: Integer;
  const ARopeTheta: Double);
var
  HalfDim: Integer;
  Position: Integer;
  Head: Integer;
  I: Integer;
  BaseOffset: Integer;
  Angle: Double;
  CosAngle: Double;
  SinAngle: Double;
  FirstValue: Double;
  SecondValue: Double;
begin
  HalfDim := AHeadDim div 2;
  for Position := 0 to ASequenceLength - 1 do
    for Head := 0 to ANumHeads - 1 do
    begin
      BaseOffset := ((Position * ANumHeads) + Head) * AHeadDim;
      for I := 0 to HalfDim - 1 do
      begin
        Angle := Position / Power(ARopeTheta, (2.0 * I) / AHeadDim);
        CosAngle := Cos(Angle);
        SinAngle := Sin(Angle);
        FirstValue := Double(AData[BaseOffset + I]);
        SecondValue := Double(AData[BaseOffset + HalfDim + I]);
        AData[BaseOffset + I] :=
          Single(FirstValue * CosAngle - SecondValue * SinAngle);
        AData[BaseOffset + HalfDim + I] :=
          Single(FirstValue * SinAngle + SecondValue * CosAngle);
      end;
    end;
end;

procedure TaktCPUAttention(const AQuery, AKey, AValue: PSingle;
  const AOutput: PSingle; const ASequenceLength, ANumHeads, AHeadDim: Integer;
  const AWindowHalfWidth: Integer);
var
  Scale: Double;
  Head: Integer;
  QueryIndex: Integer;
  KeyIndex: Integer;
  DimIndex: Integer;
  StartKey: Integer;
  EndKey: Integer;
  QueryOffset: Integer;
  KeyOffset: Integer;
  ValueOffset: Integer;
  Scores: array of Double;
  MaxScore: Double;
  DotSum: Double;
  WeightSum: Double;
  Weight: Double;
  OutAccum: array of Double;
begin
  Scale := 1.0 / Sqrt(AHeadDim);
  SetLength(Scores, ASequenceLength);
  SetLength(OutAccum, AHeadDim);

  for Head := 0 to ANumHeads - 1 do
    for QueryIndex := 0 to ASequenceLength - 1 do
    begin
      if AWindowHalfWidth > 0 then
      begin
        StartKey := Max(0, QueryIndex - AWindowHalfWidth);
        EndKey := Min(ASequenceLength - 1, QueryIndex + AWindowHalfWidth);
      end
      else
      begin
        StartKey := 0;
        EndKey := ASequenceLength - 1;
      end;

      QueryOffset := ((QueryIndex * ANumHeads) + Head) * AHeadDim;
      MaxScore := -1e30;
      for KeyIndex := StartKey to EndKey do
      begin
        KeyOffset := ((KeyIndex * ANumHeads) + Head) * AHeadDim;
        DotSum := 0.0;
        for DimIndex := 0 to AHeadDim - 1 do
          DotSum := DotSum + Double(AQuery[QueryOffset + DimIndex]) *
            Double(AKey[KeyOffset + DimIndex]);
        Scores[KeyIndex] := DotSum * Scale;
        if Scores[KeyIndex] > MaxScore then
          MaxScore := Scores[KeyIndex];
      end;

      WeightSum := 0.0;
      for KeyIndex := StartKey to EndKey do
      begin
        Scores[KeyIndex] := Exp(Scores[KeyIndex] - MaxScore);
        WeightSum := WeightSum + Scores[KeyIndex];
      end;

      for DimIndex := 0 to AHeadDim - 1 do
        OutAccum[DimIndex] := 0.0;

      for KeyIndex := StartKey to EndKey do
      begin
        Weight := Scores[KeyIndex] / WeightSum;
        ValueOffset := ((KeyIndex * ANumHeads) + Head) * AHeadDim;
        for DimIndex := 0 to AHeadDim - 1 do
          OutAccum[DimIndex] := OutAccum[DimIndex] +
            Weight * Double(AValue[ValueOffset + DimIndex]);
      end;

      for DimIndex := 0 to AHeadDim - 1 do
        AOutput[QueryOffset + DimIndex] := Single(OutAccum[DimIndex]);
    end;
end;

end.
