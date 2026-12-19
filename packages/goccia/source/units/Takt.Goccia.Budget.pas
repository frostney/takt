unit Takt.Goccia.Budget;

{$I Takt.Shared.inc}

interface

uses
  SyncObjs,
  SysUtils,

  Takt.Engine;

type
  ETaktGocciaBudgetError = class(Exception);
  ETaktGocciaValidationError = class(Exception);
  ETaktGocciaInvalidLimitsError = class(Exception);

  TTaktGocciaRejectionKind = (
    tgrkNone,
    tgrkBudget,
    tgrkValidation
  );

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

  ITaktGocciaBudgetedEngine = interface(IDecisionEngine)
    ['{9F4C6A2E-7D1B-4E93-A5B2-3C8F1E2D4A91}']
    function ExecuteDecideOrRaise(const AState: UTF8String;
      const AQuestions: TTaktQuestionArray): TTaktDecisionResult;
    function ExecuteBatchOrRaise(
      const AItems: TTaktBatchItemArray): TTaktBatchResult;
    procedure ResetCallCount;
    function RemainingCalls: Integer;
    function GetCallsUsed: Integer;
    function GetLimits: TTaktGocciaLimits;

    property Limits: TTaktGocciaLimits read GetLimits;
    property CallsUsed: Integer read GetCallsUsed;
  end;

  TTaktGocciaBudgetedEngine = class(TInterfacedObject, IDecisionEngine,
    ITaktGocciaBudgetedEngine)
  private
    FInner: IDecisionEngine;
    FLimits: TTaktGocciaLimits;
    FCallsUsed: Integer;
    FCallsLock: TCriticalSection;
    function ValidateRequest(const AState: UTF8String;
      const AQuestions: TTaktQuestionArray;
      out ARejectionKind: TTaktGocciaRejectionKind;
      out AErrorMessage: UTF8String): Boolean;
    function TryAdmitDecide(const AState: UTF8String;
      const AQuestions: TTaktQuestionArray;
      out ARejectionKind: TTaktGocciaRejectionKind;
      out AErrorMessage: UTF8String): Boolean;
    function TryAdmitBatch(const AItems: TTaktBatchItemArray;
      out ARejectionKind: TTaktGocciaRejectionKind;
      out AErrorMessage: UTF8String): Boolean;
    function GetCallsUsed: Integer;
    function GetLimits: TTaktGocciaLimits;
  public
    constructor Create(const AInner: IDecisionEngine;
      const ALimits: TTaktGocciaLimits);
    destructor Destroy; override;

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

    property Limits: TTaktGocciaLimits read GetLimits;
    property CallsUsed: Integer read GetCallsUsed;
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
  STRICT_MAX_BATCH_ITEMS = 0;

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
    raise EArgumentNilException.Create('Host decision engine must not be nil');
  TaktValidateGocciaLimits(ALimits);
  FInner := AInner;
  FLimits := ALimits;
  FCallsUsed := 0;
  FCallsLock := TCriticalSection.Create;
end;

destructor TTaktGocciaBudgetedEngine.Destroy;
begin
  FCallsLock.Free;
  FInner := nil;
  inherited Destroy;
end;

function TTaktGocciaBudgetedEngine.GetCallsUsed: Integer;
begin
  FCallsLock.Acquire;
  try
    Result := FCallsUsed;
  finally
    FCallsLock.Release;
  end;
end;

function TTaktGocciaBudgetedEngine.GetLimits: TTaktGocciaLimits;
begin
  Result := FLimits;
end;

function TTaktGocciaBudgetedEngine.ValidateRequest(const AState: UTF8String;
  const AQuestions: TTaktQuestionArray;
  out ARejectionKind: TTaktGocciaRejectionKind;
  out AErrorMessage: UTF8String): Boolean;
var
  I: Integer;
  J: Integer;
  OptionBytes: Int64;
