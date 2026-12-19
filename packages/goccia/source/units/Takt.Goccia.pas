unit Takt.Goccia;

{ GocciaScript's engine (Goccia.Embed, Goccia.Core, Goccia.VM) compiles in
  delphiunicode (string = UnicodeString), while core takt uses delphi
  (UTF8String). Compile this bridge in delphiunicode and delegate JS/UTF-8
  value conversion to Takt.Goccia.Marshaling. }
{$mode delphiunicode}
{$H+}
{$modeswitch advancedrecords}
{$POINTERMATH ON}
{$IFDEF PRODUCTION}
  {$optimization autoInline}
  {$OPTIMIZATION NOFASTMATH}
  {$overflowchecks off}
  {$rangechecks off}
  {$S-}
  {$OBJECTCHECKS OFF}
  {$C-}
{$ELSE}
  {$overflowchecks on}
  {$rangechecks on}
  {$S+}
  {$OBJECTCHECKS ON}
  {$C+}
{$ENDIF}

interface

uses
  Takt.Engine,
  Takt.Goccia.Budget,

  Goccia.Core,
  Goccia.Embed;

const
  TAKT_GOCCIA_DEFAULT_MODULE_SPECIFIER = 'host:takt';
  TAKT_GOCCIA_DEFAULT_GLOBAL_NAME = 'takt';

type
  TTaktGocciaHost = class
  private
    FBudget: TTaktGocciaBudgetedEngine;
    FBudgetRef: IDecisionEngine;
    FOwnerThreadId: TThreadID;
    FHandle: UInt32;
    function BuildNativeModule(var AExportList: TValue): Boolean;
    function BuildNamespaceValue(out AValue: TValue): Boolean;
  public
    { Create and register on the same thread that owns the TGocciaEngine.
      Destroy may run from any thread and immediately invalidates all
      previously exported callbacks via its generation counter. }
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

    property Budget: TTaktGocciaBudgetedEngine read FBudget;
  end;

implementation

uses
  SyncObjs,
  SysUtils,

  Takt.Goccia.Marshaling,

  Goccia.ObjModel,
  Goccia.VM;

const
  // NativeData carries 24 bits: low 8 bits = slot index (1..255),
  // high 16 bits = non-zero generation counter (1..65535).
  MAX_HOST_SLOTS = 255;
  SLOT_INDEX_MASK = $FF;
  GENERATION_SHIFT = 8;
  MAX_GENERATION = $FFFF;

type
  THostSlot = record
    Host: TTaktGocciaHost;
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
  HostSlots: array[1..MAX_HOST_SLOTS] of THostSlot;

function NextGeneration(const ACurrent: Word): Word; inline;
begin
  if ACurrent >= MAX_GENERATION then
    Result := 1
  else
    Result := ACurrent + 1;
end;

function AllocateHostHandle(const AHost: TTaktGocciaHost;
  const AOwnerThreadId: TThreadID): UInt32;
var
  I: Integer;
  Gen: Word;
begin
  HostSlotsLock.Acquire;
  try
    for I := 1 to MAX_HOST_SLOTS do
      if HostSlots[I].Host = nil then
      begin
        Gen := NextGeneration(HostSlots[I].Generation);
        HostSlots[I].Host := AHost;
        HostSlots[I].OwnerThreadId := AOwnerThreadId;
        HostSlots[I].Generation := Gen;
        Exit((UInt32(Gen) shl GENERATION_SHIFT) or UInt32(I));
      end;
  finally
    HostSlotsLock.Release;
  end;
  raise Exception.Create('Too many active TTaktGocciaHost instances');
end;

procedure ReleaseHostHandle(const AHandle: UInt32;
  const AHost: TTaktGocciaHost);
var
  SlotIndex: UInt32;
  ExpectedGen: Word;
begin
  SlotIndex := AHandle and SLOT_INDEX_MASK;
  ExpectedGen := Word((AHandle shr GENERATION_SHIFT) and MAX_GENERATION);
  if (SlotIndex < 1) or (SlotIndex > MAX_HOST_SLOTS) then
    Exit;

  HostSlotsLock.Acquire;
  try
    if (HostSlots[SlotIndex].Host = AHost) and
      (HostSlots[SlotIndex].Generation = ExpectedGen) then
    begin
      HostSlots[SlotIndex].Host := nil;
      HostSlots[SlotIndex].OwnerThreadId := TThreadID(0);
      HostSlots[SlotIndex].Generation :=
        NextGeneration(HostSlots[SlotIndex].Generation);
    end;
  finally
    HostSlotsLock.Release;
  end;
end;

function LookupCurrentHost(out AHost: TTaktGocciaHost): Boolean;
var
  SlotIndex: UInt32;
  ExpectedGen: Word;
  CurrentThread: TThreadID;
  WrongThread: Boolean;
