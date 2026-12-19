unit Takt.CABI;

{$I Takt.Shared.inc}

interface

const
  TAKT_CABI_VERSION: PAnsiChar = '0.1.0';
  TAKT_CABI_BACKEND_AUTO = 0;
  TAKT_CABI_BACKEND_METAL = 1;
  TAKT_CABI_BACKEND_CPU = 2;

type
  PTaktModelHandle = Pointer;
  PTaktEngineHandle = Pointer;

function TaktCABIVersion: PAnsiChar; cdecl;
function TaktCABILastError: PAnsiChar; cdecl;
procedure TaktCABIFreeString(AText: PAnsiChar); cdecl;

function TaktCABIModelLoadFile(APath: PAnsiChar; ABackend: Int32;
  AExpectedSHA256: PAnsiChar): PTaktModelHandle; cdecl;
function TaktCABIModelLoadReference: PTaktModelHandle; cdecl;
function TaktCABIModelInfoJSON(AModel: PTaktModelHandle): PAnsiChar; cdecl;
function TaktCABIModelIsLoaded(AModel: PTaktModelHandle): Int32; cdecl;
procedure TaktCABIModelUnload(AModel: PTaktModelHandle); cdecl;
procedure TaktCABIModelFree(AModel: PTaktModelHandle); cdecl;

function TaktCABIEngineCreate(AModel: PTaktModelHandle): PTaktEngineHandle; cdecl;
function TaktCABIEngineDecideJSON(AEngine: PTaktEngineHandle;
  ARequestJSON: PAnsiChar): PAnsiChar; cdecl;
function TaktCABIEngineDecideBatchJSON(AEngine: PTaktEngineHandle;
  ARequestJSON: PAnsiChar): PAnsiChar; cdecl;
procedure TaktCABIEngineFree(AEngine: PTaktEngineHandle); cdecl;

implementation

uses
  SysUtils,

  Takt.Engine,
  Takt.JSON,
  Takt.Laya,
  Takt.Reference;

const
  MODEL_HANDLE_MAGIC = UInt32($544B4D44);
  ENGINE_HANDLE_MAGIC = UInt32($544B454E);
  EMPTY_CSTRING: AnsiChar = #0;

type
  TTaktModelBox = record
    Magic: UInt32;
    Model: ITaktModel;
  end;
  PTaktModelBox = ^TTaktModelBox;

  TTaktEngineBox = record
    Magic: UInt32;
    Engine: IDecisionEngine;
  end;
  PTaktEngineBox = ^TTaktEngineBox;

threadvar
  ThreadLastError: UTF8String;

procedure ClearLastError; inline;
begin
  ThreadLastError := '';
end;

procedure SetLastError(const AMessage: UTF8String);
begin
  ThreadLastError := AMessage;
end;

function AllocateCString(const AText: UTF8String): PAnsiChar;
var
  ByteCount: SizeInt;
begin
  ByteCount := Length(AText);
  GetMem(Result, ByteCount + 1);
  if ByteCount > 0 then
    Move(AText[1], Result^, ByteCount);
  Result[ByteCount] := #0;
end;

function ReadCString(const AText: PAnsiChar): UTF8String;
begin
  if AText = nil then
    Result := ''
  else
    Result := UTF8String(AText);
end;

function TryDecodeBackend(const ABackend: Int32;
  out AResult: TTaktLayaBackend): Boolean;
begin
  case ABackend of
    TAKT_CABI_BACKEND_AUTO:
      begin
        AResult := tlbAuto;
        Result := True;
      end;
    TAKT_CABI_BACKEND_METAL:
      begin
        AResult := tlbMetal;
        Result := True;
      end;
    TAKT_CABI_BACKEND_CPU:
      begin
        AResult := tlbCPU;
        Result := True;
      end;
  else
    begin
      AResult := tlbAuto;
      Result := False;
    end;
  end;
end;

function TryResolveModelBox(const AHandle: PTaktModelHandle;
  out ABox: PTaktModelBox): Boolean;
begin
  ABox := nil;
  if AHandle = nil then
  begin
    SetLastError('Model handle is NULL');
    Exit(False);
  end;
  ABox := PTaktModelBox(AHandle);
  if (ABox^.Magic <> MODEL_HANDLE_MAGIC) or (ABox^.Model = nil) then
  begin
    ABox := nil;
    SetLastError('Invalid model handle');
    Exit(False);
  end;
  Result := True;
