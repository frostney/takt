program Takt.CPU.Math.Test;

{$I Takt.Shared.inc}

uses
  Math,
  SysUtils,

  Takt.CPU.Math,
  TestingPascalLibrary;

type
  TCPUMathSuite = class(TTestSuite)
  public
    procedure SetupTests; override;
    procedure TestMatMulAndBias;
    procedure TestLayerNorm;
    procedure TestGeGLU;
    procedure TestRoPEPreservesNorm;
    procedure TestAttentionGlobalAndSlidingWindow;
  end;

procedure TCPUMathSuite.TestMatMulAndBias;
var
  Input: array[0..3] of Single;
  Weight: array[0..5] of Single;
  Bias: array[0..2] of Single;
  Output: array[0..5] of Single;
begin
  // Input: 2x2 [[1, 2], [3, 4]]
  Input[0] := 1; Input[1] := 2;
  Input[2] := 3; Input[3] := 4;
  // Weight: 3x2 [[1, 0], [0, 1], [1, 1]]
  Weight[0] := 1; Weight[1] := 0;
  Weight[2] := 0; Weight[3] := 1;
  Weight[4] := 1; Weight[5] := 1;
  Bias[0] := 0.5; Bias[1] := -0.5; Bias[2] := 1.0;

  TaktCPUMatMul(@Input[0], @Weight[0], @Output[0], 2, 2, 3);
  TaktCPUAddBias(@Output[0], @Bias[0], 2, 3);

  Expect<Boolean>(Abs(Output[0] - 1.5) < 1e-5).ToBe(True);
  Expect<Boolean>(Abs(Output[1] - 1.5) < 1e-5).ToBe(True);
  Expect<Boolean>(Abs(Output[2] - 4.0) < 1e-5).ToBe(True);
  Expect<Boolean>(Abs(Output[3] - 3.5) < 1e-5).ToBe(True);
  Expect<Boolean>(Abs(Output[4] - 3.5) < 1e-5).ToBe(True);
  Expect<Boolean>(Abs(Output[5] - 8.0) < 1e-5).ToBe(True);
end;

procedure TCPUMathSuite.TestLayerNorm;
var
  Input: array[0..3] of Single;
  Weight: array[0..3] of Single;
  Output: array[0..3] of Single;
begin
  Input[0] := 1; Input[1] := 2; Input[2] := 3; Input[3] := 4;
  Weight[0] := 1; Weight[1] := 1; Weight[2] := 1; Weight[3] := 1;
  TaktCPULayerNorm(@Input[0], @Weight[0], nil, @Output[0], 1, 4, 1e-5);
  Expect<Boolean>(Abs(Output[0] + Output[3]) < 1e-5).ToBe(True);
  Expect<Boolean>(Abs(Output[1] + Output[2]) < 1e-5).ToBe(True);
  Expect<Boolean>(Abs(Output[3] - 1.341635) < 1e-4).ToBe(True);
end;

procedure TCPUMathSuite.TestGeGLU;
var
  Input: array[0..3] of Single;
  Output: array[0..1] of Single;
begin
  // Row 0: inp=[0, 1], gate=[5, 2] -> [0, GELU(1)*2]
  Input[0] := 0.0; Input[1] := 1.0;
  Input[2] := 5.0; Input[3] := 2.0;
  TaktCPUGeGLU(@Input[0], @Output[0], 1, 2);
  Expect<Boolean>(Abs(Output[0]) < 1e-6).ToBe(True);
  Expect<Boolean>(Abs(Output[1] - (0.8413447 * 2.0)) < 1e-4).ToBe(True);
end;

procedure TCPUMathSuite.TestRoPEPreservesNorm;
var
  Data: array[0..7] of Single;
  NormBefore: Double;
  NormAfter: Double;
begin
  // 2 positions, 1 head, head_dim = 4
  Data[0] := 1.0; Data[1] := 2.0; Data[2] := 3.0; Data[3] := 4.0;
  Data[4] := 0.5; Data[5] := -1.5; Data[6] := 2.0; Data[7] := 0.25;
  NormBefore := Sqr(Data[4]) + Sqr(Data[5]) + Sqr(Data[6]) + Sqr(Data[7]);
  TaktCPUApplyRoPE(@Data[0], 2, 1, 4, 10000.0);
  // Position 0 must remain unchanged
  Expect<Boolean>(Abs(Data[0] - 1.0) < 1e-6).ToBe(True);
  Expect<Boolean>(Abs(Data[3] - 4.0) < 1e-6).ToBe(True);
  // Position 1 rotation preserves Euclidean norm
  NormAfter := Sqr(Data[4]) + Sqr(Data[5]) + Sqr(Data[6]) + Sqr(Data[7]);
  Expect<Boolean>(Abs(NormBefore - NormAfter) < 1e-5).ToBe(True);
end;

procedure TCPUMathSuite.TestAttentionGlobalAndSlidingWindow;
var
  Query: array[0..5] of Single;
  Key: array[0..5] of Single;
  Value: array[0..5] of Single;
  GlobalOut: array[0..5] of Single;
  WindowOut: array[0..5] of Single;
begin
  // 3 tokens, 1 head, head_dim = 2
  // Token 0 strongly matches Token 2 in global attention,
  // but a window of half-width 1 forbids Token 0 from seeing Token 2.
  Query[0] := 10; Query[1] := 0;
  Query[2] := 0;  Query[3] := 1;
  Query[4] := 10; Query[5] := 0;

  Key[0] := -10; Key[1] := 0;
  Key[2] := -10; Key[3] := 0;
  Key[4] := 10;  Key[5] := 0;

  Value[0] := 1; Value[1] := 0;
  Value[2] := 2; Value[3] := 0;
  Value[4] := 9; Value[5] := 0;

  TaktCPUAttention(@Query[0], @Key[0], @Value[0], @GlobalOut[0], 3, 1, 2, 0);
  TaktCPUAttention(@Query[0], @Key[0], @Value[0], @WindowOut[0], 3, 1, 2, 1);

  Expect<Boolean>(Abs(GlobalOut[0] - 9.0) < 1e-3).ToBe(True);
  Expect<Boolean>(Abs(WindowOut[0] - 1.5) < 1e-3).ToBe(True);
end;

procedure TCPUMathSuite.SetupTests;
begin
  Test('matmul and bias', TestMatMulAndBias);
  Test('layer norm', TestLayerNorm);
  Test('GeGLU activation', TestGeGLU);
  Test('RoPE preserves vector norm', TestRoPEPreservesNorm);
  Test('attention respects global and sliding window masks',
    TestAttentionGlobalAndSlidingWindow);
end;

begin
  TestRunnerProgram.AddSuite(
    TCPUMathSuite.Create('Takt.CPU.Math: reference tensor ops'));
  TestRunnerProgram.Run;
end.
