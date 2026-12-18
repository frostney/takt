program Takt.Reference.Test;

{$I Takt.Shared.inc}

uses
  SysUtils,

  Takt.Engine,
  Takt.Reference,
  TestingPascalLibrary;

type
  TReferenceSuite = class(TTestSuite)
  public
    procedure SetupTests; override;
    procedure TestSharedModelMultipleEngines;
    procedure TestUnloadedModelRefusesCalls;
  end;

procedure TReferenceSuite.TestSharedModelMultipleEngines;
var
  Model: ITaktModel;
  EngineOne: IDecisionEngine;
  EngineTwo: IDecisionEngine;
  Questions: TTaktQuestionArray;
  ResOne: TTaktDecisionResult;
  ResTwo: TTaktDecisionResult;
begin
  Model := TTaktReferenceModel.Create('shared-ref', 1.0);
  Expect<Boolean>(Model.IsLoaded).ToBe(True);

  EngineOne := Model.CreateEngine;
  EngineTwo := Model.CreateEngine;

  SetLength(Questions, 1);
  Questions[0] := TaktCreateChoiceQuestion('route', 'Pick target', [
    TaktCreateOption('launcher', 'open app window spotlight'),
    TaktCreateOption('organiser', 'invoice pdf downloads folder')
  ]);

  ResOne := EngineOne.Decide('open spotlight app window', Questions);
  ResTwo := EngineTwo.Decide('downloads folder invoice pdf', Questions);

  Expect<Boolean>(ResOne.Ok).ToBe(True);
  Expect<Boolean>(ResTwo.Ok).ToBe(True);
  Expect<string>(string(ResOne.Answers[0].ChoiceKey)).ToBe('launcher');
  Expect<string>(string(ResTwo.Answers[0].ChoiceKey)).ToBe('organiser');
end;

procedure TReferenceSuite.TestUnloadedModelRefusesCalls;
var
  Model: ITaktModel;
  Engine: IDecisionEngine;
  Questions: TTaktQuestionArray;
  DecisionResult: TTaktDecisionResult;
begin
  Model := TTaktReferenceModel.Create;
  Engine := Model.CreateEngine;
  Model.Unload;
  Expect<Boolean>(Model.IsLoaded).ToBe(False);

  SetLength(Questions, 1);
  Questions[0] := TaktCreateNoulQuestion('flag', 'Is valid');
  DecisionResult := Engine.Decide('anything', Questions);
  Expect<Boolean>(DecisionResult.Ok).ToBe(False);
end;

procedure TReferenceSuite.SetupTests;
begin
  Test('shared immutable model backs independent engines',
    TestSharedModelMultipleEngines);
  Test('unloaded model refuses decide calls cleanly',
    TestUnloadedModelRefusesCalls);
end;

begin
  TestRunnerProgram.AddSuite(
    TReferenceSuite.Create('Takt.Reference: lifecycle and ownership'));
  TestRunnerProgram.Run;
end.
