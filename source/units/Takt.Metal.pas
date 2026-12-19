unit Takt.Metal;

{$I Takt.Shared.inc}

interface

type
  TMTLSize = record
    Width: NativeUInt;
    Height: NativeUInt;
    Depth: NativeUInt;
  end;

  TTaktMetalBuffer = Pointer;
  TTaktMetalPipeline = Pointer;
  TTaktMetalCommandBuffer = Pointer;
  TTaktMetalComputeEncoder = Pointer;

  TTaktMetalContext = class
  private
    FDevice: Pointer;
    FCommandQueue: Pointer;
    FLibrary: Pointer;
    FDequantPipeline: TTaktMetalPipeline;
    FEmbedNormPipeline: TTaktMetalPipeline;
    FLayerNormPipeline: TTaktMetalPipeline;
    FBiasResidualReLUPipeline: TTaktMetalPipeline;
    FSplitQKVRoPEPipeline: TTaktMetalPipeline;
    FOnlineAttentionPipeline: TTaktMetalPipeline;
    FGeGLUPipeline: TTaktMetalPipeline;
    function CreatePipeline(const AFunctionName: UTF8String): TTaktMetalPipeline;
    procedure EncodeMPSMatrixMultiplyF16(
      const ACommandBuffer: TTaktMetalCommandBuffer;
      const AInputBuffer, AWeightF16Buffer, AOutputBuffer: TTaktMetalBuffer;
      const ARows, AInnerDimension, AOutputColumns: NativeUInt);
    procedure EncodeDequantQ8ToF16(
      const ACommandBuffer: TTaktMetalCommandBuffer;
      const ASourceQ8Buffer, ADestinationF16Buffer: TTaktMetalBuffer;
      const AElementCount: UInt32);
  public
    constructor Create;
    destructor Destroy; override;

    class function IsAvailable: Boolean; static;

    function BeginAutoreleasePool: Pointer;
    procedure EndAutoreleasePool(const APool: Pointer);

    function CreateBuffer(const AByteLength: NativeUInt): TTaktMetalBuffer;
    function CreateBufferWithBytes(const AData: Pointer;
      const AByteLength: NativeUInt): TTaktMetalBuffer;
    function BufferContents(const ABuffer: TTaktMetalBuffer): Pointer;
    procedure ReleaseObject(const AObject: Pointer);

    function BeginCommandBuffer: TTaktMetalCommandBuffer;
    procedure CommitAndWait(const ACommandBuffer: TTaktMetalCommandBuffer);

    function BeginComputeEncoder(
      const ACommandBuffer: TTaktMetalCommandBuffer): TTaktMetalComputeEncoder;
    procedure EndComputeEncoder(const AEncoder: TTaktMetalComputeEncoder);
    procedure SetComputePipeline(const AEncoder: TTaktMetalComputeEncoder;
      const APipeline: TTaktMetalPipeline);
    procedure SetComputeBuffer(const AEncoder: TTaktMetalComputeEncoder;
      const ABuffer: TTaktMetalBuffer; const AOffset, AIndex: NativeUInt);
    procedure SetComputeBytes(const AEncoder: TTaktMetalComputeEncoder;
      const ABytes: Pointer; const ALength, AIndex: NativeUInt);
    procedure DispatchThreadgroups(const AEncoder: TTaktMetalComputeEncoder;
      const AGridGroups, AThreadsPerGroup: TMTLSize);
    procedure DispatchThreads(const AEncoder: TTaktMetalComputeEncoder;
      const ATotalThreads, AThreadsPerGroup: TMTLSize);

    procedure EncodeLinearF16OrQ8(
      const ACommandBuffer: TTaktMetalCommandBuffer;
      const AInputBuffer, AWeightBuffer: TTaktMetalBuffer;
      const AIsQ8: Boolean;
      const AScratchWeightF16Buffer, AOutputBuffer: TTaktMetalBuffer;
      const ARows, AInnerDimension, AOutputColumns: NativeUInt);

    property EmbedNormPipeline: TTaktMetalPipeline read FEmbedNormPipeline;
    property LayerNormPipeline: TTaktMetalPipeline read FLayerNormPipeline;
    property BiasResidualReLUPipeline: TTaktMetalPipeline
      read FBiasResidualReLUPipeline;
    property SplitQKVRoPEPipeline: TTaktMetalPipeline
      read FSplitQKVRoPEPipeline;
    property OnlineAttentionPipeline: TTaktMetalPipeline
      read FOnlineAttentionPipeline;
    property GeGLUPipeline: TTaktMetalPipeline read FGeGLUPipeline;
  end;

