program takt;

{$I ../units/Takt.Shared.inc}

uses
  SysUtils,

  Takt.Engine,
  Takt.JSON,
  Takt.ModelPaths,
  Takt.Reference;

const
  TAKT_VERSION = '0.1.0';

procedure PrintUsage;
begin
  WriteLn('takt ', TAKT_VERSION, ' — embeddable decision engine CLI');
  WriteLn;
  WriteLn('usage:');
  WriteLn('  takt --version');
  WriteLn('  takt info [--model <path>]');
  WriteLn('  takt verify <file> [--sha256 <hex>]');
  WriteLn('  takt decide --stdin [--reference]');
end;

function ReadAllStdIn: UTF8String;
var
  Line: string;
  Buffer: string;
begin
  Buffer := '';
  while not EOF do
  begin
    ReadLn(Line);
    if Buffer <> '' then
      Buffer := Buffer + LineEnding;
    Buffer := Buffer + Line;
  end;
  Result := UTF8String(Buffer);
end;

function RunVerify: Integer;
var
  FilePath: string;
  ExpectedHash: UTF8String;
  ActualHash: UTF8String;
  I: Integer;
begin
  if ParamCount < 2 then
  begin
    WriteLn(StdErr, 'takt verify: missing file path');
    Exit(2);
  end;
  FilePath := ParamStr(2);
  ExpectedHash := '';
  I := 3;
  while I <= ParamCount do
  begin
    if (ParamStr(I) = '--sha256') and (I < ParamCount) then
    begin
      ExpectedHash := UTF8String(ParamStr(I + 1));
      Inc(I, 2);
    end
    else
      Inc(I);
  end;

  if not FileExists(FilePath) then
  begin
    WriteLn(StdErr, 'takt verify: file not found: ', FilePath);
    Exit(1);
  end;

  if TaktVerifyFileSHA256(FilePath, ExpectedHash, ActualHash) then
  begin
    WriteLn(string(ActualHash), '  ', FilePath);
    Exit(0);
  end;

  WriteLn(StdErr, 'takt verify: SHA-256 mismatch');
  WriteLn(StdErr, '  expected: ', string(ExpectedHash));
  WriteLn(StdErr, '  actual:   ', string(ActualHash));
  Exit(1);
end;

function RunDecideReference: Integer;
var
  RequestJSON: UTF8String;
  State: UTF8String;
  Questions: TTaktQuestionArray;
  ParseError: UTF8String;
  Model: ITaktModel;
  Engine: IDecisionEngine;
  DecisionResult: TTaktDecisionResult;
begin
  RequestJSON := ReadAllStdIn;
  if not TaktParseDecideRequestJSON(RequestJSON, State, Questions,
    ParseError) then
  begin
    WriteLn(StdErr, 'takt decide: ', string(ParseError));
    Exit(2);
  end;

  Model := TTaktReferenceModel.Create;
  Engine := Model.CreateEngine;
  DecisionResult := Engine.Decide(State, Questions);
  WriteLn(string(TaktDecisionResultToJSON(DecisionResult)));
  if DecisionResult.Ok then
    Result := 0
  else
    Result := 1;
end;

var
  Command: string;
begin
  if ParamCount = 0 then
  begin
    PrintUsage;
    Halt(0);
  end;

  Command := ParamStr(1);
  if (Command = '--version') or (Command = '-v') or (Command = 'version') then
  begin
    WriteLn('takt ', TAKT_VERSION);
    Halt(0);
  end;

  if (Command = '--help') or (Command = '-h') or (Command = 'help') then
  begin
    PrintUsage;
    Halt(0);
  end;

  if Command = 'info' then
  begin
    WriteLn(string(TaktModelInfoToJSON(TTaktReferenceModel.Create.Info)));
    Halt(0);
  end;

  if Command = 'verify' then
    Halt(RunVerify);

  if Command = 'decide' then
    Halt(RunDecideReference);

  WriteLn(StdErr, 'takt: unknown command "', Command, '"');
  PrintUsage;
  Halt(2);
end.