end;

function TryResolveEngineBox(const AHandle: PTaktEngineHandle;
  out ABox: PTaktEngineBox): Boolean;
begin
  ABox := nil;
  if AHandle = nil then
  begin
    SetLastError('Engine handle is NULL');
    Exit(False);
  end;
  ABox := PTaktEngineBox(AHandle);
  if (ABox^.Magic <> ENGINE_HANDLE_MAGIC) or (ABox^.Engine = nil) then
  begin
    ABox := nil;
    SetLastError('Invalid engine handle');
    Exit(False);
  end;
  Result := True;
end;

function WrapModel(const AModel: ITaktModel): PTaktModelHandle;
var
  Box: PTaktModelBox;
begin
  New(Box);
  Box^.Magic := MODEL_HANDLE_MAGIC;
  Box^.Model := AModel;
  Result := Box;
end;

function TaktCABIVersion: PAnsiChar; cdecl;
begin
  Result := TAKT_CABI_VERSION;
end;

function TaktCABILastError: PAnsiChar; cdecl;
begin
  if Length(ThreadLastError) = 0 then
    Result := @EMPTY_CSTRING
  else
    Result := PAnsiChar(ThreadLastError);
end;

procedure TaktCABIFreeString(AText: PAnsiChar); cdecl;
begin
  if AText <> nil then
    FreeMem(AText);
end;

function TaktCABIModelLoadFile(APath: PAnsiChar; ABackend: Int32;
  AExpectedSHA256: PAnsiChar): PTaktModelHandle; cdecl;
var
  FilePath: string;
  Backend: TTaktLayaBackend;
  ExpectedHash: UTF8String;
  Model: ITaktModel;