begin
  ARejectionKind := tgrkNone;
  AErrorMessage := '';

  if Length(AState) > FLimits.MaxStateBytes then
  begin
    ARejectionKind := tgrkBudget;
    AErrorMessage := UTF8String(Format(
      'State length %d bytes exceeds limit of %d bytes',
      [Length(AState), FLimits.MaxStateBytes]));
    Exit(False);
  end;

  if Length(AQuestions) > FLimits.MaxQuestions then
  begin
    ARejectionKind := tgrkBudget;
    AErrorMessage := UTF8String(Format(
      'Question count %d exceeds limit of %d',
      [Length(AQuestions), FLimits.MaxQuestions]));
    Exit(False);
  end;

  // Enforce cheap size/count caps before O(n^2) schema validation.
  for I := 0 to High(AQuestions) do
  begin
    if Length(AQuestions[I].Instructions) > FLimits.MaxInstructionsBytes then
    begin
      ARejectionKind := tgrkBudget;
      AErrorMessage := UTF8String(Format(
        'Question "%s" instructions length %d bytes exceeds limit of %d bytes',
        [string(AQuestions[I].Id), Length(AQuestions[I].Instructions),
          FLimits.MaxInstructionsBytes]));
      Exit(False);
    end;

    if Length(AQuestions[I].Options) > FLimits.MaxOptionsPerQuestion then
    begin
      ARejectionKind := tgrkBudget;
      AErrorMessage := UTF8String(Format(
        'Question "%s" option count %d exceeds limit of %d',
        [string(AQuestions[I].Id), Length(AQuestions[I].Options),
          FLimits.MaxOptionsPerQuestion]));
      Exit(False);
    end;

    for J := 0 to High(AQuestions[I].Options) do
    begin
      OptionBytes := Int64(Length(AQuestions[I].Options[J].Key)) +
        Int64(Length(AQuestions[I].Options[J].Description));
      if OptionBytes > Int64(FLimits.MaxOptionBytes) then
      begin
        ARejectionKind := tgrkBudget;
        AErrorMessage := UTF8String(Format(
          'Question "%s" option "%s" length %d bytes exceeds limit of %d bytes',
          [string(AQuestions[I].Id), string(AQuestions[I].Options[J].Key),
            OptionBytes, FLimits.MaxOptionBytes]));
        Exit(False);
      end;
    end;
  end;

  if not TaktValidateQuestions(AQuestions, AErrorMessage) then
  begin
    ARejectionKind := tgrkValidation;
    Exit(False);
  end;

  Result := True;
end;

function TTaktGocciaBudgetedEngine.TryAdmitDecide(const AState: UTF8String;
  const AQuestions: TTaktQuestionArray;
  out ARejectionKind: TTaktGocciaRejectionKind;
  out AErrorMessage: UTF8String): Boolean;
begin
  if not ValidateRequest(AState, AQuestions, ARejectionKind, AErrorMessage) then
    Exit(False);

  FCallsLock.Acquire;
  try
    if FCallsUsed >= FLimits.MaxCalls then
    begin
      ARejectionKind := tgrkBudget;
      AErrorMessage := UTF8String(Format(
        'Decision call budget exhausted (%d/%d calls used)',
        [FCallsUsed, FLimits.MaxCalls]));
      Exit(False);
    end;
    // Charge before invoking FInner so failing inner calls cannot bypass quota.
    Inc(FCallsUsed);
  finally
    FCallsLock.Release;
  end;
  Result := True;
end;

function TTaktGocciaBudgetedEngine.TryAdmitBatch(
  const AItems: TTaktBatchItemArray;
  out ARejectionKind: TTaktGocciaRejectionKind;
  out AErrorMessage: UTF8String): Boolean;
var
  I: Integer;
  Remaining: Integer;
