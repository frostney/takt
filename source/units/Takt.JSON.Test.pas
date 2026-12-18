program Takt.JSON.Test;

{$I Takt.Shared.inc}

uses
  SysUtils,

  fpjson,
  jsonparser,
  Takt.Engine,
  Takt.JSON,
  Takt.Reference,
  TestingPascalLibrary;

type
  TJSONSuite = class(TTestSuite)
  public
    procedure SetupTests; override;
    procedure TestParseObjectQuestionsAndSerializeResult;
    procedure TestParseArrayQuestionsAndBatch;
    procedure TestInvalidJSONRejected;
  end;

procedure TJSONSuite.TestParseObjectQuestionsAndSerializeResult;
var
  Request: UTF8String;
  State: UTF8String;
  Questions: TTaktQuestionArray;
  ErrorMessage: UTF8String;
  Model: ITaktModel;
  Engine: IDecisionEngine;
  DecisionResult: TTaktDecisionResult;
  ResponseJSON: UTF8String;
  Parsed: TJSONData;
  Root: TJSONObject;
begin
  Request :=
    '{"state":{"file":"invoice_2026.pdf","text":"Invoice total EUR 420"},' +
    '"questions":{"folder":{"type":"choice","instructions":"Pick destination",' +
    '"criteria":{"finance":"Invoices and tax","media":"Photos and videos"}},' +
    '"is_receipt":{"type":"noul","instructions":"Is this a receipt?"}}}';

  Expect<Boolean>(TaktParseDecideRequestJSON(Request, State, Questions,
    ErrorMessage)).ToBe(True);
  Expect<Integer>(Length(Questions)).ToBe(2);
  Expect<Boolean>(Pos('invoice_2026.pdf', string(State)) > 0).ToBe(True);

  Model := TTaktReferenceModel.Create('takt-test-ref', 1.0);
  Engine := Model.CreateEngine;
  DecisionResult := Engine.Decide(State, Questions);
  Expect<Boolean>(DecisionResult.Ok).ToBe(True);
  Expect<string>(string(DecisionResult.Answers[0].ChoiceKey)).ToBe('finance');

  ResponseJSON := TaktDecisionResultToJSON(DecisionResult);
  Parsed := GetJSON(string(ResponseJSON));
  try
    Root := TJSONObject(Parsed);
    Expect<Boolean>(Root.Get('ok', False)).ToBe(True);
    Expect<string>(Root.Get('model', '')).ToBe('takt-test-ref');
    Expect<string>(Root.FindPath('answers.folder.choice').AsString)
      .ToBe('finance');
  finally
    Parsed.Free;
  end;
end;

procedure TJSONSuite.TestParseArrayQuestionsAndBatch;
var
  BatchJSON: UTF8String;
  Items: TTaktBatchItemArray;
  ErrorMessage: UTF8String;
  Model: ITaktModel;
  Engine: IDecisionEngine;
  BatchResult: TTaktBatchResult;
  OutputJSON: UTF8String;
begin
  BatchJSON :=
    '{"items":[{"state":"invoice payment due","questions":[{"id":"bucket",' +
    '"type":"choice","instructions":"Classify","options":[' +
    '{"key":"finance","description":"invoice payment"},' +
    '{"key":"code","description":"pascal compiler"}]}]},' +
    '{"state":"pascal unit compiler error","questions":[{"id":"bucket",' +
    '"type":"choice","instructions":"Classify","options":[' +
    '{"key":"finance","description":"invoice payment"},' +
    '{"key":"code","description":"pascal compiler"}]}]}]}';

  Expect<Boolean>(TaktParseBatchRequestJSON(BatchJSON, Items, ErrorMessage))
    .ToBe(True);
  Expect<Integer>(Length(Items)).ToBe(2);

  Model := TTaktReferenceModel.Create;
  Engine := Model.CreateEngine;
  BatchResult := Engine.DecideBatch(Items);
  Expect<Boolean>(BatchResult.Ok).ToBe(True);
  Expect<string>(string(BatchResult.Results[0].Answers[0].ChoiceKey))
    .ToBe('finance');
  Expect<string>(string(BatchResult.Results[1].Answers[0].ChoiceKey))
    .ToBe('code');

  OutputJSON := TaktBatchResultToJSON(BatchResult);
  Expect<Boolean>(Pos('"results"', string(OutputJSON)) > 0).ToBe(True);
end;

procedure TJSONSuite.TestInvalidJSONRejected;
var
  State: UTF8String;
  Questions: TTaktQuestionArray;
  ErrorMessage: UTF8String;
begin
  Expect<Boolean>(TaktParseDecideRequestJSON('{not json', State, Questions,
    ErrorMessage)).ToBe(False);
  Expect<Boolean>(TaktParseDecideRequestJSON('{"state":"hi"}', State, Questions,
    ErrorMessage)).ToBe(False);
end;

procedure TJSONSuite.SetupTests;
begin
  Test('parse object questions and serialize response',
    TestParseObjectQuestionsAndSerializeResult);
  Test('parse array questions and execute batch',
    TestParseArrayQuestionsAndBatch);
  Test('reject malformed JSON requests', TestInvalidJSONRejected);
end;

begin
  TestRunnerProgram.AddSuite(TJSONSuite.Create('Takt.JSON: wire codec'));
  TestRunnerProgram.Run;
end.
