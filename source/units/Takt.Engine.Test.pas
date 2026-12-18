program Takt.Engine.Test;

{$I Takt.Shared.inc}

uses
  Math,
  SysUtils,

  Takt.Engine,
  TestingPascalLibrary;

type
  TEngineMathSuite = class(TTestSuite)
  public
    procedure SetupTests; override;
    procedure TestQuestionKindRoundTrip;
    procedure TestValidationRejectsInvalidQuestions;
    procedure TestSoftmaxCalibrationAndClamping;
    procedure TestEntropyConfidenceBounds;
    procedure TestBuildAnswerChoiceScoreNoul;
  end;

procedure TEngineMathSuite.TestQuestionKindRoundTrip;
var
  Kind: TTaktQuestionKind;
begin
  Expect<string>(string(TaktQuestionKindToString(tqkChoice))).ToBe('choice');
  Expect<string>(string(TaktQuestionKindToString(tqkScore))).ToBe('score');
  Expect<string>(string(TaktQuestionKindToString(tqkNoul))).ToBe('noul');

  Expect<Boolean>(TryParseTaktQuestionKind('choice', Kind)).ToBe(True);
  Expect<Integer>(Ord(Kind)).ToBe(Ord(tqkChoice));
  Expect<Boolean>(TryParseTaktQuestionKind('SCORE', Kind)).ToBe(True);
  Expect<Integer>(Ord(Kind)).ToBe(Ord(tqkScore));
  Expect<Boolean>(TryParseTaktQuestionKind('bool', Kind)).ToBe(True);
  Expect<Integer>(Ord(Kind)).ToBe(Ord(tqkNoul));
  Expect<Boolean>(TryParseTaktQuestionKind('noul', Kind)).ToBe(True);
  Expect<Integer>(Ord(Kind)).ToBe(Ord(tqkNoul));
  Expect<Boolean>(TryParseTaktQuestionKind('invalid', Kind)).ToBe(False);
end;

procedure TEngineMathSuite.TestValidationRejectsInvalidQuestions;
var
  EmptyList: TTaktQuestionArray;
  Questions: TTaktQuestionArray;
  ErrorMessage: UTF8String;
begin
  SetLength(EmptyList, 0);
  Expect<Boolean>(TaktValidateQuestions(EmptyList, ErrorMessage)).ToBe(False);

  SetLength(Questions, 1);
  Questions[0] := TaktCreateChoiceQuestion('q1', 'Pick one',
    [TaktCreateOption('only_one', 'single')]);
  Expect<Boolean>(TaktValidateQuestions(Questions, ErrorMessage)).ToBe(False);

  Questions[0] := TaktCreateChoiceQuestion('q1', 'Pick one',
    [TaktCreateOption('dup', 'a'), TaktCreateOption('dup', 'b')]);
  Expect<Boolean>(TaktValidateQuestions(Questions, ErrorMessage)).ToBe(False);

  SetLength(Questions, 2);
  Questions[0] := TaktCreateNoulQuestion('same', 'Check');
  Questions[1] := TaktCreateNoulQuestion('same', 'Check again');
  Expect<Boolean>(TaktValidateQuestions(Questions, ErrorMessage)).ToBe(False);

  Questions[1].Id := 'other';
  Expect<Boolean>(TaktValidateQuestions(Questions, ErrorMessage)).ToBe(True);
end;

procedure TEngineMathSuite.TestSoftmaxCalibrationAndClamping;
var
  ProbsDefault: TDoubleArray;
  ProbsSharp: TDoubleArray;
begin
  Expect<Boolean>(Abs(TaktClampTemperature(0.1) - 0.5) < 1e-9).ToBe(True);
  Expect<Boolean>(Abs(TaktClampTemperature(99.0) - 5.0) < 1e-9).ToBe(True);
  Expect<Boolean>(Abs(TaktClampTemperature(NaN) - 1.0) < 1e-9).ToBe(True);

  ProbsDefault := TaktCalibrateSoftmax([2.0, 0.0], 1.0);
  Expect<Integer>(Length(ProbsDefault)).ToBe(2);
  Expect<Boolean>(Abs((ProbsDefault[0] + ProbsDefault[1]) - 1.0) < 1e-9)
    .ToBe(True);
  Expect<Boolean>(Abs(ProbsDefault[0] - (1.0 / (1.0 + Exp(-2.0)))) < 1e-9)
    .ToBe(True);

  ProbsSharp := TaktCalibrateSoftmax([2.0, 0.0], 0.5);
  Expect<Boolean>(ProbsSharp[0] > ProbsDefault[0]).ToBe(True);
end;

procedure TEngineMathSuite.TestEntropyConfidenceBounds;
var
  UniformConf: Double;
  CertainConf: Double;
begin
  UniformConf := TaktComputeEntropyConfidence([0.25, 0.25, 0.25, 0.25]);
  CertainConf := TaktComputeEntropyConfidence([1.0, 0.0, 0.0, 0.0]);
  Expect<Boolean>(Abs(UniformConf) < 1e-9).ToBe(True);
  Expect<Boolean>(Abs(CertainConf - 1.0) < 1e-6).ToBe(True);
end;

procedure TEngineMathSuite.TestBuildAnswerChoiceScoreNoul;
var
  ChoiceQ: TTaktQuestion;
  ScoreQ: TTaktQuestion;
  NoulQ: TTaktQuestion;
  ChoiceAns: TTaktAnswer;
  ScoreAns: TTaktAnswer;
  NoulAns: TTaktAnswer;
begin
  ChoiceQ := TaktCreateChoiceQuestion('bucket', 'Choose folder', [
    TaktCreateOption('finance', 'Invoices and receipts'),
    TaktCreateOption('medical', 'Clinical scans and records')
  ]);
  ChoiceAns := TaktBuildAnswer(ChoiceQ, [0.5, 3.0], 1.0, 0.91);
  Expect<string>(string(ChoiceAns.ChoiceKey)).ToBe('medical');
  Expect<Boolean>(Abs(ChoiceAns.ActProbability - 0.91) < 1e-9).ToBe(True);
  Expect<Boolean>(ChoiceAns.Confidence > 0.5).ToBe(True);

  ScoreQ := TaktCreateScoreQuestion('urgency', 'Rate urgency', [
    'low', 'medium', 'high'
  ]);
  ScoreAns := TaktBuildAnswer(ScoreQ, [-10.0, -10.0, 10.0], 1.0, 0.85);
  Expect<Boolean>(Abs(ScoreAns.ScoreValue - 2.0) < 1e-4).ToBe(True);

  NoulQ := TaktCreateNoulQuestion('sensitive', 'Contains personal data');
  NoulAns := TaktBuildAnswer(NoulQ, [0.0, 2.0], 1.0, 0.77);
  Expect<Boolean>(NoulAns.NoulValue).ToBe(True);
  Expect<Boolean>(NoulAns.NoulProbability > 0.85).ToBe(True);
end;

procedure TEngineMathSuite.SetupTests;
begin
  Test('question kind round-trip', TestQuestionKindRoundTrip);
  Test('validation rejects invalid questions',
    TestValidationRejectsInvalidQuestions);
  Test('softmax calibration and temperature clamping',
    TestSoftmaxCalibrationAndClamping);
  Test('entropy confidence bounds', TestEntropyConfidenceBounds);
  Test('build answers for choice, score, and noul',
    TestBuildAnswerChoiceScoreNoul);
end;

begin
  TestRunnerProgram.AddSuite(
    TEngineMathSuite.Create('Takt.Engine: contract and calibration'));
  TestRunnerProgram.Run;
end.
