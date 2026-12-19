program Takt.Goccia.Budget.Test;

{$I Takt.Shared.inc}

uses
  SysUtils,

  Takt.Engine,
  Takt.Goccia.Budget,
  Takt.Reference,
  TestingPascalLibrary;

type
  TGocciaBudgetSuite = class(TTestSuite)
  private
    function MakeCategoryQuestions: TTaktQuestionArray;
    procedure TestDefaultAndStrictPresetsAndValidation;
    procedure TestCallBudgetEnforcementAndReset;
    procedure TestPayloadAndQuestionLimitsDoNotBurnCalls;
    procedure TestBatchPolicyAndAtomicValidation;
  public
    procedure SetupTests; override;
  end;

function TGocciaBudgetSuite.MakeCategoryQuestions: TTaktQuestionArray;
begin
  SetLength(Result, 1);
  Result[0] := TaktCreateChoiceQuestion('category', 'Pick the best category.', [
    TaktCreateOption('finance', 'invoices, receipts, tax forms'),
    TaktCreateOption('personal', 'family photos, travel notes')
  ]);
end;

procedure TGocciaBudgetSuite.TestDefaultAndStrictPresetsAndValidation;
var
  DefaultLimits: TTaktGocciaLimits;
  StrictLimits: TTaktGocciaLimits;
  InvalidLimits: TTaktGocciaLimits;
  Raised: Boolean;
begin
  DefaultLimits := TTaktGocciaLimits.Default;
  Expect<Boolean>(DefaultLimits.MaxCalls > 0).ToBe(True);
  Expect<Boolean>(DefaultLimits.AllowBatch).ToBe(True);

  StrictLimits := TTaktGocciaLimits.Strict;
  Expect<Boolean>(StrictLimits.MaxCalls < DefaultLimits.MaxCalls).ToBe(True);
  Expect<Boolean>(StrictLimits.AllowBatch).ToBe(False);

  TaktValidateGocciaLimits(DefaultLimits);
  TaktValidateGocciaLimits(StrictLimits);

  InvalidLimits := DefaultLimits;
  InvalidLimits.MaxCalls := 0;
  Raised := False;
  try
    TaktValidateGocciaLimits(InvalidLimits);
  except
    on ETaktGocciaInvalidLimitsError do
      Raised := True;
  end;
  Expect<Boolean>(Raised).ToBe(True);

  InvalidLimits := DefaultLimits;
  InvalidLimits.MaxOptionsPerQuestion := 1;
  Raised := False;
  try
    TaktValidateGocciaLimits(InvalidLimits);
  except
    on ETaktGocciaInvalidLimitsError do
      Raised := True;
  end;
  Expect<Boolean>(Raised).ToBe(True);
end;

procedure TGocciaBudgetSuite.TestCallBudgetEnforcementAndReset;
var
  Model: ITaktModel;
  Inner: IDecisionEngine;
  Limits: TTaktGocciaLimits;
  Budget: TTaktGocciaBudgetedEngine;
  Engine: IDecisionEngine;
  Questions: TTaktQuestionArray;
  Decision: TTaktDecisionResult;
  Raised: Boolean;
