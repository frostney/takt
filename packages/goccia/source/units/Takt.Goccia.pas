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
    FSlotId: UInt32;
    function BuildNativeModule(var AExportList: TValue): Boolean;
    function BuildNamespaceValue(out AValue: TValue): Boolean;
  public
    constructor Create(const ADecisionEngine: IDecisionEngine;
      const ALimits: TTaktGocciaLimits); overload;
    constructor Create(const ADecisionEngine: IDecisionEngine); overload;
    destructor Destroy; override;

    { Registers a lazy native module (default 'host:takt') on AEngine.
      Keep this host alive until AEngine is destroyed. }
    function RegisterModule(const AEngine: TGocciaEngine;
      out AError: UnicodeString;
      const ASpecifier: UnicodeString =
        TAKT_GOCCIA_DEFAULT_MODULE_SPECIFIER): Boolean;

    { Installs a frozen global object (default 'takt') on AEngine for
      script-mode callers. Calls AEngine.PrepareHost if needed. }
    function RegisterGlobal(const AEngine: TGocciaEngine;
      out AError: UnicodeString;
      const AGlobalName: UnicodeString =
        TAKT_GOCCIA_DEFAULT_GLOBAL_NAME): Boolean;

    procedure ResetCallCount;

    property Budget: TTaktGocciaBudgetedEngine read FBudget;
  end;

implementation

uses
  SysUtils,

  Takt.Goccia.Marshaling,

  Goccia.ObjModel,
  Goccia.VM;

const
  MAX_HOST_SLOTS = 256;

type
  TTaktMethodSpec = record
    Name: UnicodeString;
    Callback: TNativeFn;
    Arity: Integer;
  end;

threadvar
  ThreadHostSlots: array[1..MAX_HOST_SLOTS] of TTaktGocciaHost;

function AllocateHostSlot(const AHost: TTaktGocciaHost): UInt32;
var
  I: Integer;
begin
  for I := 1 to MAX_HOST_SLOTS do
    if ThreadHostSlots[I] = nil then
    begin
      ThreadHostSlots[I] := AHost;
      Exit(UInt32(I));
    end;
  raise Exception.Create('Too many active TTaktGocciaHost instances on thread');
end;

procedure ReleaseHostSlot(const ASlotId: UInt32; const AHost: TTaktGocciaHost);
begin
  if (ASlotId >= 1) and (ASlotId <= MAX_HOST_SLOTS) and
    (ThreadHostSlots[ASlotId] = AHost) then
    ThreadHostSlots[ASlotId] := nil;
end;

function LookupCurrentHost(out AHost: TTaktGocciaHost): Boolean;
begin
  AHost := nil;
  if (NativeData >= 1) and (NativeData <= MAX_HOST_SLOTS) then
    AHost := ThreadHostSlots[NativeData];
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
  if not LookupCurrentHost(Host) then
    Exit(False);
  if AArgc < 2 then
    Exit(ThrowTypeError('takt.decide requires (state, questions)'));

  Base := TempTop;
  try
    if not TaktRequireStringValue(AArgs[1], 'state', State) then
      Exit(False);
    QuestionsSlot := TempTop;
    PushRoot(AArgs[2]);
    if not TaktParseQuestionsValue(QuestionsSlot, Host.Budget.Limits,
      Questions) then
      Exit(False);

    try
      Decision := Host.Budget.ExecuteDecideOrRaise(State, Questions);
    except
      on E: ETaktGocciaBudgetError do
        Exit(ThrowError('RangeError',
          TaktUTF8ToUnicode(UTF8String(E.Message))));
      on E: Exception do
        Exit(ThrowError('Error', TaktUTF8ToUnicode(UTF8String(E.Message))));
    end;

    if not Decision.Ok then
      Exit(ThrowError('Error', TaktUTF8ToUnicode(Decision.ErrorMessage)));

    ARes := TaktBuildDecisionResultValue(Decision);
    Result := True;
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
  if not LookupCurrentHost(Host) then
    Exit(False);
  if AArgc < 1 then
    Exit(ThrowTypeError('takt.decideBatch requires (items)'));
  if not TaktIsJSArray(AArgs[1]) then
    Exit(ThrowTypeError('items must be an array'));
  if not Host.Budget.Limits.AllowBatch then
    Exit(ThrowError('RangeError',
      'Batch decision calls are disabled by host policy'));

  Base := TempTop;
  try
    ItemsSlot := TempTop;
    PushRoot(AArgs[1]);
    if not TaktParseBatchItemsValue(ItemsSlot, Host.Budget.Limits, Items) then
      Exit(False);

    try
      BatchResult := Host.Budget.ExecuteBatchOrRaise(Items);
    except
      on E: ETaktGocciaBudgetError do
        Exit(ThrowError('RangeError',
          TaktUTF8ToUnicode(UTF8String(E.Message))));
      on E: Exception do
        Exit(ThrowError('Error', TaktUTF8ToUnicode(UTF8String(E.Message))));
    end;

    if not BatchResult.Ok then
      Exit(ThrowError('Error', TaktUTF8ToUnicode(BatchResult.ErrorMessage)));

    ARes := TaktBuildBatchResultValue(BatchResult);
    Result := True;
  finally
    PopRoots(TempTop - Base);
  end;