begin
  AHost := nil;
  WrongThread := False;
  SlotIndex := NativeData and SLOT_INDEX_MASK;
  ExpectedGen := Word((NativeData shr GENERATION_SHIFT) and MAX_GENERATION);
  CurrentThread := GetCurrentThreadId;

  if (SlotIndex >= 1) and (SlotIndex <= MAX_HOST_SLOTS) and
    (ExpectedGen > 0) then
  begin
    HostSlotsLock.Acquire;
    try
      if (HostSlots[SlotIndex].Host <> nil) and
        (HostSlots[SlotIndex].Generation = ExpectedGen) then
      begin
        if HostSlots[SlotIndex].OwnerThreadId = CurrentThread then
          AHost := HostSlots[SlotIndex].Host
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
  if AHost = nil then
    Exit(ThrowTypeError('takt host is no longer attached'));
  Result := True;
end;

function NativeDecide(AArgs: PValue; AArgc: Integer; var ARes: TValue): Boolean;
var
  Host: TTaktGocciaHost;
  Base: Integer;
  QuestionsSlot: Integer;
  State: UTF8String;
  Questions: TTaktQuestionArray;
  Decision: TTaktDecisionResult;
begin
  Base := TempTop;
  try
    try
      if not LookupCurrentHost(Host) then
        Exit(False);
      if AArgc < 2 then
        Exit(ThrowTypeError('takt.decide requires (state, questions)'));

      if not TaktRequireStringValue(AArgs[1], 'state',
        Host.Budget.Limits.MaxStateBytes, State) then
        Exit(False);
      QuestionsSlot := TempTop;
      PushRoot(AArgs[2]);
      if not TaktParseQuestionsValue(QuestionsSlot, Host.Budget.Limits,
        Questions) then
        Exit(False);

      Decision := Host.Budget.ExecuteDecideOrRaise(State, Questions);
      if not Decision.Ok then
        Exit(ThrowError('Error', TaktUTF8ToUnicode(Decision.ErrorMessage)));

      ARes := TaktBuildDecisionResultValue(Decision);
      Result := True;
    except
      on E: ETaktGocciaBudgetError do
        Result := ThrowError('RangeError',
          TaktUTF8ToUnicode(UTF8String(E.Message)));
      on E: Exception do
        Result := ThrowError('Error',
          TaktUTF8ToUnicode(UTF8String(E.Message)));
    end;
  finally
    PopRoots(TempTop - Base);
  end;
end;

function NativeDecideBatch(AArgs: PValue; AArgc: Integer;
  var ARes: TValue): Boolean;
var
  Host: TTaktGocciaHost;
  Base: Integer;
  ItemsSlot: Integer;
  Items: TTaktBatchItemArray;
  BatchResult: TTaktBatchResult;
begin
  Base := TempTop;
  try
    try
      if not LookupCurrentHost(Host) then
        Exit(False);
      if AArgc < 1 then
        Exit(ThrowTypeError('takt.decideBatch requires (items)'));
      if not TaktIsJSArray(AArgs[1]) then
        Exit(ThrowTypeError('items must be an array'));
      if not Host.Budget.Limits.AllowBatch then
        Exit(ThrowError('RangeError',
          'Batch decision calls are disabled by host policy'));

      ItemsSlot := TempTop;
      PushRoot(AArgs[1]);
      if not TaktParseBatchItemsValue(ItemsSlot, Host.Budget.Limits,
        Items) then
        Exit(False);

      BatchResult := Host.Budget.ExecuteBatchOrRaise(Items);
      if not BatchResult.Ok then
        Exit(ThrowError('Error', TaktUTF8ToUnicode(BatchResult.ErrorMessage)));

      ARes := TaktBuildBatchResultValue(BatchResult);
      Result := True;
    except
      on E: ETaktGocciaBudgetError do
        Result := ThrowError('RangeError',
          TaktUTF8ToUnicode(UTF8String(E.Message)));
      on E: Exception do
        Result := ThrowError('Error',
          TaktUTF8ToUnicode(UTF8String(E.Message)));
    end;
  finally
    PopRoots(TempTop - Base);
  end;
end;

function NativeModelInfo(AArgs: PValue; AArgc: Integer;
  var ARes: TValue): Boolean;
var
  Host: TTaktGocciaHost;
begin
  try
    if not LookupCurrentHost(Host) then
      Exit(False);
    ARes := TaktBuildModelInfoValue(Host.Budget.ModelInfo);
    Result := True;
  except
    on E: Exception do
      Result := ThrowError('Error', TaktUTF8ToUnicode(UTF8String(E.Message)));
  end;
end;

function NativeLimits(AArgs: PValue; AArgc: Integer; var ARes: TValue): Boolean;
var
  Host: TTaktGocciaHost;