function TaktMTLSizeMake(const AWidth: NativeUInt;
  const AHeight: NativeUInt = 1; const ADepth: NativeUInt = 1): TMTLSize; inline;

implementation

uses
  Math,
  SysUtils,

  Takt.Metal.Shaders;

function TaktMTLSizeMake(const AWidth, AHeight, ADepth: NativeUInt): TMTLSize;
begin
  Result.Width := AWidth;
  Result.Height := AHeight;
  Result.Depth := ADepth;
end;

{$IFDEF DARWIN}
{$linkframework Foundation}
{$linkframework Metal}
{$linkframework MetalPerformanceShaders}

const
  MTL_RESOURCE_STORAGE_MODE_SHARED = NativeUInt(0);
  MTL_COMMAND_BUFFER_STATUS_COMPLETED = NativeUInt(4);
  MPS_DATA_TYPE_FLOAT16 = UInt32($10000010);

function GetObjectiveCClass(AName: PAnsiChar): Pointer; cdecl;
  external name 'objc_getClass';
function RegisterSelectorName(AName: PAnsiChar): Pointer; cdecl;
  external name 'sel_registerName';
function MTLCreateSystemDefaultDevice: Pointer; cdecl;
  external name 'MTLCreateSystemDefaultDevice';

function SendPointer(ATarget, ASelector: Pointer): Pointer; cdecl;
  external name 'objc_msgSend';
function SendNativeUInt(ATarget, ASelector: Pointer): NativeUInt; cdecl;
  external name 'objc_msgSend';
procedure SendVoid(ATarget, ASelector: Pointer); cdecl;
  external name 'objc_msgSend';
function SendPointerArgument(ATarget, ASelector,
  AArgument: Pointer): Pointer; cdecl;
  external name 'objc_msgSend';
function SendPointerTwoUInts(ATarget, ASelector: Pointer;
  AFirstValue, ASecondValue: NativeUInt): Pointer; cdecl;
  external name 'objc_msgSend';
function SendPointerArgumentTwoUInts(ATarget, ASelector,
  AFirstArgument: Pointer; ASecondValue, AThirdValue: NativeUInt): Pointer; cdecl;
  external name 'objc_msgSend';
function SendPointerThreeArguments(ATarget, ASelector, AFirstArgument,
  ASecondArgument, AThirdArgument: Pointer): Pointer; cdecl;
  external name 'objc_msgSend';
function SendPointerTwoArguments(ATarget, ASelector, AFirstArgument,
  ASecondArgument: Pointer): Pointer; cdecl;
  external name 'objc_msgSend';
function SendPointerArgumentUIntArgument(ATarget, ASelector,
  AFirstArgument: Pointer; ASecondValue: NativeUInt;
  AThirdArgument: Pointer): Pointer; cdecl;
  external name 'objc_msgSend';
function SendMatrixDescriptor(ATarget, ASelector: Pointer;
  ARows, AColumns, ARowBytes: NativeUInt; ADataType: UInt32): Pointer; cdecl;
  external name 'objc_msgSend';
function SendMPSMatrixMultiplyInit(ATarget, ASelector, ADevice: Pointer;
  ATransposeLeft, ATransposeRight: Byte;
  AResultRows, AResultColumns, AInteriorColumns: NativeUInt;
  AAlpha, ABeta: Double): Pointer; cdecl;
  external name 'objc_msgSend';
