program Takt.Goccia.Budget.Test;

{$I Takt.Shared.inc}

uses
  SysUtils,

  Takt.Engine,
  Takt.Goccia.Budget,
  Takt.Reference,
  TestingPascalLibrary;

type
  TFailingStubEngine = class(TInterfacedObject, IDecisionEngine)
  public
    function ModelInfo: TTaktModelInfo;
    function Decide(const AState: UTF8String;
      const AQuestions: TTaktQuestionArray): TTaktDecisionResult;
    function DecideBatch(const AItems: TTaktBatchItemArray): TTaktBatchResult;
  end;

  TGocciaBudgetSuite = class(TTestSuite)
  private
    function MakeCategoryQuestions: TTaktQuestionArray;
    procedure TestDefaultAndStrictPresetsAndValidation;
    procedure TestCallBudgetEnforcementAndReset;
    procedure TestPayloadAndQuestionLimitsAndExactBoundaries;
    procedure TestBatchPolicyAtomicValidationAndRaiseBridge;
    procedure TestFailedInnerEngineCallStillChargesBudget;
  public
    procedure SetupTests; override;
  end;

function TFailingStubEngine.ModelInfo: TTaktModelInfo;
begin
  Result := Default(TTaktModelInfo);
  Result.Name := 'failing-stub';
end;

function TFailingStubEngine.Decide(const AState: UTF8String;
  const AQuestions: TTaktQuestionArray): TTaktDecisionResult;
begin
  Result := TaktDecisionError('failing-stub', 'simulated backend error');
end;

function TFailingStubEngine.DecideBatch(
  const AItems: TTaktBatchItemArray): TTaktBatchResult;
begin
  Result := TaktBatchError('simulated batch backend error');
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
  Budget: TTaktGocciaBudgetedEngine;
  Raised: Boolean;
begin
  DefaultLimits := TTaktGocciaLimits.Default;
  Expect<Integer>(DefaultLimits.MaxCalls).ToBe(32);
  Expect<Integer>(DefaultLimits.MaxStateBytes).ToBe(8192);
  Expect<Integer>(DefaultLimits.MaxQuestions).ToBe(8);
  Expect<Integer>(DefaultLimits.MaxOptionsPerQuestion).ToBe(16);
  Expect<Integer>(DefaultLimits.MaxInstructionsBytes).ToBe(512);
  Expect<Integer>(DefaultLimits.MaxOptionBytes).ToBe(256);
  Expect<Integer>(DefaultLimits.MaxBatchItems).ToBe(16);
  Expect<Boolean>(DefaultLimits.AllowBatch).ToBe(True);

  StrictLimits := TTaktGocciaLimits.Strict;
  Expect<Integer>(StrictLimits.MaxCalls).ToBe(8);
  Expect<Integer>(StrictLimits.MaxStateBytes).ToBe(4096);
  Expect<Integer>(StrictLimits.MaxQuestions).ToBe(4);
  Expect<Integer>(StrictLimits.MaxOptionsPerQuestion).ToBe(8);
  Expect<Integer>(StrictLimits.MaxInstructionsBytes).ToBe(256);
  Expect<Integer>(StrictLimits.MaxOptionBytes).ToBe(128);
  Expect<Integer>(StrictLimits.MaxBatchItems).ToBe(0);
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

  Raised := False;
  try
    Budget := TTaktGocciaBudgetedEngine.Create(nil, DefaultLimits);
    Budget.Free;
  except
    on EArgumentNilException do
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