begin
  try
    if not LookupCurrentHost(Host) then
      Exit(False);
    ARes := TaktBuildLimitsValue(Host.Budget.Limits);
    Result := True;
  except
    on E: Exception do
      Result := ThrowError('Error', TaktUTF8ToUnicode(UTF8String(E.Message)));
  end;
end;

function NativeRemainingCalls(AArgs: PValue; AArgc: Integer;
  var ARes: TValue): Boolean;
var
  Host: TTaktGocciaHost;
begin
  try
    if not LookupCurrentHost(Host) then
      Exit(False);
    ARes := MkInt(Host.Budget.RemainingCalls);
    Result := True;
  except
    on E: Exception do
      Result := ThrowError('Error', TaktUTF8ToUnicode(UTF8String(E.Message)));
  end;
end;

function NativeCallsUsed(AArgs: PValue; AArgc: Integer;
  var ARes: TValue): Boolean;
var
  Host: TTaktGocciaHost;
begin
  try
    if not LookupCurrentHost(Host) then
      Exit(False);
    ARes := MkInt(Host.Budget.CallsUsed);
    Result := True;
  except
    on E: Exception do
      Result := ThrowError('Error', TaktUTF8ToUnicode(UTF8String(E.Message)));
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
  const AHandle: UInt32; out AFuncVal: TValue): Boolean;
var
  FnSlot: Integer;
  FrozenOk: Boolean;
begin
  AFuncVal := VUndefined;
  FnSlot := TempTop;
  PushRoot(NewNativeFunctionData(ASpec.Callback, ASpec.Name, ASpec.Arity,
    AHandle));
  try
    if not SetIntegrityLevel(RootAt(FnSlot), True, FrozenOk) then
      Exit(False);
    AFuncVal := RootAt(FnSlot);
    Result := FrozenOk;
  finally
    PopRoots(TempTop - FnSlot);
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

constructor TTaktGocciaHost.Create(const ADecisionEngine: IDecisionEngine;
  const ALimits: TTaktGocciaLimits);
begin
  inherited Create;
  FBudget := TTaktGocciaBudgetedEngine.Create(ADecisionEngine, ALimits);
  FBudgetRef := FBudget;
  FOwnerThreadId := GetCurrentThreadId;
  FHandle := AllocateHostHandle(Self, FOwnerThreadId);
end;

constructor TTaktGocciaHost.Create(const ADecisionEngine: IDecisionEngine);
begin
  Create(ADecisionEngine, TTaktGocciaLimits.Default);
end;

destructor TTaktGocciaHost.Destroy;
begin
  ReleaseHostHandle(FHandle, Self);
  FHandle := 0;
  FBudgetRef := nil;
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
  FnVal: TValue;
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
          FnVal) then
          Exit(False);
        PushModuleExport(ListSlot, TAKT_HOST_METHODS[I].Name, FnVal);
      end;

      AExportList := RootAt(ListSlot);
      Result := True;
    except
      on E: Exception do
        Result := ThrowError('Error',
          TaktUTF8ToUnicode(UTF8String(E.Message)));
    end;
  finally
    PopRoots(TempTop - Base);
  end;
end;

function TTaktGocciaHost.BuildNamespaceValue(out AValue: TValue): Boolean;
var
  Base: Integer;
  ObjSlot: Integer;
  FnVal: TValue;
  FrozenOk: Boolean;
  I: Integer;
begin
  AValue := VUndefined;
  Base := TempTop;
  try
    ObjSlot := TempTop;
    PushRoot(MkPtr(NewPlainObject(ObjectProto, Length(TAKT_HOST_METHODS) + 1)));

    TaktSetOwnStringProp(ObjSlot, 'version', TAKT_VERSION);
    for I := 0 to High(TAKT_HOST_METHODS) do
    begin
      if not CreateFrozenNativeMethod(TAKT_HOST_METHODS[I], FHandle,
        FnVal) then
        Exit(False);
      TaktSetOwnProp(ObjSlot, TAKT_HOST_METHODS[I].Name, FnVal);
    end;

    if not SetIntegrityLevel(RootAt(ObjSlot), True, FrozenOk) then
      Exit(False);
    AValue := RootAt(ObjSlot);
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
  ObjVal: TValue;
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
    if not BuildNamespaceValue(ObjVal) then
    begin
      Pending := VUndefined;
      AError := 'Failed to construct frozen takt global namespace';
      Exit(False);
    end;
    PushRoot(ObjVal);
    if not InjectGlobalBinding(AGlobalName, RootAt(Base)) then
    begin
      Pending := VUndefined;
      AError := 'Failed to inject global binding "' + AGlobalName + '"';
      Exit(False);
    end;
    Result := True;
  finally
    PopRoots(TempTop - Base);
  end;
end;

initialization
  HostSlotsLock := TCriticalSection.Create;

finalization
  HostSlotsLock.Free;

end.
