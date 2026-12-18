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

    procedure EncodeMPSMatrixMultiplyF16(
      const ACommandBuffer: TTaktMetalCommandBuffer;
      const AInputBuffer, AWeightF16Buffer, AOutputBuffer: TTaktMetalBuffer;
      const ARows, AInnerDimension, AOutputColumns: NativeUInt);
    procedure EncodeDequantQ8ToF16(
      const ACommandBuffer: TTaktMetalCommandBuffer;
      const ASourceQ8Buffer, ADestinationF16Buffer: TTaktMetalBuffer;
      const AElementCount: UInt32);
    procedure EncodeLinearF16OrQ8(
      const ACommandBuffer: TTaktMetalCommandBuffer;
      const AInputBuffer, AWeightBuffer: TTaktMetalBuffer;
      const AIsQ8: Boolean;
      const AScratchWeightF16Buffer, AOutputBuffer: TTaktMetalBuffer;
      const ARows, AInnerDimension, AOutputColumns: NativeUInt);

    property DequantPipeline: TTaktMetalPipeline read FDequantPipeline;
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

function ObjcGetClass(AName: PAnsiChar): Pointer; cdecl;
  external name 'objc_getClass';
function SelRegisterName(AName: PAnsiChar): Pointer; cdecl;
  external name 'sel_registerName';
function MTLCreateSystemDefaultDevice: Pointer; cdecl;
  external name 'MTLCreateSystemDefaultDevice';

function MsgId(ASelf, ASel: Pointer): Pointer; cdecl;
  external name 'objc_msgSend';
function MsgNativeUInt(ASelf, ASel: Pointer): NativeUInt; cdecl;
  external name 'objc_msgSend';
procedure MsgVoid(ASelf, ASel: Pointer); cdecl;
  external name 'objc_msgSend';
function MsgIdPtr(ASelf, ASel, AArg: Pointer): Pointer; cdecl;
  external name 'objc_msgSend';
function MsgIdUIntUInt(ASelf, ASel: Pointer;
  AArgOne, AArgTwo: NativeUInt): Pointer; cdecl;
  external name 'objc_msgSend';
function MsgIdPtrUIntUInt(ASelf, ASel, AArgOne: Pointer;
  AArgTwo, AArgThree: NativeUInt): Pointer; cdecl;
  external name 'objc_msgSend';
function MsgIdPtrPtrPtr(ASelf, ASel, AArgOne, AArgTwo,
  AArgThree: Pointer): Pointer; cdecl;
  external name 'objc_msgSend';
function MsgIdPtrPtr(ASelf, ASel, AArgOne, AArgTwo: Pointer): Pointer; cdecl;
  external name 'objc_msgSend';
function MsgIdPtrUIntPtr(ASelf, ASel, AArgOne: Pointer;
  AArgTwo: NativeUInt; AArgThree: Pointer): Pointer; cdecl;
  external name 'objc_msgSend';
function MsgDescMat(ASelf, ASel: Pointer;
  ARows, ACols, ARowBytes: NativeUInt; ADataType: UInt32): Pointer; cdecl;
  external name 'objc_msgSend';
function MsgMPSMatMulInit(ASelf, ASel, ADevice: Pointer;
  ATransposeLeft, ATransposeRight: Byte;
  AResultRows, AResultCols, AInteriorCols: NativeUInt;
  AAlpha, ABeta: Double): Pointer; cdecl;
  external name 'objc_msgSend';
procedure MsgVoidPtr(ASelf, ASel, AArg: Pointer); cdecl;
  external name 'objc_msgSend';
procedure MsgVoidPtrUIntUInt(ASelf, ASel, AArgOne: Pointer;
  AArgTwo, AArgThree: NativeUInt); cdecl;
  external name 'objc_msgSend';
procedure MsgVoidSizeSize(ASelf, ASel: Pointer;
  AGrid, AThreads: TMTLSize); cdecl;
  external name 'objc_msgSend';
procedure MsgVoidPtrPtrPtrPtr(ASelf, ASel, AArgOne, AArgTwo, AArgThree,
  AArgFour: Pointer); cdecl;
  external name 'objc_msgSend';
function MsgPAnsiChar(ASelf, ASel: Pointer): PAnsiChar; cdecl;
  external name 'objc_msgSend';