procedure TGocciaBudgetSuite.TestPayloadAndQuestionLimitsAndExactBoundaries;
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
  Limits.MaxInstructionsBytes := 24;
  Limits.MaxOptionBytes := 20;

  Budget := TTaktGocciaBudgetedEngine.Create(Model.CreateEngine, Limits);
  Engine := Budget;
  SetLength(Questions, 1);
  Questions[0] := TaktCreateChoiceQuestion('cat', 'Pick category', [
    TaktCreateOption('fin', 'tax'),
    TaktCreateOption('per', 'home')
  ]);

  // Oversized state rejected without burning quota.
  Decision := Engine.Decide(UTF8String(StringOfChar('s', 17)), Questions);
  Expect<Boolean>(Decision.Ok).ToBe(False);
  Expect<Integer>(Budget.CallsUsed).ToBe(0);

  // Too many questions rejected without burning quota.
  SetLength(Questions, 2);
  Questions[1] := TaktCreateNoulQuestion('urgent', 'Urgent?');
  Decision := Engine.Decide('invoice', Questions);
  Expect<Boolean>(Decision.Ok).ToBe(False);
  Expect<Integer>(Budget.CallsUsed).ToBe(0);

  // Oversized instructions rejected without burning quota.
  SetLength(Questions, 1);
  Questions[0] := TaktCreateChoiceQuestion('cat',
    UTF8String(StringOfChar('i', 25)), [
      TaktCreateOption('a', 'one'),
      TaktCreateOption('b', 'two')
    ]);
  Decision := Engine.Decide('invoice', Questions);
  Expect<Boolean>(Decision.Ok).ToBe(False);
  Expect<Boolean>(Pos('instructions length', string(Decision.ErrorMessage)) > 0)
    .ToBe(True);
  Expect<Integer>(Budget.CallsUsed).ToBe(0);

  // Too many options rejected without burning quota.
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
    TaktCreateOption('a', UTF8String(StringOfChar('x', 20))),
    TaktCreateOption('b', 'ok')
  ]);
  Decision := Engine.Decide('invoice', Questions);
  Expect<Boolean>(Decision.Ok).ToBe(False);
  Expect<Integer>(Budget.CallsUsed).ToBe(0);

  // Exact inclusive boundary across state (16), instructions (24), and option
  // bytes (1 + 19 = 20) succeeds.
  Questions[0] := TaktCreateChoiceQuestion('cat',
    UTF8String(StringOfChar('i', 24)), [
      TaktCreateOption('a', UTF8String(StringOfChar('x', 19))),
      TaktCreateOption('b', 'ok')
    ]);
  Decision := Engine.Decide(UTF8String(StringOfChar('s', 16)), Questions);
  Expect<Boolean>(Decision.Ok).ToBe(True);
  Expect<Integer>(Budget.CallsUsed).ToBe(1);
end;

procedure TGocciaBudgetSuite.TestBatchPolicyAtomicValidationAndRaiseBridge;
var
  Model: ITaktModel;
  Limits: TTaktGocciaLimits;
  Budget: TTaktGocciaBudgetedEngine;
  Engine: IDecisionEngine;
  Items: TTaktBatchItemArray;
  EmptyItems: TTaktBatchItemArray;
  BatchResult: TTaktBatchResult;
  Questions: TTaktQuestionArray;
  Raised: Boolean;
