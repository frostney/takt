unit Takt.Goccia;

{$I Takt.Goccia.Shared.inc}

interface

uses
  SysUtils,

  Takt.Engine,
  Takt.Goccia.Budget,

  Goccia.Core,
  Goccia.Embed;

const
  TAKT_GOCCIA_DEFAULT_MODULE_SPECIFIER = 'host:takt';
  TAKT_GOCCIA_DEFAULT_GLOBAL_NAME = 'takt';
  TAKT_GOCCIA_MAX_LIVE_HOSTS = 255;

type
  ETaktGocciaHostLimitError = class(Exception);

  TTaktGocciaHost = class
  private
    FBudget: ITaktGocciaBudgetedEngine;
    FOwnerThreadId: TThreadID;
    FHandle: UInt32;
    function BuildNativeModule(var AExportList: TValue): Boolean;
    function BuildNamespaceValue(out AValue: TValue): Boolean;
  public
    { Create and register on the same thread that owns the TGocciaEngine.
      Keep this host alive until the engine is destroyed when registered as a
      native module (per GocciaScript's DefineNativeModule contract). Destroy
      invalidates all previously exported callbacks via its generation counter
      while any in-flight callback retains a refcounted interface to the
      budgeted engine until it returns. }
    constructor Create(const ADecisionEngine: IDecisionEngine;
      const ALimits: TTaktGocciaLimits); overload;
    constructor Create(const ADecisionEngine: IDecisionEngine); overload;
    destructor Destroy; override;

    { Registers a lazy native module (default 'host:takt') on AEngine.
      Must be called on the thread that created this host. Keep this host alive
      until AEngine is destroyed. }
    function RegisterModule(const AEngine: TGocciaEngine;
      out AError: UnicodeString;
      const ASpecifier: UnicodeString =
        TAKT_GOCCIA_DEFAULT_MODULE_SPECIFIER): Boolean;

    { Installs a frozen global object (default 'takt') on AEngine for
      script-mode callers. Must be called on the thread that created this host.
      Calls AEngine.PrepareHost if needed. }
    function RegisterGlobal(const AEngine: TGocciaEngine;
      out AError: UnicodeString;
      const AGlobalName: UnicodeString =
        TAKT_GOCCIA_DEFAULT_GLOBAL_NAME): Boolean;

    procedure ResetCallCount;

    property Budget: ITaktGocciaBudgetedEngine read FBudget;
  end;

implementation

uses
  SyncObjs,

  Takt.Goccia.Marshaling,

  Goccia.EngineFault,
  Goccia.ObjModel,
  Goccia.VM;

const
  // NativeData carries 24 bits: low 8 bits = slot index (1..255),
  // high 16 bits = non-zero generation counter (1..65535).
  SLOT_INDEX_MASK = $FF;
  GENERATION_SHIFT = 8;
  MAX_GENERATION = $FFFF;

type
  THostSlot = record
    Budget: ITaktGocciaBudgetedEngine;
    OwnerThreadId: TThreadID;
    Generation: Word;
  end;

  TTaktMethodSpec = record
    Name: UnicodeString;
    Callback: TNativeFn;
    Arity: Integer;
  end;

var
  HostSlotsLock: TCriticalSection;
  HostSlots: array[1..TAKT_GOCCIA_MAX_LIVE_HOSTS] of THostSlot;

function NextGeneration(const ACurrent: Word): Word; inline;
begin
  if ACurrent >= MAX_GENERATION then
    Result := 1
  else
    Result := ACurrent + 1;
end;

function AllocateHostHandle(const ABudget: ITaktGocciaBudgetedEngine;
  const AOwnerThreadId: TThreadID): UInt32;
var
  I: Integer;
  Generation: Word;
begin
  HostSlotsLock.Acquire;
  try
    for I := 1 to TAKT_GOCCIA_MAX_LIVE_HOSTS do
      if HostSlots[I].Budget = nil then
      begin
        Generation := NextGeneration(HostSlots[I].Generation);
        HostSlots[I].Budget := ABudget;
        HostSlots[I].OwnerThreadId := AOwnerThreadId;
        HostSlots[I].Generation := Generation;
        Exit((UInt32(Generation) shl GENERATION_SHIFT) or UInt32(I));
      end;
  finally
    HostSlotsLock.Release;
  end;
  raise ETaktGocciaHostLimitError.CreateFmt(
    'Maximum of %d live TTaktGocciaHost instances exceeded',
    [TAKT_GOCCIA_MAX_LIVE_HOSTS]);
end;

procedure ReleaseHostHandle(const AHandle: UInt32;
  const ABudget: ITaktGocciaBudgetedEngine);
var
  SlotIndex: UInt32;
  ExpectedGeneration: Word;
begin
  SlotIndex := AHandle and SLOT_INDEX_MASK;
  ExpectedGeneration := Word((AHandle shr GENERATION_SHIFT) and MAX_GENERATION);
  if (SlotIndex < 1) or (SlotIndex > TAKT_GOCCIA_MAX_LIVE_HOSTS) then
    Exit;

  HostSlotsLock.Acquire;
  try
    if (HostSlots[SlotIndex].Budget = ABudget) and
      (HostSlots[SlotIndex].Generation = ExpectedGeneration) then
    begin
      HostSlots[SlotIndex].Budget := nil;
      HostSlots[SlotIndex].OwnerThreadId := TThreadID(0);
      HostSlots[SlotIndex].Generation :=
        NextGeneration(HostSlots[SlotIndex].Generation);
    end;
  finally
    HostSlotsLock.Release;
  end;
end;

function LookupCurrentBudget(out ABudget: ITaktGocciaBudgetedEngine): Boolean;
var
  SlotIndex: UInt32;
  ExpectedGeneration: Word;
  CurrentThread: TThreadID;
  WrongThread: Boolean;
begin
  ABudget := nil;
  WrongThread := False;
  SlotIndex := NativeData and SLOT_INDEX_MASK;
  ExpectedGeneration := Word((NativeData shr GENERATION_SHIFT) and
    MAX_GENERATION);
  CurrentThread := GetCurrentThreadId;

  if (SlotIndex >= 1) and (SlotIndex <= TAKT_GOCCIA_MAX_LIVE_HOSTS) and
    (ExpectedGeneration > 0) then
  begin
    HostSlotsLock.Acquire;
    try
      if (HostSlots[SlotIndex].Budget <> nil) and
        (HostSlots[SlotIndex].Generation = ExpectedGeneration) then
      begin
        if HostSlots[SlotIndex].OwnerThreadId = CurrentThread then
          // Copy refcounted interface under lock so concurrent Destroy cannot
          // free the budgeted engine while this native call is in flight.
          ABudget := HostSlots[SlotIndex].Budget
        else
          WrongThread := True;
      end;
    finally
      HostSlotsLock.Release;
    end;
  end;

  if WrongThread then
    Exit(ThrowTypeError(
      'takt host callback invoked from a different thread than its owner'));
  if ABudget = nil then
    Exit(ThrowTypeError('takt host is no longer attached'));
  Result := True;
end;

function HandleNativeException(const AException: Exception): Boolean;
begin
  if IsEngineFault(AException) then
    raise AException;
  if AException is ETaktGocciaValidationError then
    Exit(ThrowTypeError(TaktUTF8ToUnicode(UTF8String(AException.Message))));
  if AException is ETaktGocciaBudgetError then
    Exit(ThrowError('RangeError',
      TaktUTF8ToUnicode(UTF8String(AException.Message))));
  Result := ThrowError('Error',
    TaktUTF8ToUnicode(UTF8String(AException.Message)));
end;

function NativeDecide(AArgs: PValue; AArgc: Integer; var ARes: TValue): Boolean;
var
  Budget: ITaktGocciaBudgetedEngine;
  Base: Integer;
  QuestionsSlot: Integer;
  State: UTF8String;
  Questions: TTaktQuestionArray;
  Decision: TTaktDecisionResult;
begin
  Base := TempTop;
  try
    try
      if not LookupCurrentBudget(Budget) then
        Exit(False);
      if AArgc < 2 then
        Exit(ThrowTypeError('takt.decide requires (state, questions)'));

      if not TaktRequireStringValue(AArgs[1], 'state',
        Budget.Limits.MaxStateBytes, State) then
        Exit(False);
      QuestionsSlot := TempTop;
      PushRoot(AArgs[2]);
      if not TaktParseQuestionsValue(QuestionsSlot, Budget.Limits,
        Questions) then
        Exit(False);

      Decision := Budget.ExecuteDecideOrRaise(State, Questions);
      if not Decision.Ok then
        Exit(ThrowError('Error', TaktUTF8ToUnicode(Decision.ErrorMessage)));

      ARes := TaktBuildDecisionResultValue(Decision);
      Result := True;
    except
      on E: Exception do
        Result := HandleNativeException(E);
    end;
  finally
    PopRoots(TempTop - Base);
  end;
end;

function NativeDecideBatch(AArgs: PValue; AArgc: Integer;
  var ARes: TValue): Boolean;
var
  Budget: ITaktGocciaBudgetedEngine;
  Base: Integer;
  ItemsSlot: Integer;
  Items: TTaktBatchItemArray;
  BatchResult: TTaktBatchResult;
begin
  Base := TempTop;
  try
    try
      if not LookupCurrentBudget(Budget) then
        Exit(False);
      if AArgc < 1 then
        Exit(ThrowTypeError('takt.decideBatch requires (items)'));
      if not TaktIsJSArray(AArgs[1]) then
        Exit(ThrowTypeError('items must be an array'));
      if not Budget.Limits.AllowBatch then
        Exit(ThrowError('RangeError',
          'Batch decision calls are disabled by host policy'));

      ItemsSlot := TempTop;
      PushRoot(AArgs[1]);
      if not TaktParseBatchItemsValue(ItemsSlot, Budget.Limits, Items) then
        Exit(False);

      BatchResult := Budget.ExecuteBatchOrRaise(Items);
      if not BatchResult.Ok then
        Exit(ThrowError('Error', TaktUTF8ToUnicode(BatchResult.ErrorMessage)));

      ARes := TaktBuildBatchResultValue(BatchResult);
      Result := True;
    except
      on E: Exception do
        Result := HandleNativeException(E);
    end;
  finally
    PopRoots(TempTop - Base);
  end;
end;

function NativeModelInfo(AArgs: PValue; AArgc: Integer;
  var ARes: TValue): Boolean;
var
  Budget: ITaktGocciaBudgetedEngine;
begin
  try
    if not LookupCurrentBudget(Budget) then
      Exit(False);
    ARes := TaktBuildModelInfoValue(Budget.ModelInfo);
    Result := True;
  except
    on E: Exception do
      Result := HandleNativeException(E);
  end;
end;

function NativeLimits(AArgs: PValue; AArgc: Integer; var ARes: TValue): Boolean;
var
  Budget: ITaktGocciaBudgetedEngine;
begin
  try
    if not LookupCurrentBudget(Budget) then
      Exit(False);
    ARes := TaktBuildLimitsValue(Budget.Limits);
    Result := True;
  except
    on E: Exception do
      Result := HandleNativeException(E);
  end;
end;

function NativeRemainingCalls(AArgs: PValue; AArgc: Integer;
  var ARes: TValue): Boolean;
var
  Budget: ITaktGocciaBudgetedEngine;
begin
  try
    if not LookupCurrentBudget(Budget) then
      Exit(False);
    ARes := MkInt(Budget.RemainingCalls);
    Result := True;
  except
    on E: Exception do
      Result := HandleNativeException(E);
  end;
end;

function NativeCallsUsed(AArgs: PValue; AArgc: Integer;
  var ARes: TValue): Boolean;
var
  Budget: ITaktGocciaBudgetedEngine;
begin
  try
    if not LookupCurrentBudget(Budget) then
      Exit(False);
    ARes := MkInt(Budget.CallsUsed);
    Result := True;
  except
    on E: Exception do
      Result := HandleNativeException(E);
  end;
end;

const
  TAKT_HOST_METHODS: array[0..5] of TTaktMethodSpec = (
    (Name: 'decide'; Callback: @NativeDecide; Arity: 2),
    (Name: 'decideBatch'; Callback: @NativeDecideBatch; Arity: 1),
    (Name: 'modelInfo'; Callback: @NativeModelInfo; Arity: 0),
    (Name: 'limits'; Callback: @NativeLimits; Arity: 0),
    (Name: 'remainingCalls'; Callback: @NativeRemainingCalls; Arity: 0),
    (Name: 'callsUsed'; Callback: @NativeCallsUsed; Arity: 0)
  );

function CreateFrozenNativeMethod(const ASpec: TTaktMethodSpec;
  const AHandle: UInt32; out AFunctionValue: TValue): Boolean;
var
  FunctionSlot: Integer;
  FrozenOk: Boolean;
begin
  AFunctionValue := VUndefined;
  FunctionSlot := TempTop;
  PushRoot(NewNativeFunctionData(ASpec.Callback, ASpec.Name, ASpec.Arity,
    AHandle));
  try
    if not SetIntegrityLevel(RootAt(FunctionSlot), True, FrozenOk) then
      Exit(False);
    AFunctionValue := RootAt(FunctionSlot);
    Result := FrozenOk;
  finally
    PopRoots(TempTop - FunctionSlot);
  end;
end;

procedure PushModuleExport(const AListSlot: Integer;
  const AName: UnicodeString; const AVal: TValue);
var
  Base: Integer;
begin
  Base := TempTop;
  try
    PushRoot(AVal);
    PushRoot(StrFromUnicode(AName));
    ArrayPush(ObjOf(RootAt(AListSlot)), RootAt(Base + 1));
    ArrayPush(ObjOf(RootAt(AListSlot)), RootAt(Base));
  finally
    PopRoots(TempTop - Base);
  end;
end;

function TakePendingErrorMessage(const AFallback: UnicodeString): UnicodeString;
var
  Base: Integer;
  ErrorSlot: Integer;
  ErrorName: UnicodeString;
  ErrorText: UnicodeString;
  HasName: Boolean;
  HasMessage: Boolean;
begin
  if Pending = VUndefined then
    Exit(AFallback);

  Base := TempTop;
  try
    ErrorSlot := TempTop;
    PushRoot(Pending);
    Pending := VUndefined;
    if IsObject(RootAt(ErrorSlot)) then
    begin
      HasName := StringDataProperty(RootAt(ErrorSlot), AtomOf('name'),
        ErrorName);
      HasMessage := StringDataProperty(RootAt(ErrorSlot), AtomOf('message'),
        ErrorText);
      if HasName and HasMessage and (ErrorName <> '') and (ErrorText <> '') then
        Exit(ErrorName + ': ' + ErrorText);
      if HasMessage and (ErrorText <> '') then
        Exit(ErrorText);
      if HasName and (ErrorName <> '') then
        Exit(ErrorName);
      Exit(AFallback);
    end;
    Result := ValueDisplayText(RootAt(ErrorSlot));
    if Result = '' then
      Result := AFallback;
  finally
    PopRoots(TempTop - Base);
  end;
end;

constructor TTaktGocciaHost.Create(const ADecisionEngine: IDecisionEngine;
  const ALimits: TTaktGocciaLimits);
begin
  inherited Create;
  FBudget := TTaktGocciaBudgetedEngine.Create(ADecisionEngine, ALimits);
  FOwnerThreadId := GetCurrentThreadId;
  FHandle := AllocateHostHandle(FBudget, FOwnerThreadId);
end;

constructor TTaktGocciaHost.Create(const ADecisionEngine: IDecisionEngine);
begin
  Create(ADecisionEngine, TTaktGocciaLimits.Default);
end;

destructor TTaktGocciaHost.Destroy;
begin
  ReleaseHostHandle(FHandle, FBudget);
  FHandle := 0;
  FBudget := nil;
  inherited Destroy;
end;

procedure TTaktGocciaHost.ResetCallCount;
begin
  FBudget.ResetCallCount;
end;

function TTaktGocciaHost.BuildNativeModule(var AExportList: TValue): Boolean;
var
  Base: Integer;
  ListSlot: Integer;
  FunctionValue: TValue;
  I: Integer;
begin
  Base := TempTop;
  try
    try
      if GetCurrentThreadId <> FOwnerThreadId then
        Exit(ThrowTypeError(
          'takt host module loaded on a different thread than its owner'));

      ListSlot := TempTop;
      PushRoot(MkPtr(NewArray(0, (Length(TAKT_HOST_METHODS) + 1) * 2)));

      PushModuleExport(ListSlot, 'version',
        StrFromUnicode(TaktUTF8ToUnicode(TAKT_VERSION)));
      for I := 0 to High(TAKT_HOST_METHODS) do
      begin
        if not CreateFrozenNativeMethod(TAKT_HOST_METHODS[I], FHandle,
          FunctionValue) then
          Exit(False);
        PushModuleExport(ListSlot, TAKT_HOST_METHODS[I].Name, FunctionValue);
      end;

      AExportList := RootAt(ListSlot);
      Result := True;
    except
      on E: Exception do
        Result := HandleNativeException(E);
    end;
  finally
    PopRoots(TempTop - Base);
  end;
end;

function TTaktGocciaHost.BuildNamespaceValue(out AValue: TValue): Boolean;
var
  Base: Integer;
  ObjectSlot: Integer;
  FunctionValue: TValue;
  FrozenOk: Boolean;
  I: Integer;
begin
  AValue := VUndefined;
  Base := TempTop;
  try
    ObjectSlot := TempTop;
    PushRoot(MkPtr(NewPlainObject(ObjectProto, Length(TAKT_HOST_METHODS) + 1)));

    TaktSetOwnStringProp(ObjectSlot, 'version', TAKT_VERSION);
    for I := 0 to High(TAKT_HOST_METHODS) do
    begin
      if not CreateFrozenNativeMethod(TAKT_HOST_METHODS[I], FHandle,
        FunctionValue) then
        Exit(False);
      TaktSetOwnProp(ObjectSlot, TAKT_HOST_METHODS[I].Name, FunctionValue);
    end;

    if not SetIntegrityLevel(RootAt(ObjectSlot), True, FrozenOk) then
      Exit(False);
    AValue := RootAt(ObjectSlot);
    Result := FrozenOk;
  finally
    PopRoots(TempTop - Base);
  end;
end;

function TTaktGocciaHost.RegisterModule(const AEngine: TGocciaEngine;
  out AError: UnicodeString; const ASpecifier: UnicodeString): Boolean;
begin
  AError := '';
  if not Assigned(AEngine) then
  begin
    AError := 'GocciaScript engine must not be nil';
    Exit(False);
  end;
  if GetCurrentThreadId <> FOwnerThreadId then
  begin
    AError := 'TTaktGocciaHost.RegisterModule must run on the creating thread';
    Exit(False);
  end;
  Result := AEngine.DefineNativeModule(ASpecifier, BuildNativeModule, AError);
end;

function TTaktGocciaHost.RegisterGlobal(const AEngine: TGocciaEngine;
  out AError: UnicodeString; const AGlobalName: UnicodeString): Boolean;
var
  Base: Integer;
  ObjectValue: TValue;
begin
  AError := '';
  if not Assigned(AEngine) then
  begin
    AError := 'GocciaScript engine must not be nil';
    Exit(False);
  end;
  if GetCurrentThreadId <> FOwnerThreadId then
  begin
    AError := 'TTaktGocciaHost.RegisterGlobal must run on the creating thread';
    Exit(False);
  end;
  if not AEngine.PrepareHost(AError) then
    Exit(False);

  Base := TempTop;
  try
    try
      if not BuildNamespaceValue(ObjectValue) then
      begin
        AError := TakePendingErrorMessage(
          'Failed to construct frozen takt global namespace');
        Exit(False);
      end;
      PushRoot(ObjectValue);
      if not InjectGlobalBinding(AGlobalName, RootAt(Base)) then
      begin
        AError := TakePendingErrorMessage(
          'Failed to inject global binding "' + AGlobalName + '"');
        Exit(False);
      end;
      Result := True;
    except
      on E: Exception do
      begin
        if IsEngineFault(E) then
          raise;
        Pending := VUndefined;
        AError := TaktUTF8ToUnicode(UTF8String(E.Message));
        Result := False;
      end;
    end;
  finally
    PopRoots(TempTop - Base);
  end;
end;

initialization
  HostSlotsLock := TCriticalSection.Create;

finalization
  HostSlotsLock.Free;

end.