begin
  Model := TTaktReferenceModel.Create;
  Inner := Model.CreateEngine;
  Limits := TTaktGocciaLimits.Default;
  Limits.MaxCalls := 2;

  Budget := TTaktGocciaBudgetedEngine.Create(Inner, Limits);
  Engine := Budget;
  Questions := MakeCategoryQuestions;

  Expect<Integer>(Budget.CallsUsed).ToBe(0);
  Expect<Integer>(Budget.RemainingCalls).ToBe(2);
  Expect<string>(string(Engine.ModelInfo.Name)).ToBe('takt-reference');

  Decision := Engine.Decide('invoice receipt tax total', Questions);
  Expect<Boolean>(Decision.Ok).ToBe(True);
  Expect<Integer>(Budget.CallsUsed).ToBe(1);
  Expect<Integer>(Budget.RemainingCalls).ToBe(1);

  Decision := Budget.ExecuteDecideOrRaise('family photos travel', Questions);
  Expect<Boolean>(Decision.Ok).ToBe(True);
  Expect<Integer>(Budget.CallsUsed).ToBe(2);
  Expect<Integer>(Budget.RemainingCalls).ToBe(0);

  // Non-throwing IDecisionEngine path returns Ok=False.
  Decision := Engine.Decide('third call blocked', Questions);
  Expect<Boolean>(Decision.Ok).ToBe(False);
  Expect<Boolean>(Pos('budget exhausted', string(Decision.ErrorMessage)) > 0)
    .ToBe(True);
  Expect<Integer>(Budget.CallsUsed).ToBe(2);

  // Raising host-bridge path raises ETaktGocciaBudgetError.
  Raised := False;
  try
    Budget.ExecuteDecideOrRaise('third call blocked', Questions);
  except
    on ETaktGocciaBudgetError do
      Raised := True;
  end;
  Expect<Boolean>(Raised).ToBe(True);

  // Host can reset call counter between script turns.
  Budget.ResetCallCount;
  Expect<Integer>(Budget.CallsUsed).ToBe(0);
  Expect<Integer>(Budget.RemainingCalls).ToBe(2);
  Decision := Engine.Decide('invoice receipt', Questions);
  Expect<Boolean>(Decision.Ok).ToBe(True);
  Expect<Integer>(Budget.CallsUsed).ToBe(1);
end;

procedure TGocciaBudgetSuite.TestPayloadAndQuestionLimitsDoNotBurnCalls;
var
  Model: ITaktModel;
  Limits: TTaktGocciaLimits;
  Budget: TTaktGocciaBudgetedEngine;
  Engine: IDecisionEngine;
  Questions: TTaktQuestionArray;
  Decision: TTaktDecisionResult;
begin
  Model := TTaktReferenceModel.Create;
  Limits := TTaktGocciaLimits.Default;
  Limits.MaxCalls := 3;
  Limits.MaxStateBytes := 16;
  Limits.MaxQuestions := 1;
  Limits.MaxOptionsPerQuestion := 2;
  Limits.MaxInstructionsBytes := 32;
  Limits.MaxOptionBytes := 40;

  Budget := TTaktGocciaBudgetedEngine.Create(Model.CreateEngine, Limits);
  Engine := Budget;
  Questions := MakeCategoryQuestions;

  // Oversized state rejected without burning quota.
  Decision := Engine.Decide('this state string is longer than sixteen bytes',
    Questions);
  Expect<Boolean>(Decision.Ok).ToBe(False);
  Expect<Integer>(Budget.CallsUsed).ToBe(0);

  // Too many questions rejected without burning quota.
  SetLength(Questions, 2);
  Questions[1] := TaktCreateNoulQuestion('urgent', 'Urgent?');
  Decision := Engine.Decide('invoice', Questions);
  Expect<Boolean>(Decision.Ok).ToBe(False);
  Expect<Integer>(Budget.CallsUsed).ToBe(0);

  // Too many options rejected without burning quota.
  SetLength(Questions, 1);
  Questions[0] := TaktCreateChoiceQuestion('cat', 'Pick', [
    TaktCreateOption('a', 'one'),
    TaktCreateOption('b', 'two'),
    TaktCreateOption('c', 'three')
  ]);
  Decision := Engine.Decide('invoice', Questions);
  Expect<Boolean>(Decision.Ok).ToBe(False);
  Expect<Integer>(Budget.CallsUsed).ToBe(0);

  // Oversized option bytes rejected without burning quota.
  Questions[0] := TaktCreateChoiceQuestion('cat', 'Pick', [
    TaktCreateOption('a', StringOfChar('x', 45)),
    TaktCreateOption('b', 'ok')
  ]);
  Decision := Engine.Decide('invoice', Questions);
  Expect<Boolean>(Decision.Ok).ToBe(False);
  Expect<Integer>(Budget.CallsUsed).ToBe(0);

  // Valid request still succeeds with full budget available.
  Questions := MakeCategoryQuestions;
  Decision := Engine.Decide('invoice tax', Questions);
  Expect<Boolean>(Decision.Ok).ToBe(True);
  Expect<Integer>(Budget.CallsUsed).ToBe(1);