begin
  Model := TTaktReferenceModel.Create;
  Questions := MakeCategoryQuestions;

  // Strict preset disables batching on both DecideBatch and ExecuteBatchOrRaise.
  Budget := TTaktGocciaBudgetedEngine.Create(Model.CreateEngine,
    TTaktGocciaLimits.Strict);
  Engine := Budget;
  SetLength(Items, 1);
  Items[0].State := 'invoice';
  Items[0].Questions := Questions;
  BatchResult := Engine.DecideBatch(Items);
  Expect<Boolean>(BatchResult.Ok).ToBe(False);
  Expect<Integer>(Budget.CallsUsed).ToBe(0);

  Raised := False;
  try
    Budget.ExecuteBatchOrRaise(Items);
  except
    on ETaktGocciaBudgetError do
      Raised := True;
  end;
  Expect<Boolean>(Raised).ToBe(True);
  Expect<Integer>(Budget.CallsUsed).ToBe(0);

  // Batch enabled with MaxCalls=3, MaxBatchItems=2, MaxStateBytes=16.
  Limits := TTaktGocciaLimits.Default;
  Limits.MaxCalls := 3;
  Limits.MaxBatchItems := 2;
  Limits.MaxStateBytes := 16;
  Budget := TTaktGocciaBudgetedEngine.Create(Model.CreateEngine, Limits);
  Engine := Budget;

  // Empty batch rejected without burning calls.
  EmptyItems := nil;
  BatchResult := Engine.DecideBatch(EmptyItems);
  Expect<Boolean>(BatchResult.Ok).ToBe(False);
  Expect<Integer>(Budget.CallsUsed).ToBe(0);

  // Exceeding MaxBatchItems (3 > 2) rejected without burning calls.
  SetLength(Items, 3);
  Items[0].State := 'a';
  Items[0].Questions := Questions;
  Items[1].State := 'b';
  Items[1].Questions := Questions;
  Items[2].State := 'c';
  Items[2].Questions := Questions;
  BatchResult := Engine.DecideBatch(Items);
  Expect<Boolean>(BatchResult.Ok).ToBe(False);
  Expect<Integer>(Budget.CallsUsed).ToBe(0);

  // Item 1 fails validation -> entire batch rejected atomically (0 calls used).
  SetLength(Items, 2);
  Items[0].State := 'invoice';
  Items[0].Questions := Questions;
  Items[1].State := 'this second item exceeds sixteen bytes';
  Items[1].Questions := Questions;
  BatchResult := Engine.DecideBatch(Items);
  Expect<Boolean>(BatchResult.Ok).ToBe(False);
  Expect<Integer>(Budget.CallsUsed).ToBe(0);

  // Valid batch of 2 (exact MaxBatchItems) consumes 2 calls via ExecuteBatchOrRaise.
  Items[1].State := 'family photo';
  BatchResult := Budget.ExecuteBatchOrRaise(Items);
  Expect<Boolean>(BatchResult.Ok).ToBe(True);
  Expect<Integer>(Length(BatchResult.Results)).ToBe(2);
  Expect<Integer>(Budget.CallsUsed).ToBe(2);
  Expect<Integer>(Budget.RemainingCalls).ToBe(1);

  // Batch of 2 exceeds remaining 1 call -> rejected atomically via ExecuteBatchOrRaise.
  Raised := False;
  try
    Budget.ExecuteBatchOrRaise(Items);
  except
    on ETaktGocciaBudgetError do
      Raised := True;
  end;
  Expect<Boolean>(Raised).ToBe(True);
  Expect<Integer>(Budget.CallsUsed).ToBe(2);

  // Batch of 1 equals remaining 1 call -> admitted at exact remaining budget.
  SetLength(Items, 1);
  BatchResult := Budget.ExecuteBatchOrRaise(Items);
  Expect<Boolean>(BatchResult.Ok).ToBe(True);
  Expect<Integer>(Budget.CallsUsed).ToBe(3);
  Expect<Integer>(Budget.RemainingCalls).ToBe(0);
end;

procedure TGocciaBudgetSuite.TestFailedInnerEngineCallStillChargesBudget;
var
  Limits: TTaktGocciaLimits;
  Budget: TTaktGocciaBudgetedEngine;
  Engine: IDecisionEngine;
  Questions: TTaktQuestionArray;
  Decision: TTaktDecisionResult;
begin
  Limits := TTaktGocciaLimits.Default;
  Limits.MaxCalls := 2;
  Budget := TTaktGocciaBudgetedEngine.Create(TFailingStubEngine.Create, Limits);
  Engine := Budget;
  Questions := MakeCategoryQuestions;

  Decision := Engine.Decide('invoice', Questions);
  Expect<Boolean>(Decision.Ok).ToBe(False);
  Expect<Integer>(Budget.CallsUsed).ToBe(1);
  Expect<Integer>(Budget.RemainingCalls).ToBe(1);
end;

procedure TGocciaBudgetSuite.SetupTests;
begin
  Test('Default/Strict presets and limit validation',
    TestDefaultAndStrictPresetsAndValidation);
  Test('Call budget enforcement, raising bridge, and reset',
    TestCallBudgetEnforcementAndReset);
  Test('Payload/question limits and exact inclusive boundaries',
    TestPayloadAndQuestionLimitsAndExactBoundaries);
  Test('Batch policy, atomic validation, and ExecuteBatchOrRaise',
    TestBatchPolicyAtomicValidationAndRaiseBridge);
  Test('Failed inner engine calls still count toward call budget',
    TestFailedInnerEngineCallStillChargesBudget);
end;

begin
  TestRunnerProgram.AddSuite(TGocciaBudgetSuite.Create('Takt.Goccia.Budget'));
  TestRunnerProgram.Run;
end.
