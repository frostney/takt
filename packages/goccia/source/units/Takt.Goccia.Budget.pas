unit Takt.Goccia.Budget;

{$I Takt.Shared.inc}

interface

uses
  SysUtils,

  Takt.Engine;

type
  ETaktGocciaBudgetError = class(Exception);
  ETaktGocciaInvalidLimitsError = class(Exception);

  TTaktGocciaLimits = record
    MaxCalls: Integer;
    MaxStateBytes: Integer;
    MaxQuestions: Integer;
    MaxOptionsPerQuestion: Integer;
    MaxInstructionsBytes: Integer;
    MaxOptionBytes: Integer;
    MaxBatchItems: Integer;
    AllowBatch: Boolean;
    class function Default: TTaktGocciaLimits; static;
    class function Strict: TTaktGocciaLimits; static;
  end;

  TTaktGocciaBudgetedEngine = class(TInterfacedObject, IDecisionEngine)
  private
    FInner: IDecisionEngine;
    FLimits: TTaktGocciaLimits;
    FCallsUsed: Integer;
    function ValidateRequest(const AState: UTF8String;
      const AQuestions: TTaktQuestionArray;
      out AErrorMessage: UTF8String): Boolean;
  public
    constructor Create(const AInner: IDecisionEngine;
      const ALimits: TTaktGocciaLimits);

    function ModelInfo: TTaktModelInfo;
    function Decide(const AState: UTF8String;
      const AQuestions: TTaktQuestionArray): TTaktDecisionResult;
    function DecideBatch(const AItems: TTaktBatchItemArray): TTaktBatchResult;

    function ExecuteDecideOrRaise(const AState: UTF8String;
      const AQuestions: TTaktQuestionArray): TTaktDecisionResult;
    function ExecuteBatchOrRaise(
      const AItems: TTaktBatchItemArray): TTaktBatchResult;

    procedure ResetCallCount;
    function RemainingCalls: Integer;

    property Limits: TTaktGocciaLimits read FLimits;
    property CallsUsed: Integer read FCallsUsed;
  end;

procedure TaktValidateGocciaLimits(const ALimits: TTaktGocciaLimits);

implementation

const
  DEFAULT_MAX_CALLS = 32;
  DEFAULT_MAX_STATE_BYTES = 8192;
  DEFAULT_MAX_QUESTIONS = 8;
  DEFAULT_MAX_OPTIONS_PER_QUESTION = 16;
  DEFAULT_MAX_INSTRUCTIONS_BYTES = 512;
  DEFAULT_MAX_OPTION_BYTES = 256;
  DEFAULT_MAX_BATCH_ITEMS = 16;

  STRICT_MAX_CALLS = 8;
  STRICT_MAX_STATE_BYTES = 4096;
  STRICT_MAX_QUESTIONS = 4;
  STRICT_MAX_OPTIONS_PER_QUESTION = 8;
  STRICT_MAX_INSTRUCTIONS_BYTES = 256;
  STRICT_MAX_OPTION_BYTES = 128;
  STRICT_MAX_BATCH_ITEMS = 4;

class function TTaktGocciaLimits.Default: TTaktGocciaLimits;
begin
  Result.MaxCalls := DEFAULT_MAX_CALLS;
  Result.MaxStateBytes := DEFAULT_MAX_STATE_BYTES;
  Result.MaxQuestions := DEFAULT_MAX_QUESTIONS;
  Result.MaxOptionsPerQuestion := DEFAULT_MAX_OPTIONS_PER_QUESTION;
  Result.MaxInstructionsBytes := DEFAULT_MAX_INSTRUCTIONS_BYTES;
  Result.MaxOptionBytes := DEFAULT_MAX_OPTION_BYTES;
  Result.MaxBatchItems := DEFAULT_MAX_BATCH_ITEMS;
  Result.AllowBatch := True;
end;

class function TTaktGocciaLimits.Strict: TTaktGocciaLimits;
begin
  Result.MaxCalls := STRICT_MAX_CALLS;
  Result.MaxStateBytes := STRICT_MAX_STATE_BYTES;
  Result.MaxQuestions := STRICT_MAX_QUESTIONS;
  Result.MaxOptionsPerQuestion := STRICT_MAX_OPTIONS_PER_QUESTION;
  Result.MaxInstructionsBytes := STRICT_MAX_INSTRUCTIONS_BYTES;
  Result.MaxOptionBytes := STRICT_MAX_OPTION_BYTES;
  Result.MaxBatchItems := STRICT_MAX_BATCH_ITEMS;
  Result.AllowBatch := False;