end;

function NativeModelInfo(AArgs: PValue; AArgc: Integer;
  var ARes: TValue): Boolean;
var
  Host: TTaktGocciaHost;
begin
  if not LookupCurrentHost(Host) then
    Exit(False);
  try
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
  if not LookupCurrentHost(Host) then
    Exit(False);
  ARes := TaktBuildLimitsValue(Host.Budget.Limits);
  Result := True;
end;

function NativeRemainingCalls(AArgs: PValue; AArgc: Integer;
  var ARes: TValue): Boolean;
var
  Host: TTaktGocciaHost;
begin
  if not LookupCurrentHost(Host) then
    Exit(False);
  ARes := MkInt(Host.Budget.RemainingCalls);
  Result := True;
end;

function NativeCallsUsed(AArgs: PValue; AArgc: Integer;
  var ARes: TValue): Boolean;
var
  Host: TTaktGocciaHost;
begin
  if not LookupCurrentHost(Host) then
    Exit(False);
  ARes := MkInt(Host.Budget.CallsUsed);
  Result := True;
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
  FSlotId := AllocateHostSlot(Self);
end;

constructor TTaktGocciaHost.Create(const ADecisionEngine: IDecisionEngine);
begin
  Create(ADecisionEngine, TTaktGocciaLimits.Default);
end;

destructor TTaktGocciaHost.Destroy;
begin
  ReleaseHostSlot(FSlotId, Self);
  FSlotId := 0;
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
  I: Integer;
begin
  Base := TempTop;
  try
    ListSlot := TempTop;
    PushRoot(MkPtr(NewArray(0, (Length(TAKT_HOST_METHODS) + 1) * 2)));

    PushModuleExport(ListSlot, 'version',
      StrFromUnicode(TaktUTF8ToUnicode(TAKT_VERSION)));
    for I := 0 to High(TAKT_HOST_METHODS) do
      PushModuleExport(ListSlot, TAKT_HOST_METHODS[I].Name,
        NewNativeFunctionData(TAKT_HOST_METHODS[I].Callback,
          TAKT_HOST_METHODS[I].Name, TAKT_HOST_METHODS[I].Arity, FSlotId));

    AExportList := RootAt(ListSlot);
    Result := True;
  finally
    PopRoots(TempTop - Base);
  end;
end;

function TTaktGocciaHost.BuildNamespaceValue(out AValue: TValue): Boolean;
var
  Base: Integer;
  ObjSlot: Integer;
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
      TaktSetOwnProp(ObjSlot, TAKT_HOST_METHODS[I].Name,
        NewNativeFunctionData(TAKT_HOST_METHODS[I].Callback,
          TAKT_HOST_METHODS[I].Name, TAKT_HOST_METHODS[I].Arity, FSlotId));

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

end.