end;

procedure TGocciaBudgetSuite.TestBatchPolicyAndAtomicValidation;
var
  Model: ITaktModel;
  Limits: TTaktGocciaLimits;
  Budget: TTaktGocciaBudgetedEngine;
  Engine: IDecisionEngine;
  Items: TTaktBatchItemArray;
  BatchResult: TTaktBatchResult;
  Questions: TTaktQuestionArray;
begin
  Model := TTaktReferenceModel.Create;
  Questions := MakeCategoryQuestions;

  // Strict preset disables batching.
  Budget := TTaktGocciaBudgetedEngine.Create(Model.CreateEngine,
    TTaktGocciaLimits.Strict);
  Engine := Budget;
  SetLength(Items, 1);
  Items[0].State := 'invoice';
  Items[0].Questions := Questions;
  BatchResult := Engine.DecideBatch(Items);
  Expect<Boolean>(BatchResult.Ok).ToBe(False);
  Expect<Integer>(Budget.CallsUsed).ToBe(0);

  // Batch enabled with MaxCalls=3, MaxBatchItems=2, MaxStateBytes=16.
  Limits := TTaktGocciaLimits.Default;
  Limits.MaxCalls := 3;
  Limits.MaxBatchItems := 2;
  Limits.MaxStateBytes := 16;
  Budget := TTaktGocciaBudgetedEngine.Create(Model.CreateEngine, Limits);
  Engine := Budget;

  // Item 1 fails validation -> entire batch rejected atomically (0 calls used).
  SetLength(Items, 2);
  Items[0].State := 'invoice';
  Items[0].Questions := Questions;
  Items[1].State := 'this second item exceeds sixteen bytes';
  Items[1].Questions := Questions;
  BatchResult := Engine.DecideBatch(Items);
  Expect<Boolean>(BatchResult.Ok).ToBe(False);
  Expect<Integer>(Budget.CallsUsed).ToBe(0);

  // Valid batch of 2 consumes 2 calls (cannot bypass MaxCalls via batching).
  Items[1].State := 'family photo';
  BatchResult := Engine.DecideBatch(Items);
  Expect<Boolean>(BatchResult.Ok).ToBe(True);
  Expect<Integer>(Length(BatchResult.Results)).ToBe(2);
  Expect<Integer>(Budget.CallsUsed).ToBe(2);
  Expect<Integer>(Budget.RemainingCalls).ToBe(1);

  // Another batch of 2 exceeds remaining 1 call -> rejected atomically.
  BatchResult := Engine.DecideBatch(Items);
  Expect<Boolean>(BatchResult.Ok).ToBe(False);
  Expect<Integer>(Budget.CallsUsed).ToBe(2);
end;

procedure TGocciaBudgetSuite.SetupTests;
begin
  Test('Default/Strict presets and limit validation',
    TestDefaultAndStrictPresetsAndValidation);
  Test('Call budget enforcement, raising bridge, and reset',
    TestCallBudgetEnforcementAndReset);
  Test('Payload and question limit rejections do not burn calls',
    TestPayloadAndQuestionLimitsDoNotBurnCalls);
  Test('Batch policy and atomic multi-item budget accounting',
    TestBatchPolicyAndAtomicValidation);
end;

begin
  TestRunnerProgram.AddSuite(TGocciaBudgetSuite.Create('Takt.Goccia.Budget'));
  TestRunnerProgram.Run;
end.