{ Temporarily mask hardware FPU exceptions around Apple Metal/MPS calls while
  leaving the embedding host's floating-point environment untouched. }
function EnterMetalFPUMask: TFPUExceptionMask; inline;
begin
  Result := GetExceptionMask;
  SetExceptionMask([exInvalidOp, exDenormalized, exZeroDivide, exOverflow,
    exUnderflow, exPrecision]);
end;

function MakeNSString(const AText: UTF8String): Pointer;
var
  NSStringClass: Pointer;
begin
  NSStringClass := ObjcGetClass('NSString');
  Result := MsgIdPtr(NSStringClass, SelRegisterName('stringWithUTF8String:'),
    PAnsiChar(AText));
end;

function DescribeNSError(const AError: Pointer): string;
var
  DescriptionObject: Pointer;
  UTF8Pointer: PAnsiChar;
begin
  if AError = nil then
    Exit('unknown Metal error');
  DescriptionObject := MsgId(AError, SelRegisterName('localizedDescription'));
  if DescriptionObject = nil then
    Exit('unknown Metal error');
  UTF8Pointer := MsgPAnsiChar(DescriptionObject, SelRegisterName('UTF8String'));
  if UTF8Pointer = nil then
    Exit('unknown Metal error');
  Result := string(UTF8Pointer);
end;

class function TTaktMetalContext.IsAvailable: Boolean;
var
  SavedMask: TFPUExceptionMask;
  Device: Pointer;
begin
  SavedMask := EnterMetalFPUMask;
  try
    Device := MTLCreateSystemDefaultDevice;
    Result := Device <> nil;
    if Device <> nil then
      MsgVoid(Device, SelRegisterName('release'));
  finally
    SetExceptionMask(SavedMask);
  end;
end;

function TTaktMetalContext.BeginAutoreleasePool: Pointer;
var
  PoolClass: Pointer;
begin
  PoolClass := ObjcGetClass('NSAutoreleasePool');
  Result := MsgId(MsgId(PoolClass, SelRegisterName('alloc')),
    SelRegisterName('init'));
end;

procedure TTaktMetalContext.EndAutoreleasePool(const APool: Pointer);
begin
  if APool <> nil then
    MsgVoid(APool, SelRegisterName('release'));
end;

function TTaktMetalContext.CreatePipeline(
  const AFunctionName: UTF8String): TTaktMetalPipeline;
var
  NameString: Pointer;
  FunctionObject: Pointer;
  ErrorObject: Pointer;
begin
  NameString := MakeNSString(AFunctionName);
  FunctionObject := MsgIdPtr(FLibrary, SelRegisterName('newFunctionWithName:'),
    NameString);
  if FunctionObject = nil then
    raise Exception.CreateFmt('Metal shader function "%s" not found',
      [string(AFunctionName)]);
  try
    ErrorObject := nil;
    Result := MsgIdPtrPtr(FDevice,
      SelRegisterName('newComputePipelineStateWithFunction:error:'),
      FunctionObject, @ErrorObject);
    if Result = nil then
      raise Exception.CreateFmt('Metal pipeline "%s" failed: %s',
        [string(AFunctionName), DescribeNSError(ErrorObject)]);
  finally
    MsgVoid(FunctionObject, SelRegisterName('release'));
  end;
end;

constructor TTaktMetalContext.Create;
var
  SavedMask: TFPUExceptionMask;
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

      FCommandQueue := MsgId(FDevice, SelRegisterName('newCommandQueue'));
      if FCommandQueue = nil then
        raise Exception.Create('Failed to create Metal command queue');

      SourceString := MakeNSString(TaktMetalShaderSource);
      ErrorObject := nil;
      FLibrary := MsgIdPtrPtrPtr(FDevice,
        SelRegisterName('newLibraryWithSource:options:error:'),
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
    SetExceptionMask(SavedMask);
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
  SavedMask: TFPUExceptionMask;
  ActualLength: NativeUInt;
begin
  if AByteLength = 0 then
    ActualLength := 16
  else
    ActualLength := AByteLength;
  SavedMask := EnterMetalFPUMask;
  try
    Result := MsgIdUIntUInt(FDevice,
      SelRegisterName('newBufferWithLength:options:'),
      ActualLength, MTL_RESOURCE_STORAGE_MODE_SHARED);
  finally
    SetExceptionMask(SavedMask);
  end;
  if Result = nil then
    raise Exception.CreateFmt('Failed to allocate Metal buffer (%d bytes)',
      [ActualLength]);
end;

function TTaktMetalContext.CreateBufferWithBytes(const AData: Pointer;
  const AByteLength: NativeUInt): TTaktMetalBuffer;
var
  SavedMask: TFPUExceptionMask;
begin
  if (AData = nil) or (AByteLength = 0) then
    Exit(CreateBuffer(16));
  SavedMask := EnterMetalFPUMask;
  try
    Result := MsgIdPtrUIntUInt(FDevice,
      SelRegisterName('newBufferWithBytes:length:options:'),
      AData, AByteLength, MTL_RESOURCE_STORAGE_MODE_SHARED);
  finally
    SetExceptionMask(SavedMask);
  end;
  if Result = nil then
    raise Exception.CreateFmt('Failed to upload Metal buffer (%d bytes)',
      [AByteLength]);
end;

function TTaktMetalContext.BufferContents(
  const ABuffer: TTaktMetalBuffer): Pointer;
begin
  Result := MsgId(ABuffer, SelRegisterName('contents'));
end;

procedure TTaktMetalContext.ReleaseObject(const AObject: Pointer);
begin
  if AObject <> nil then
    MsgVoid(AObject, SelRegisterName('release'));
end;

function TTaktMetalContext.BeginCommandBuffer: TTaktMetalCommandBuffer;
begin
  Result := MsgId(FCommandQueue, SelRegisterName('commandBuffer'));
  if Result = nil then
    raise Exception.Create('Failed to allocate Metal command buffer');
end;

procedure TTaktMetalContext.CommitAndWait(
  const ACommandBuffer: TTaktMetalCommandBuffer);
var
  SavedMask: TFPUExceptionMask;
  BufferStatus: NativeUInt;
  ErrorObject: Pointer;
begin
  SavedMask := EnterMetalFPUMask;
  try
    MsgVoid(ACommandBuffer, SelRegisterName('commit'));
    MsgVoid(ACommandBuffer, SelRegisterName('waitUntilCompleted'));
    BufferStatus := MsgNativeUInt(ACommandBuffer, SelRegisterName('status'));
    if BufferStatus <> MTL_COMMAND_BUFFER_STATUS_COMPLETED then
    begin
      ErrorObject := MsgId(ACommandBuffer, SelRegisterName('error'));
      raise Exception.CreateFmt(
        'Metal command buffer execution failed (status=%d): %s',
        [BufferStatus, DescribeNSError(ErrorObject)]);
    end;
  finally
    SetExceptionMask(SavedMask);
  end;
end;

function TTaktMetalContext.BeginComputeEncoder(
  const ACommandBuffer: TTaktMetalCommandBuffer): TTaktMetalComputeEncoder;
begin
  Result := MsgId(ACommandBuffer, SelRegisterName('computeCommandEncoder'));
  if Result = nil then
    raise Exception.Create('Failed to create Metal compute command encoder');
end;

procedure TTaktMetalContext.EndComputeEncoder(
  const AEncoder: TTaktMetalComputeEncoder);
begin
  MsgVoid(AEncoder, SelRegisterName('endEncoding'));
end;

procedure TTaktMetalContext.SetComputePipeline(
  const AEncoder: TTaktMetalComputeEncoder;
  const APipeline: TTaktMetalPipeline);
begin
  MsgVoidPtr(AEncoder, SelRegisterName('setComputePipelineState:'), APipeline);
end;

procedure TTaktMetalContext.SetComputeBuffer(
  const AEncoder: TTaktMetalComputeEncoder; const ABuffer: TTaktMetalBuffer;
  const AOffset, AIndex: NativeUInt);
begin
  MsgVoidPtrUIntUInt(AEncoder, SelRegisterName('setBuffer:offset:atIndex:'),
    ABuffer, AOffset, AIndex);
end;

procedure TTaktMetalContext.SetComputeBytes(
  const AEncoder: TTaktMetalComputeEncoder; const ABytes: Pointer;
  const ALength, AIndex: NativeUInt);
begin
  MsgVoidPtrUIntUInt(AEncoder, SelRegisterName('setBytes:length:atIndex:'),
    ABytes, ALength, AIndex);
end;

procedure TTaktMetalContext.DispatchThreadgroups(
  const AEncoder: TTaktMetalComputeEncoder;
  const AGridGroups, AThreadsPerGroup: TMTLSize);
begin
  MsgVoidSizeSize(AEncoder,
    SelRegisterName('dispatchThreadgroups:threadsPerThreadgroup:'),
    AGridGroups, AThreadsPerGroup);
end;

procedure TTaktMetalContext.DispatchThreads(
  const AEncoder: TTaktMetalComputeEncoder;
  const ATotalThreads, AThreadsPerGroup: TMTLSize);
begin
  MsgVoidSizeSize(AEncoder,
    SelRegisterName('dispatchThreads:threadsPerThreadgroup:'),
    ATotalThreads, AThreadsPerGroup);
end;

procedure TTaktMetalContext.EncodeMPSMatrixMultiplyF16(
  const ACommandBuffer: TTaktMetalCommandBuffer;
  const AInputBuffer, AWeightF16Buffer, AOutputBuffer: TTaktMetalBuffer;
  const ARows, AInnerDimension, AOutputColumns: NativeUInt);
var
  SavedMask: TFPUExceptionMask;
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
    DescriptorClass := ObjcGetClass('MPSMatrixDescriptor');
    MatrixClass := ObjcGetClass('MPSMatrix');
    MultiplyClass := ObjcGetClass('MPSMatrixMultiplication');
    DescriptorSelector := SelRegisterName(
      'matrixDescriptorWithRows:columns:rowBytes:dataType:');
    InitMatrixSelector := SelRegisterName('initWithBuffer:offset:descriptor:');

    DescriptorA := MsgDescMat(DescriptorClass, DescriptorSelector, ARows,
      AInnerDimension, AInnerDimension * 2, MPS_DATA_TYPE_FLOAT16);
    DescriptorB := MsgDescMat(DescriptorClass, DescriptorSelector,
      AOutputColumns, AInnerDimension, AInnerDimension * 2,
      MPS_DATA_TYPE_FLOAT16);
    DescriptorC := MsgDescMat(DescriptorClass, DescriptorSelector, ARows,
      AOutputColumns, AOutputColumns * 2, MPS_DATA_TYPE_FLOAT16);
    if (DescriptorA = nil) or (DescriptorB = nil) or (DescriptorC = nil) then
      raise Exception.Create('Failed to allocate MPSMatrixDescriptor');

    MatrixA := MsgIdPtrUIntPtr(MsgId(MatrixClass, SelRegisterName('alloc')),
      InitMatrixSelector, AInputBuffer, 0, DescriptorA);
    MatrixB := MsgIdPtrUIntPtr(MsgId(MatrixClass, SelRegisterName('alloc')),
      InitMatrixSelector, AWeightF16Buffer, 0, DescriptorB);
    MatrixC := MsgIdPtrUIntPtr(MsgId(MatrixClass, SelRegisterName('alloc')),
      InitMatrixSelector, AOutputBuffer, 0, DescriptorC);
    if (MatrixA = nil) or (MatrixB = nil) or (MatrixC = nil) then
      raise Exception.Create('Failed to allocate MPSMatrix');

    Kernel := MsgMPSMatMulInit(MsgId(MultiplyClass, SelRegisterName('alloc')),
      SelRegisterName('initWithDevice:transposeLeft:transposeRight:' +
        'resultRows:resultColumns:interiorColumns:alpha:beta:'),
      FDevice, 0, 1, ARows, AOutputColumns, AInnerDimension, 1.0, 0.0);
    if Kernel = nil then
      raise Exception.Create('Failed to initialize MPSMatrixMultiplication');

    MsgVoidPtrPtrPtrPtr(Kernel,
      SelRegisterName('encodeToCommandBuffer:leftMatrix:rightMatrix:' +
        'resultMatrix:'),
      ACommandBuffer, MatrixA, MatrixB, MatrixC);
  finally
    ReleaseObject(Kernel);
    ReleaseObject(MatrixC);
    ReleaseObject(MatrixB);
    ReleaseObject(MatrixA);
    SetExceptionMask(SavedMask);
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