end;

procedure TaktValidateGocciaLimits(const ALimits: TTaktGocciaLimits);
begin
  if ALimits.MaxCalls <= 0 then
    raise ETaktGocciaInvalidLimitsError.Create(
      'TTaktGocciaLimits.MaxCalls must be positive');
  if ALimits.MaxStateBytes <= 0 then
    raise ETaktGocciaInvalidLimitsError.Create(
      'TTaktGocciaLimits.MaxStateBytes must be positive');
  if ALimits.MaxQuestions <= 0 then
    raise ETaktGocciaInvalidLimitsError.Create(
      'TTaktGocciaLimits.MaxQuestions must be positive');
  if ALimits.MaxOptionsPerQuestion < 2 then
    raise ETaktGocciaInvalidLimitsError.Create(
      'TTaktGocciaLimits.MaxOptionsPerQuestion must be at least 2');
  if ALimits.MaxInstructionsBytes <= 0 then
    raise ETaktGocciaInvalidLimitsError.Create(
      'TTaktGocciaLimits.MaxInstructionsBytes must be positive');
  if ALimits.MaxOptionBytes <= 0 then
    raise ETaktGocciaInvalidLimitsError.Create(
      'TTaktGocciaLimits.MaxOptionBytes must be positive');
  if ALimits.AllowBatch and (ALimits.MaxBatchItems <= 0) then
    raise ETaktGocciaInvalidLimitsError.Create(
      'TTaktGocciaLimits.MaxBatchItems must be positive when AllowBatch is enabled');
end;

constructor TTaktGocciaBudgetedEngine.Create(const AInner: IDecisionEngine;
  const ALimits: TTaktGocciaLimits);
begin
  inherited Create;
  if AInner = nil then
    raise ETaktGocciaInvalidLimitsError.Create(
      'Host decision engine must not be nil');
  TaktValidateGocciaLimits(ALimits);
  FInner := AInner;
  FLimits := ALimits;
  FCallsUsed := 0;
end;

function TTaktGocciaBudgetedEngine.ValidateRequest(const AState: UTF8String;
  const AQuestions: TTaktQuestionArray; out AErrorMessage: UTF8String): Boolean;
var
  I: Integer;
  J: Integer;
  OptionBytes: Integer;
begin
  AErrorMessage := '';
  if Length(AState) > FLimits.MaxStateBytes then
  begin
    AErrorMessage := UTF8String(Format(
      'State length %d bytes exceeds limit of %d bytes',
      [Length(AState), FLimits.MaxStateBytes]));
    Exit(False);
  end;

  if Length(AQuestions) > FLimits.MaxQuestions then
  begin
    AErrorMessage := UTF8String(Format(
      'Question count %d exceeds limit of %d',
      [Length(AQuestions), FLimits.MaxQuestions]));
    Exit(False);
  end;

  if not TaktValidateQuestions(AQuestions, AErrorMessage) then
    Exit(False);

  for I := 0 to High(AQuestions) do
  begin
    if Length(AQuestions[I].Instructions) > FLimits.MaxInstructionsBytes then
    begin
      AErrorMessage := UTF8String(Format(
        'Question "%s" instructions length %d bytes exceeds limit of %d bytes',
        [string(AQuestions[I].Id), Length(AQuestions[I].Instructions),
          FLimits.MaxInstructionsBytes]));
      Exit(False);
    end;

    if Length(AQuestions[I].Options) > FLimits.MaxOptionsPerQuestion then
    begin
      AErrorMessage := UTF8String(Format(
        'Question "%s" option count %d exceeds limit of %d',
        [string(AQuestions[I].Id), Length(AQuestions[I].Options),
          FLimits.MaxOptionsPerQuestion]));
      Exit(False);
    end;

    for J := 0 to High(AQuestions[I].Options) do
    begin
      OptionBytes := Length(AQuestions[I].Options[J].Key) +
        Length(AQuestions[I].Options[J].Description);
      if OptionBytes > FLimits.MaxOptionBytes then
      begin
        AErrorMessage := UTF8String(Format(
          'Question "%s" option "%s" length %d bytes exceeds limit of %d bytes',
          [string(AQuestions[I].Id), string(AQuestions[I].Options[J].Key),
            OptionBytes, FLimits.MaxOptionBytes]));
        Exit(False);
      end;
    end;
  end;

  Result := True;
end;

function TTaktGocciaBudgetedEngine.ModelInfo: TTaktModelInfo;
begin
  Result := FInner.ModelInfo;