procedure SendVoidArgument(ATarget, ASelector, AArgument: Pointer); cdecl;
  external name 'objc_msgSend';
procedure SendVoidArgumentTwoUInts(ATarget, ASelector, AFirstArgument: Pointer;
  ASecondValue, AThirdValue: NativeUInt); cdecl;
  external name 'objc_msgSend';
procedure SendVoidTwoSizes(ATarget, ASelector: Pointer;
  AGridSize, AThreadgroupSize: TMTLSize); cdecl;
  external name 'objc_msgSend';
procedure SendVoidFourArguments(ATarget, ASelector, AFirstArgument,
  ASecondArgument, AThirdArgument, AFourthArgument: Pointer); cdecl;
  external name 'objc_msgSend';
function SendPAnsiChar(ATarget, ASelector: Pointer): PAnsiChar; cdecl;
  external name 'objc_msgSend';

{ Temporarily mask hardware FPU exception traps around Apple Metal/MPS calls
  while leaving the embedding host's floating-point control register untouched.
  On AArch64, read/write FPCR directly because FPC's RTL software shadow mask
  is not synchronized with host FPCR inside dlopen'd shared libraries. }
{$IFDEF CPUAARCH64}
type
  TMetalFPUState = UInt64;

const
  AARCH64_FPCR_TRAP_BITS = UInt64($9F00);

function ReadHardwareFPCR: UInt64; assembler; nostackframe;
asm
  mrs x0, fpcr
end;

procedure WriteHardwareFPCR(AValue: UInt64); assembler; nostackframe;
asm
  msr fpcr, x0
end;

function EnterMetalFPUMask: TMetalFPUState; inline;
begin
  Result := ReadHardwareFPCR;
  if (Result and AARCH64_FPCR_TRAP_BITS) <> 0 then
    WriteHardwareFPCR(Result and not AARCH64_FPCR_TRAP_BITS);
end;

procedure LeaveMetalFPUMask(const ASavedState: TMetalFPUState); inline;
begin
  if ReadHardwareFPCR <> ASavedState then
    WriteHardwareFPCR(ASavedState);
end;
{$ELSE}
type
  TMetalFPUState = TFPUExceptionMask;

function EnterMetalFPUMask: TMetalFPUState; inline;
begin
  Result := GetExceptionMask;
  SetExceptionMask([exInvalidOp, exDenormalized, exZeroDivide, exOverflow,
    exUnderflow, exPrecision]);
end;

procedure LeaveMetalFPUMask(const ASavedState: TMetalFPUState); inline;
begin
  SetExceptionMask(ASavedState);
end;
{$ENDIF}

function MakeNSString(const AText: UTF8String): Pointer;
var
  NSStringClass: Pointer;
begin
  NSStringClass := GetObjectiveCClass('NSString');
  Result := SendPointerArgument(NSStringClass,
    RegisterSelectorName('stringWithUTF8String:'), PAnsiChar(AText));
end;

function DescribeNSError(const AError: Pointer): string;
var
  DescriptionObject: Pointer;
  UTF8Pointer: PAnsiChar;
begin
  if AError = nil then
    Exit('unknown Metal error');
  DescriptionObject := SendPointer(AError,
    RegisterSelectorName('localizedDescription'));
  if DescriptionObject = nil then
    Exit('unknown Metal error');
  UTF8Pointer := SendPAnsiChar(DescriptionObject,
    RegisterSelectorName('UTF8String'));
  if UTF8Pointer = nil then
    Exit('unknown Metal error');
  Result := string(UTF8Pointer);
end;

class function TTaktMetalContext.IsAvailable: Boolean;
var
  SavedMask: TMetalFPUState;
  Device: Pointer;
begin
  SavedMask := EnterMetalFPUMask;
  try
    Device := MTLCreateSystemDefaultDevice;
    Result := Device <> nil;
    if Device <> nil then
      SendVoid(Device, RegisterSelectorName('release'));
  finally
    LeaveMetalFPUMask(SavedMask);
  end;
end;

function TTaktMetalContext.BeginAutoreleasePool: Pointer;
var
  PoolClass: Pointer;
begin
  PoolClass := GetObjectiveCClass('NSAutoreleasePool');
  Result := SendPointer(SendPointer(PoolClass, RegisterSelectorName('alloc')),
    RegisterSelectorName('init'));
end;

procedure TTaktMetalContext.EndAutoreleasePool(const APool: Pointer);
begin
  if APool <> nil then
    SendVoid(APool, RegisterSelectorName('release'));
end;

function TTaktMetalContext.CreatePipeline(
  const AFunctionName: UTF8String): TTaktMetalPipeline;
var
  NameString: Pointer;
  FunctionObject: Pointer;
  ErrorObject: Pointer;
begin
  NameString := MakeNSString(AFunctionName);
  FunctionObject := SendPointerArgument(FLibrary,
    RegisterSelectorName('newFunctionWithName:'), NameString);
  if FunctionObject = nil then
    raise Exception.CreateFmt('Metal shader function "%s" not found',
      [string(AFunctionName)]);
  try
    ErrorObject := nil;
    Result := SendPointerTwoArguments(FDevice,
      RegisterSelectorName('newComputePipelineStateWithFunction:error:'),
      FunctionObject, @ErrorObject);
    if Result = nil then
      raise Exception.CreateFmt('Metal pipeline "%s" failed: %s',
        [string(AFunctionName), DescribeNSError(ErrorObject)]);
  finally
    SendVoid(FunctionObject, RegisterSelectorName('release'));
  end;
end;

constructor TTaktMetalContext.Create;
var
  SavedMask: TMetalFPUState;
  Pool: Pointer;
  SourceString: Pointer;
  ErrorObject: Pointer;
begin
  inherited Create;
  SavedMask := EnterMetalFPUMask;
  try
    Pool := BeginAutoreleasePool;
    try
      FDevice := MTLCreateSystemDefaultDevice;
      if FDevice = nil then
        raise Exception.Create('No Metal device available');

      FCommandQueue := SendPointer(FDevice,
        RegisterSelectorName('newCommandQueue'));
      if FCommandQueue = nil then
        raise Exception.Create('Failed to create Metal command queue');

      SourceString := MakeNSString(TaktMetalShaderSource);
      ErrorObject := nil;
      FLibrary := SendPointerThreeArguments(FDevice,
        RegisterSelectorName('newLibraryWithSource:options:error:'),
        SourceString, nil, @ErrorObject);
      if FLibrary = nil then
        raise Exception.Create('Metal shader compilation failed: ' +
          DescribeNSError(ErrorObject));

      FDequantPipeline := CreatePipeline('dequant_q8_0_to_f16');
      FEmbedNormPipeline := CreatePipeline('embed_and_norm');
      FLayerNormPipeline := CreatePipeline('layernorm_f16');
      FBiasResidualReLUPipeline := CreatePipeline('bias_res_relu_f16');
      FSplitQKVRoPEPipeline := CreatePipeline('split_qkv_rope_f16');
      FOnlineAttentionPipeline := CreatePipeline('online_attention_f16');
      FGeGLUPipeline := CreatePipeline('geglu_f16');
    finally
      EndAutoreleasePool(Pool);
    end;
  finally
    LeaveMetalFPUMask(SavedMask);
  end;
end;

destructor TTaktMetalContext.Destroy;
begin
  ReleaseObject(FGeGLUPipeline);
  ReleaseObject(FOnlineAttentionPipeline);
  ReleaseObject(FSplitQKVRoPEPipeline);
  ReleaseObject(FBiasResidualReLUPipeline);
  ReleaseObject(FLayerNormPipeline);
  ReleaseObject(FEmbedNormPipeline);
  ReleaseObject(FDequantPipeline);
  ReleaseObject(FLibrary);
  ReleaseObject(FCommandQueue);
  ReleaseObject(FDevice);
  inherited Destroy;
end;

function TTaktMetalContext.CreateBuffer(
  const AByteLength: NativeUInt): TTaktMetalBuffer;
var
  SavedMask: TMetalFPUState;
  ActualLength: NativeUInt;
begin
  if AByteLength = 0 then
    ActualLength := 16
  else
    ActualLength := AByteLength;
  SavedMask := EnterMetalFPUMask;
  try
    Result := SendPointerTwoUInts(FDevice,
      RegisterSelectorName('newBufferWithLength:options:'),
      ActualLength, MTL_RESOURCE_STORAGE_MODE_SHARED);
  finally
    LeaveMetalFPUMask(SavedMask);
  end;
  if Result = nil then
    raise Exception.CreateFmt('Failed to allocate Metal buffer (%d bytes)',
      [ActualLength]);
end;

function TTaktMetalContext.CreateBufferWithBytes(const AData: Pointer;
  const AByteLength: NativeUInt): TTaktMetalBuffer;
var
  SavedMask: TMetalFPUState;
begin
  if (AData = nil) or (AByteLength = 0) then
    Exit(CreateBuffer(16));
  SavedMask := EnterMetalFPUMask;
  try
    Result := SendPointerArgumentTwoUInts(FDevice,
      RegisterSelectorName('newBufferWithBytes:length:options:'),
      AData, AByteLength, MTL_RESOURCE_STORAGE_MODE_SHARED);
  finally
    LeaveMetalFPUMask(SavedMask);
  end;
  if Result = nil then
    raise Exception.CreateFmt('Failed to upload Metal buffer (%d bytes)',
      [AByteLength]);
end;

function TTaktMetalContext.BufferContents(
  const ABuffer: TTaktMetalBuffer): Pointer;
begin
  Result := SendPointer(ABuffer, RegisterSelectorName('contents'));
end;

procedure TTaktMetalContext.ReleaseObject(const AObject: Pointer);
begin
  if AObject <> nil then
    SendVoid(AObject, RegisterSelectorName('release'));
end;

function TTaktMetalContext.BeginCommandBuffer: TTaktMetalCommandBuffer;
begin
  Result := SendPointer(FCommandQueue, RegisterSelectorName('commandBuffer'));
  if Result = nil then
    raise Exception.Create('Failed to allocate Metal command buffer');
end;

procedure TTaktMetalContext.CommitAndWait(
  const ACommandBuffer: TTaktMetalCommandBuffer);
var
  SavedMask: TMetalFPUState;
  BufferStatus: NativeUInt;
  ErrorObject: Pointer;
begin
  SavedMask := EnterMetalFPUMask;
  try
    SendVoid(ACommandBuffer, RegisterSelectorName('commit'));
    SendVoid(ACommandBuffer, RegisterSelectorName('waitUntilCompleted'));
    BufferStatus := SendNativeUInt(ACommandBuffer,
      RegisterSelectorName('status'));
    if BufferStatus <> MTL_COMMAND_BUFFER_STATUS_COMPLETED then
    begin
      ErrorObject := SendPointer(ACommandBuffer, RegisterSelectorName('error'));
      raise Exception.CreateFmt(
        'Metal command buffer execution failed (status=%d): %s',
        [BufferStatus, DescribeNSError(ErrorObject)]);
    end;
  finally
    LeaveMetalFPUMask(SavedMask);
  end;
end;

function TTaktMetalContext.BeginComputeEncoder(
  const ACommandBuffer: TTaktMetalCommandBuffer): TTaktMetalComputeEncoder;
begin
  Result := SendPointer(ACommandBuffer,
    RegisterSelectorName('computeCommandEncoder'));
  if Result = nil then
    raise Exception.Create('Failed to create Metal compute command encoder');
end;

procedure TTaktMetalContext.EndComputeEncoder(
  const AEncoder: TTaktMetalComputeEncoder);
begin
  SendVoid(AEncoder, RegisterSelectorName('endEncoding'));
end;

procedure TTaktMetalContext.SetComputePipeline(
  const AEncoder: TTaktMetalComputeEncoder;
  const APipeline: TTaktMetalPipeline);
begin
  SendVoidArgument(AEncoder, RegisterSelectorName('setComputePipelineState:'),
    APipeline);
end;

procedure TTaktMetalContext.SetComputeBuffer(
  const AEncoder: TTaktMetalComputeEncoder; const ABuffer: TTaktMetalBuffer;
  const AOffset, AIndex: NativeUInt);
begin
  SendVoidArgumentTwoUInts(AEncoder,
    RegisterSelectorName('setBuffer:offset:atIndex:'),
    ABuffer, AOffset, AIndex);
end;

procedure TTaktMetalContext.SetComputeBytes(
  const AEncoder: TTaktMetalComputeEncoder; const ABytes: Pointer;
  const ALength, AIndex: NativeUInt);
begin
  SendVoidArgumentTwoUInts(AEncoder,
    RegisterSelectorName('setBytes:length:atIndex:'),
    ABytes, ALength, AIndex);
end;

procedure TTaktMetalContext.DispatchThreadgroups(
  const AEncoder: TTaktMetalComputeEncoder;
  const AGridGroups, AThreadsPerGroup: TMTLSize);
begin
  SendVoidTwoSizes(AEncoder,
    RegisterSelectorName('dispatchThreadgroups:threadsPerThreadgroup:'),
    AGridGroups, AThreadsPerGroup);
end;

procedure TTaktMetalContext.DispatchThreads(
  const AEncoder: TTaktMetalComputeEncoder;
  const ATotalThreads, AThreadsPerGroup: TMTLSize);
begin
  SendVoidTwoSizes(AEncoder,
    RegisterSelectorName('dispatchThreads:threadsPerThreadgroup:'),
    ATotalThreads, AThreadsPerGroup);
end;

procedure TTaktMetalContext.EncodeMPSMatrixMultiplyF16(
  const ACommandBuffer: TTaktMetalCommandBuffer;
  const AInputBuffer, AWeightF16Buffer, AOutputBuffer: TTaktMetalBuffer;
  const ARows, AInnerDimension, AOutputColumns: NativeUInt);
var
  SavedMask: TMetalFPUState;
  DescriptorClass: Pointer;
  MatrixClass: Pointer;
  MultiplyClass: Pointer;
  DescriptorSelector: Pointer;
  InitMatrixSelector: Pointer;
  DescriptorA, DescriptorB, DescriptorC: Pointer;
  MatrixA, MatrixB, MatrixC: Pointer;
  Kernel: Pointer;
begin
  SavedMask := EnterMetalFPUMask;
  MatrixA := nil;
  MatrixB := nil;
  MatrixC := nil;
  Kernel := nil;
  try
    DescriptorClass := GetObjectiveCClass('MPSMatrixDescriptor');
    MatrixClass := GetObjectiveCClass('MPSMatrix');
    MultiplyClass := GetObjectiveCClass('MPSMatrixMultiplication');
    DescriptorSelector := RegisterSelectorName(
      'matrixDescriptorWithRows:columns:rowBytes:dataType:');
    InitMatrixSelector := RegisterSelectorName(
      'initWithBuffer:offset:descriptor:');

    DescriptorA := SendMatrixDescriptor(DescriptorClass, DescriptorSelector,
      ARows, AInnerDimension, AInnerDimension * 2, MPS_DATA_TYPE_FLOAT16);
    DescriptorB := SendMatrixDescriptor(DescriptorClass, DescriptorSelector,
      AOutputColumns, AInnerDimension, AInnerDimension * 2,
      MPS_DATA_TYPE_FLOAT16);
    DescriptorC := SendMatrixDescriptor(DescriptorClass, DescriptorSelector,
      ARows, AOutputColumns, AOutputColumns * 2, MPS_DATA_TYPE_FLOAT16);
    if (DescriptorA = nil) or (DescriptorB = nil) or (DescriptorC = nil) then
      raise Exception.Create('Failed to allocate MPSMatrixDescriptor');

    MatrixA := SendPointerArgumentUIntArgument(
      SendPointer(MatrixClass, RegisterSelectorName('alloc')),
      InitMatrixSelector, AInputBuffer, 0, DescriptorA);
    MatrixB := SendPointerArgumentUIntArgument(
      SendPointer(MatrixClass, RegisterSelectorName('alloc')),
      InitMatrixSelector, AWeightF16Buffer, 0, DescriptorB);
    MatrixC := SendPointerArgumentUIntArgument(
      SendPointer(MatrixClass, RegisterSelectorName('alloc')),
      InitMatrixSelector, AOutputBuffer, 0, DescriptorC);
    if (MatrixA = nil) or (MatrixB = nil) or (MatrixC = nil) then
      raise Exception.Create('Failed to allocate MPSMatrix');

    Kernel := SendMPSMatrixMultiplyInit(
      SendPointer(MultiplyClass, RegisterSelectorName('alloc')),
      RegisterSelectorName('initWithDevice:transposeLeft:transposeRight:' +
        'resultRows:resultColumns:interiorColumns:alpha:beta:'),
      FDevice, 0, 1, ARows, AOutputColumns, AInnerDimension, 1.0, 0.0);
    if Kernel = nil then
      raise Exception.Create('Failed to initialize MPSMatrixMultiplication');

    SendVoidFourArguments(Kernel,
      RegisterSelectorName('encodeToCommandBuffer:leftMatrix:rightMatrix:' +
        'resultMatrix:'),
      ACommandBuffer, MatrixA, MatrixB, MatrixC);
  finally
    ReleaseObject(Kernel);
    ReleaseObject(MatrixC);
    ReleaseObject(MatrixB);
    ReleaseObject(MatrixA);
    LeaveMetalFPUMask(SavedMask);
  end;
end;

procedure TTaktMetalContext.EncodeDequantQ8ToF16(
  const ACommandBuffer: TTaktMetalCommandBuffer;
  const ASourceQ8Buffer, ADestinationF16Buffer: TTaktMetalBuffer;
  const AElementCount: UInt32);
var
  Encoder: TTaktMetalComputeEncoder;
  CountValue: UInt32;
begin
  CountValue := AElementCount;
  Encoder := BeginComputeEncoder(ACommandBuffer);
  SetComputePipeline(Encoder, FDequantPipeline);
  SetComputeBuffer(Encoder, ASourceQ8Buffer, 0, 0);
  SetComputeBuffer(Encoder, ADestinationF16Buffer, 0, 1);
  SetComputeBytes(Encoder, @CountValue, SizeOf(CountValue), 2);
  DispatchThreads(Encoder, TaktMTLSizeMake(AElementCount),
    TaktMTLSizeMake(256));
  EndComputeEncoder(Encoder);
end;

procedure TTaktMetalContext.EncodeLinearF16OrQ8(
  const ACommandBuffer: TTaktMetalCommandBuffer;
  const AInputBuffer, AWeightBuffer: TTaktMetalBuffer; const AIsQ8: Boolean;
  const AScratchWeightF16Buffer, AOutputBuffer: TTaktMetalBuffer;
  const ARows, AInnerDimension, AOutputColumns: NativeUInt);
var
  WeightF16: TTaktMetalBuffer;
begin
  if AIsQ8 then
  begin
    EncodeDequantQ8ToF16(ACommandBuffer, AWeightBuffer,
      AScratchWeightF16Buffer, UInt32(AInnerDimension * AOutputColumns));
    WeightF16 := AScratchWeightF16Buffer;
  end
  else
    WeightF16 := AWeightBuffer;

  EncodeMPSMatrixMultiplyF16(ACommandBuffer, AInputBuffer, WeightF16,
    AOutputBuffer, ARows, AInnerDimension, AOutputColumns);
end;

{$ELSE}

class function TTaktMetalContext.IsAvailable: Boolean;
begin
  Result := False;
end;

function TTaktMetalContext.CreatePipeline(
  const AFunctionName: UTF8String): TTaktMetalPipeline;
begin
  Result := nil;
  raise Exception.CreateFmt('Metal unavailable on this platform (%s)',
    [string(AFunctionName)]);
end;

constructor TTaktMetalContext.Create;
begin
  inherited Create;
  raise Exception.Create('Metal backend is only available on macOS');
end;

destructor TTaktMetalContext.Destroy;
begin
  inherited Destroy;
end;

function TTaktMetalContext.BeginAutoreleasePool: Pointer;
begin
  Result := nil;
end;

procedure TTaktMetalContext.EndAutoreleasePool(const APool: Pointer);
begin
end;

function TTaktMetalContext.CreateBuffer(
  const AByteLength: NativeUInt): TTaktMetalBuffer;
begin
  Result := nil;
end;

function TTaktMetalContext.CreateBufferWithBytes(const AData: Pointer;
  const AByteLength: NativeUInt): TTaktMetalBuffer;
begin
  Result := nil;
end;

function TTaktMetalContext.BufferContents(
  const ABuffer: TTaktMetalBuffer): Pointer;
begin
  Result := nil;
end;

procedure TTaktMetalContext.ReleaseObject(const AObject: Pointer);
begin
end;

function TTaktMetalContext.BeginCommandBuffer: TTaktMetalCommandBuffer;
begin
  Result := nil;
end;

procedure TTaktMetalContext.CommitAndWait(
  const ACommandBuffer: TTaktMetalCommandBuffer);
begin
end;

function TTaktMetalContext.BeginComputeEncoder(
  const ACommandBuffer: TTaktMetalCommandBuffer): TTaktMetalComputeEncoder;
begin
  Result := nil;
end;

procedure TTaktMetalContext.EndComputeEncoder(
  const AEncoder: TTaktMetalComputeEncoder);
begin
end;

procedure TTaktMetalContext.SetComputePipeline(
  const AEncoder: TTaktMetalComputeEncoder;
  const APipeline: TTaktMetalPipeline);
begin
end;

procedure TTaktMetalContext.SetComputeBuffer(
  const AEncoder: TTaktMetalComputeEncoder; const ABuffer: TTaktMetalBuffer;
  const AOffset, AIndex: NativeUInt);
begin
end;

procedure TTaktMetalContext.SetComputeBytes(
  const AEncoder: TTaktMetalComputeEncoder; const ABytes: Pointer;
  const ALength, AIndex: NativeUInt);
begin
end;

procedure TTaktMetalContext.DispatchThreadgroups(
  const AEncoder: TTaktMetalComputeEncoder;
  const AGridGroups, AThreadsPerGroup: TMTLSize);
begin
end;

procedure TTaktMetalContext.DispatchThreads(
  const AEncoder: TTaktMetalComputeEncoder;
  const ATotalThreads, AThreadsPerGroup: TMTLSize);
begin
end;

procedure TTaktMetalContext.EncodeMPSMatrixMultiplyF16(
  const ACommandBuffer: TTaktMetalCommandBuffer;
  const AInputBuffer, AWeightF16Buffer, AOutputBuffer: TTaktMetalBuffer;
  const ARows, AInnerDimension, AOutputColumns: NativeUInt);
begin
end;

procedure TTaktMetalContext.EncodeDequantQ8ToF16(
  const ACommandBuffer: TTaktMetalCommandBuffer;
  const ASourceQ8Buffer, ADestinationF16Buffer: TTaktMetalBuffer;
  const AElementCount: UInt32);
begin
end;

procedure TTaktMetalContext.EncodeLinearF16OrQ8(
  const ACommandBuffer: TTaktMetalCommandBuffer;
  const AInputBuffer, AWeightBuffer: TTaktMetalBuffer; const AIsQ8: Boolean;
  const AScratchWeightF16Buffer, AOutputBuffer: TTaktMetalBuffer;
  const ARows, AInnerDimension, AOutputColumns: NativeUInt);
begin
end;

{$ENDIF}

end.