begin
  Result := nil;
  ClearLastError;
  try
    if (APath = nil) or (APath^ = #0) then
    begin
      SetLastError('Model file path must not be empty');
      Exit;
    end;
    if not TryDecodeBackend(ABackend, Backend) then
    begin
      SetLastError(UTF8String(Format(
        'Invalid backend value %d (expected 0=auto, 1=metal, 2=cpu)',
        [ABackend])));
      Exit;
    end;
    FilePath := string(ReadCString(APath));
    ExpectedHash := ReadCString(AExpectedSHA256);
    Model := TaktLoadLayaModel(FilePath, Backend, ExpectedHash);
    Result := WrapModel(Model);
  except
    on Error: Exception do
      SetLastError(UTF8String(Error.Message));
  end;
end;

function TaktCABIModelLoadReference: PTaktModelHandle; cdecl;
var
  Model: ITaktModel;
begin
  Result := nil;
  ClearLastError;
  try
    Model := TTaktReferenceModel.Create;
    Result := WrapModel(Model);
  except
    on Error: Exception do
      SetLastError(UTF8String(Error.Message));
  end;
end;

function TaktCABIModelInfoJSON(AModel: PTaktModelHandle): PAnsiChar; cdecl;
var
  Box: PTaktModelBox;
  InfoJSON: UTF8String;
begin
  Result := nil;
  ClearLastError;
  try
    if not TryResolveModelBox(AModel, Box) then
      Exit;
    InfoJSON := TaktModelInfoToJSON(Box^.Model.Info);
    Result := AllocateCString(InfoJSON);
  except
    on Error: Exception do
      SetLastError(UTF8String(Error.Message));
  end;
end;

function TaktCABIModelIsLoaded(AModel: PTaktModelHandle): Int32; cdecl;
var
  Box: PTaktModelBox;
begin
  Result := 0;
  ClearLastError;
  try
    if not TryResolveModelBox(AModel, Box) then
      Exit;
    if Box^.Model.IsLoaded then
      Result := 1;
  except
    on Error: Exception do
      SetLastError(UTF8String(Error.Message));
  end;
end;

procedure TaktCABIModelUnload(AModel: PTaktModelHandle); cdecl;
var
  Box: PTaktModelBox;
begin
  ClearLastError;
  if AModel = nil then
    Exit;
  try
    if not TryResolveModelBox(AModel, Box) then
      Exit;
    Box^.Model.Unload;
  except
    on Error: Exception do
      SetLastError(UTF8String(Error.Message));
  end;
end;

procedure TaktCABIModelFree(AModel: PTaktModelHandle); cdecl;
var
  Box: PTaktModelBox;
begin
  ClearLastError;
  if AModel = nil then
    Exit;
  try
    if not TryResolveModelBox(AModel, Box) then
      Exit;
    Box^.Magic := 0;
    Box^.Model := nil;
    Dispose(Box);
  except
    on Error: Exception do
      SetLastError(UTF8String(Error.Message));
  end;
end;

function TaktCABIEngineCreate(AModel: PTaktModelHandle): PTaktEngineHandle; cdecl;
var
  ModelBox: PTaktModelBox;
  EngineBox: PTaktEngineBox;
  Engine: IDecisionEngine;
begin
  Result := nil;
  ClearLastError;
  try
    if not TryResolveModelBox(AModel, ModelBox) then
      Exit;
    Engine := ModelBox^.Model.CreateEngine;
    New(EngineBox);
    EngineBox^.Magic := ENGINE_HANDLE_MAGIC;
    EngineBox^.Engine := Engine;
    Result := EngineBox;
  except
    on Error: Exception do
      SetLastError(UTF8String(Error.Message));
  end;
end;

function TaktCABIEngineDecideJSON(AEngine: PTaktEngineHandle;
  ARequestJSON: PAnsiChar): PAnsiChar; cdecl;
var
  Box: PTaktEngineBox;
  RequestText: UTF8String;
  State: UTF8String;
  Questions: TTaktQuestionArray;
  ParseError: UTF8String;
  DecisionResult: TTaktDecisionResult;
begin
  Result := nil;
  ClearLastError;
  try
    if not TryResolveEngineBox(AEngine, Box) then
      Exit;
    if ARequestJSON = nil then
    begin
      SetLastError('Request JSON is NULL');
      Exit;
    end;
    RequestText := ReadCString(ARequestJSON);
    if not TaktParseDecideRequestJSON(RequestText, State, Questions,
      ParseError) then
    begin
      SetLastError(ParseError);
      Exit;
    end;
    DecisionResult := Box^.Engine.Decide(State, Questions);
    if not DecisionResult.Ok then
      SetLastError(DecisionResult.ErrorMessage);
    Result := AllocateCString(TaktDecisionResultToJSON(DecisionResult));
  except
    on Error: Exception do
      SetLastError(UTF8String(Error.Message));
  end;
end;

function TaktCABIEngineDecideBatchJSON(AEngine: PTaktEngineHandle;
  ARequestJSON: PAnsiChar): PAnsiChar; cdecl;
var
  Box: PTaktEngineBox;
  RequestText: UTF8String;
  Items: TTaktBatchItemArray;
  ParseError: UTF8String;
  BatchResult: TTaktBatchResult;
begin
  Result := nil;
  ClearLastError;
  try
    if not TryResolveEngineBox(AEngine, Box) then
      Exit;
    if ARequestJSON = nil then
    begin
      SetLastError('Batch request JSON is NULL');
      Exit;
    end;
    RequestText := ReadCString(ARequestJSON);
    if not TaktParseBatchRequestJSON(RequestText, Items, ParseError) then
    begin
      SetLastError(ParseError);
      Exit;
    end;
    BatchResult := Box^.Engine.DecideBatch(Items);
    if not BatchResult.Ok then
      SetLastError(BatchResult.ErrorMessage);
    Result := AllocateCString(TaktBatchResultToJSON(BatchResult));
  except
    on Error: Exception do
      SetLastError(UTF8String(Error.Message));
  end;
end;

procedure TaktCABIEngineFree(AEngine: PTaktEngineHandle); cdecl;
var
  Box: PTaktEngineBox;
begin
  ClearLastError;
  if AEngine = nil then
    Exit;
  try
    if not TryResolveEngineBox(AEngine, Box) then
      Exit;
    Box^.Magic := 0;
    Box^.Engine := nil;
    Dispose(Box);
  except
    on Error: Exception do
      SetLastError(UTF8String(Error.Message));
  end;
end;

end.