begin
  ARejectionKind := tgrkNone;
  AErrorMessage := '';
  if not FLimits.AllowBatch then
  begin
    ARejectionKind := tgrkBudget;
    AErrorMessage := 'Batch decision calls are disabled by host policy';
    Exit(False);
  end;

  if Length(AItems) = 0 then
  begin
    ARejectionKind := tgrkValidation;
    AErrorMessage := 'Batch must contain at least one item';
    Exit(False);
  end;

  if Length(AItems) > FLimits.MaxBatchItems then
  begin
    ARejectionKind := tgrkBudget;
    AErrorMessage := UTF8String(Format(
      'Batch item count %d exceeds limit of %d',
      [Length(AItems), FLimits.MaxBatchItems]));
    Exit(False);
  end;

  for I := 0 to High(AItems) do
    if not ValidateRequest(AItems[I].State, AItems[I].Questions, ARejectionKind,
      AErrorMessage) then
    begin
      AErrorMessage := UTF8String(Format(
        'Batch item %d rejected: %s', [I, string(AErrorMessage)]));
      Exit(False);
    end;

  FCallsLock.Acquire;
  try
    Remaining := FLimits.MaxCalls - FCallsUsed;
    if Remaining < 0 then
      Remaining := 0;
    if Length(AItems) > Remaining then
    begin
      ARejectionKind := tgrkBudget;
      AErrorMessage := UTF8String(Format(
        'Batch of %d items exceeds remaining call budget (%d/%d calls remaining)',
        [Length(AItems), Remaining, FLimits.MaxCalls]));
      Exit(False);
    end;
    Inc(FCallsUsed, Length(AItems));
  finally
    FCallsLock.Release;
  end;
  Result := True;
end;

procedure RaiseForRejection(const ARejectionKind: TTaktGocciaRejectionKind;
  const AErrorMessage: UTF8String);
begin
  if ARejectionKind = tgrkValidation then
    raise ETaktGocciaValidationError.Create(string(AErrorMessage))
  else
    raise ETaktGocciaBudgetError.Create(string(AErrorMessage));
end;

function TTaktGocciaBudgetedEngine.ModelInfo: TTaktModelInfo;
begin
  Result := FInner.ModelInfo;
end;

function TTaktGocciaBudgetedEngine.RemainingCalls: Integer;
begin
  FCallsLock.Acquire;
  try
    Result := FLimits.MaxCalls - FCallsUsed;
    if Result < 0 then
      Result := 0;
  finally
    FCallsLock.Release;
  end;
end;

procedure TTaktGocciaBudgetedEngine.ResetCallCount;
begin
  FCallsLock.Acquire;
  try
    FCallsUsed := 0;
  finally
    FCallsLock.Release;
  end;
end;

function TTaktGocciaBudgetedEngine.Decide(const AState: UTF8String;
  const AQuestions: TTaktQuestionArray): TTaktDecisionResult;
var
  RejectionKind: TTaktGocciaRejectionKind;
  ErrorMessage: UTF8String;
begin
  if not TryAdmitDecide(AState, AQuestions, RejectionKind, ErrorMessage) then
    Exit(TaktDecisionError(FInner.ModelInfo.Name, ErrorMessage));
  Result := FInner.Decide(AState, AQuestions);
end;

function TTaktGocciaBudgetedEngine.DecideBatch(
  const AItems: TTaktBatchItemArray): TTaktBatchResult;
var
  RejectionKind: TTaktGocciaRejectionKind;
  ErrorMessage: UTF8String;
begin
  if not TryAdmitBatch(AItems, RejectionKind, ErrorMessage) then
    Exit(TaktBatchError(ErrorMessage));
  Result := FInner.DecideBatch(AItems);
end;

function TTaktGocciaBudgetedEngine.ExecuteDecideOrRaise(
  const AState: UTF8String;
  const AQuestions: TTaktQuestionArray): TTaktDecisionResult;
var
  RejectionKind: TTaktGocciaRejectionKind;
  ErrorMessage: UTF8String;
begin
  if not TryAdmitDecide(AState, AQuestions, RejectionKind, ErrorMessage) then
    RaiseForRejection(RejectionKind, ErrorMessage);
  Result := FInner.Decide(AState, AQuestions);
end;

function TTaktGocciaBudgetedEngine.ExecuteBatchOrRaise(
  const AItems: TTaktBatchItemArray): TTaktBatchResult;
var
  RejectionKind: TTaktGocciaRejectionKind;
  ErrorMessage: UTF8String;
begin
  if not TryAdmitBatch(AItems, RejectionKind, ErrorMessage) then
    RaiseForRejection(RejectionKind, ErrorMessage);
  Result := FInner.DecideBatch(AItems);
end;

end.