end;

function TTaktGocciaBudgetedEngine.RemainingCalls: Integer;
begin
  Result := FLimits.MaxCalls - FCallsUsed;
  if Result < 0 then
    Result := 0;
end;

procedure TTaktGocciaBudgetedEngine.ResetCallCount;
begin
  FCallsUsed := 0;
end;

function TTaktGocciaBudgetedEngine.Decide(const AState: UTF8String;
  const AQuestions: TTaktQuestionArray): TTaktDecisionResult;
var
  ErrorMessage: UTF8String;
begin
  if RemainingCalls < 1 then
    Exit(TaktDecisionError(FInner.ModelInfo.Name, UTF8String(Format(
      'Decision call budget exhausted (%d/%d calls used)',
      [FCallsUsed, FLimits.MaxCalls]))));

  if not ValidateRequest(AState, AQuestions, ErrorMessage) then
    Exit(TaktDecisionError(FInner.ModelInfo.Name, ErrorMessage));

  Inc(FCallsUsed);
  Result := FInner.Decide(AState, AQuestions);
end;

function TTaktGocciaBudgetedEngine.DecideBatch(
  const AItems: TTaktBatchItemArray): TTaktBatchResult;
var
  I: Integer;
  ErrorMessage: UTF8String;
begin
  if not FLimits.AllowBatch then
    Exit(TaktBatchError('Batch decision calls are disabled by host policy'));

  if Length(AItems) = 0 then
    Exit(TaktBatchError('Batch must contain at least one item'));

  if Length(AItems) > FLimits.MaxBatchItems then
    Exit(TaktBatchError(UTF8String(Format(
      'Batch item count %d exceeds limit of %d',
      [Length(AItems), FLimits.MaxBatchItems]))));

  if Length(AItems) > RemainingCalls then
    Exit(TaktBatchError(UTF8String(Format(
      'Batch of %d items exceeds remaining call budget (%d/%d calls remaining)',
      [Length(AItems), RemainingCalls, FLimits.MaxCalls]))));

  for I := 0 to High(AItems) do
    if not ValidateRequest(AItems[I].State, AItems[I].Questions,
      ErrorMessage) then
      Exit(TaktBatchError(UTF8String(Format(
        'Batch item %d rejected: %s', [I, string(ErrorMessage)]))));

  Inc(FCallsUsed, Length(AItems));
  Result := FInner.DecideBatch(AItems);
end;

function TTaktGocciaBudgetedEngine.ExecuteDecideOrRaise(
  const AState: UTF8String;
  const AQuestions: TTaktQuestionArray): TTaktDecisionResult;
var
  ErrorMessage: UTF8String;
begin
  if RemainingCalls < 1 then
    raise ETaktGocciaBudgetError.CreateFmt(
      'Decision call budget exhausted (%d/%d calls used)',
      [FCallsUsed, FLimits.MaxCalls]);

  if not ValidateRequest(AState, AQuestions, ErrorMessage) then
    raise ETaktGocciaBudgetError.Create(string(ErrorMessage));

  Inc(FCallsUsed);
  Result := FInner.Decide(AState, AQuestions);
end;

function TTaktGocciaBudgetedEngine.ExecuteBatchOrRaise(
  const AItems: TTaktBatchItemArray): TTaktBatchResult;
var
  I: Integer;
  ErrorMessage: UTF8String;
begin
  if not FLimits.AllowBatch then
    raise ETaktGocciaBudgetError.Create(
      'Batch decision calls are disabled by host policy');

  if Length(AItems) = 0 then
    raise ETaktGocciaBudgetError.Create(
      'Batch must contain at least one item');

  if Length(AItems) > FLimits.MaxBatchItems then
    raise ETaktGocciaBudgetError.CreateFmt(
      'Batch item count %d exceeds limit of %d',
      [Length(AItems), FLimits.MaxBatchItems]);

  if Length(AItems) > RemainingCalls then
    raise ETaktGocciaBudgetError.CreateFmt(
      'Batch of %d items exceeds remaining call budget (%d/%d calls remaining)',
      [Length(AItems), RemainingCalls, FLimits.MaxCalls]);

  for I := 0 to High(AItems) do
    if not ValidateRequest(AItems[I].State, AItems[I].Questions,
      ErrorMessage) then
      raise ETaktGocciaBudgetError.CreateFmt(
        'Batch item %d rejected: %s', [I, string(ErrorMessage)]);

  Inc(FCallsUsed, Length(AItems));
  Result := FInner.DecideBatch(AItems);
end;

end.
