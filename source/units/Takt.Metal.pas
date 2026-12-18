unit Takt.Metal;

{$I Takt.Shared.inc}

interface

uses
  SysUtils;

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
    FBiasResReLUPipeline: TTaktMetalPipeline;
    FSplitQKVRoPEPipeline: TTaktMetalPipeline;
    FFlashAttentionPipeline: TTaktMetalPipeline;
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
      const ARows, AInnerDim, AOutCols: NativeUInt);
    procedure EncodeDequantQ8ToF16(
      const ACommandBuffer: TTaktMetalCommandBuffer;
      const ASourceQ8Buffer, ADestF16Buffer: TTaktMetalBuffer;
      const AElementCount: UInt32);
    procedure EncodeLinearF16OrQ8(
      const ACommandBuffer: TTaktMetalCommandBuffer;
      const AInputBuffer, AWeightBuffer: TTaktMetalBuffer;
      const AIsQ8: Boolean;
      const AScratchWeightF16Buffer, AOutputBuffer: TTaktMetalBuffer;
      const ARows, AInnerDim, AOutCols: NativeUInt);

    property DequantPipeline: TTaktMetalPipeline read FDequantPipeline;
    property EmbedNormPipeline: TTaktMetalPipeline read FEmbedNormPipeline;
    property LayerNormPipeline: TTaktMetalPipeline read FLayerNormPipeline;
    property BiasResReLUPipeline: TTaktMetalPipeline read FBiasResReLUPipeline;
    property SplitQKVRoPEPipeline: TTaktMetalPipeline
      read FSplitQKVRoPEPipeline;
    property FlashAttentionPipeline: TTaktMetalPipeline
      read FFlashAttentionPipeline;
    property GeGLUPipeline: TTaktMetalPipeline read FGeGLUPipeline;
  end;

function TaktMTLSizeMake(const AWidth: NativeUInt;
  const AHeight: NativeUInt = 1; const ADepth: NativeUInt = 1): TMTLSize; inline;

implementation

uses
  Math,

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
  MPS_DATA_TYPE_FLOAT16 = UInt32($10000010);

function ObjcGetClass(AName: PAnsiChar): Pointer; cdecl;
  external name 'objc_getClass';
function SelRegisterName(AName: PAnsiChar): Pointer; cdecl;
  external name 'sel_registerName';
function MTLCreateSystemDefaultDevice: Pointer; cdecl;
  external name 'MTLCreateSystemDefaultDevice';

function MsgId(ASelf, ASel: Pointer): Pointer; cdecl;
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
  DescObj: Pointer;
  CStr: PAnsiChar;
begin
  if AError = nil then
    Exit('unknown Metal error');
  DescObj := MsgId(AError, SelRegisterName('localizedDescription'));
  if DescObj = nil then
    Exit('unknown Metal error');
  CStr := MsgPAnsiChar(DescObj, SelRegisterName('UTF8String'));
  if CStr = nil then
    Exit('unknown Metal error');
  Result := string(CStr);
end;

class function TTaktMetalContext.IsAvailable: Boolean;
var
  Device: Pointer;
begin
  Device := MTLCreateSystemDefaultDevice;
  Result := Device <> nil;
  if Device <> nil then
    MsgVoid(Device, SelRegisterName('release'));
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
  NameStr: Pointer;
  FuncObj: Pointer;
  ErrorObj: Pointer;
begin
  NameStr := MakeNSString(AFunctionName);
  FuncObj := MsgIdPtr(FLibrary, SelRegisterName('newFunctionWithName:'),
    NameStr);
  if FuncObj = nil then
    raise Exception.CreateFmt('Metal shader function "%s" not found',
      [string(AFunctionName)]);
  try
    ErrorObj := nil;
    Result := MsgIdPtrPtr(FDevice,
      SelRegisterName('newComputePipelineStateWithFunction:error:'),
      FuncObj, @ErrorObj);
    if Result = nil then
      raise Exception.CreateFmt('Metal pipeline "%s" failed: %s',
        [string(AFunctionName), DescribeNSError(ErrorObj)]);
  finally
    MsgVoid(FuncObj, SelRegisterName('release'));
  end;
end;

constructor TTaktMetalContext.Create;
var
  Pool: Pointer;
  SourceStr: Pointer;
  ErrorObj: Pointer;
begin
  inherited Create;
  Pool := BeginAutoreleasePool;
  try
    FDevice := MTLCreateSystemDefaultDevice;
    if FDevice = nil then
      raise Exception.Create('No Metal device available');

    FCommandQueue := MsgId(FDevice, SelRegisterName('newCommandQueue'));
    if FCommandQueue = nil then
      raise Exception.Create('Failed to create Metal command queue');

    SourceStr := MakeNSString(TaktMetalShaderSource);
    ErrorObj := nil;
    FLibrary := MsgIdPtrPtrPtr(FDevice,
      SelRegisterName('newLibraryWithSource:options:error:'),
      SourceStr, nil, @ErrorObj);
    if FLibrary = nil then
      raise Exception.Create('Metal shader compilation failed: ' +
        DescribeNSError(ErrorObj));

    FDequantPipeline := CreatePipeline('dequant_q8_0_to_f16');
    FEmbedNormPipeline := CreatePipeline('embed_and_norm');
    FLayerNormPipeline := CreatePipeline('layernorm_f16');
    FBiasResReLUPipeline := CreatePipeline('bias_res_relu_f16');
    FSplitQKVRoPEPipeline := CreatePipeline('split_qkv_rope_f16');
    FFlashAttentionPipeline := CreatePipeline('flash_attention_f16');
    FGeGLUPipeline := CreatePipeline('geglu_f16');
  finally
    EndAutoreleasePool(Pool);
  end;
end;

destructor TTaktMetalContext.Destroy;
begin
  ReleaseObject(FGeGLUPipeline);
  ReleaseObject(FFlashAttentionPipeline);
  ReleaseObject(FSplitQKVRoPEPipeline);
  ReleaseObject(FBiasResReLUPipeline);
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
  ActualLength: NativeUInt;
begin
  if AByteLength = 0 then
    ActualLength := 16
  else
    ActualLength := AByteLength;
  Result := MsgIdUIntUInt(FDevice,
    SelRegisterName('newBufferWithLength:options:'),
    ActualLength, MTL_RESOURCE_STORAGE_MODE_SHARED);
  if Result = nil then
    raise Exception.CreateFmt('Failed to allocate Metal buffer (%d bytes)',
      [ActualLength]);
end;

function TTaktMetalContext.CreateBufferWithBytes(const AData: Pointer;
  const AByteLength: NativeUInt): TTaktMetalBuffer;
begin
  if (AData = nil) or (AByteLength = 0) then
    Exit(CreateBuffer(16));
  Result := MsgIdPtrUIntUInt(FDevice,
    SelRegisterName('newBufferWithBytes:length:options:'),
    AData, AByteLength, MTL_RESOURCE_STORAGE_MODE_SHARED);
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
begin
  MsgVoid(ACommandBuffer, SelRegisterName('commit'));
  MsgVoid(ACommandBuffer, SelRegisterName('waitUntilCompleted'));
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
  const ARows, AInnerDim, AOutCols: NativeUInt);
var
  DescClass: Pointer;
  MatClass: Pointer;
  MulClass: Pointer;
  DescSel: Pointer;
  InitMatSel: Pointer;
  DescA, DescB, DescC: Pointer;
  MatA, MatB, MatC: Pointer;
  Kernel: Pointer;
begin
  DescClass := ObjcGetClass('MPSMatrixDescriptor');
  MatClass := ObjcGetClass('MPSMatrix');
  MulClass := ObjcGetClass('MPSMatrixMultiplication');
  DescSel := SelRegisterName('matrixDescriptorWithRows:columns:rowBytes:dataType:');
  InitMatSel := SelRegisterName('initWithBuffer:offset:descriptor:');

  DescA := MsgDescMat(DescClass, DescSel, ARows, AInnerDim, AInnerDim * 2,
    MPS_DATA_TYPE_FLOAT16);
  DescB := MsgDescMat(DescClass, DescSel, AOutCols, AInnerDim, AInnerDim * 2,
    MPS_DATA_TYPE_FLOAT16);
  DescC := MsgDescMat(DescClass, DescSel, ARows, AOutCols, AOutCols * 2,
    MPS_DATA_TYPE_FLOAT16);

  MatA := MsgIdPtrUIntPtr(MsgId(MatClass, SelRegisterName('alloc')),
    InitMatSel, AInputBuffer, 0, DescA);
  MatB := MsgIdPtrUIntPtr(MsgId(MatClass, SelRegisterName('alloc')),
    InitMatSel, AWeightF16Buffer, 0, DescB);
  MatC := MsgIdPtrUIntPtr(MsgId(MatClass, SelRegisterName('alloc')),
    InitMatSel, AOutputBuffer, 0, DescC);

  Kernel := MsgMPSMatMulInit(MsgId(MulClass, SelRegisterName('alloc')),
    SelRegisterName('initWithDevice:transposeLeft:transposeRight:' +
      'resultRows:resultColumns:interiorColumns:alpha:beta:'),
    FDevice, 0, 1, ARows, AOutCols, AInnerDim, 1.0, 0.0);
  try
    MsgVoidPtrPtrPtrPtr(Kernel,
      SelRegisterName('encodeToCommandBuffer:leftMatrix:rightMatrix:' +
        'resultMatrix:'),
      ACommandBuffer, MatA, MatB, MatC);
  finally
    ReleaseObject(Kernel);
    ReleaseObject(MatC);
    ReleaseObject(MatB);
    ReleaseObject(MatA);
  end;
end;

procedure TTaktMetalContext.EncodeDequantQ8ToF16(
  const ACommandBuffer: TTaktMetalCommandBuffer;
  const ASourceQ8Buffer, ADestF16Buffer: TTaktMetalBuffer;
  const AElementCount: UInt32);
var
  Encoder: TTaktMetalComputeEncoder;
  CountValue: UInt32;
begin
  CountValue := AElementCount;
  Encoder := BeginComputeEncoder(ACommandBuffer);
  SetComputePipeline(Encoder, FDequantPipeline);
  SetComputeBuffer(Encoder, ASourceQ8Buffer, 0, 0);
  SetComputeBuffer(Encoder, ADestF16Buffer, 0, 1);
  SetComputeBytes(Encoder, @CountValue, SizeOf(CountValue), 2);
  DispatchThreads(Encoder, TaktMTLSizeMake(AElementCount),
    TaktMTLSizeMake(256));
  EndComputeEncoder(Encoder);
end;

procedure TTaktMetalContext.EncodeLinearF16OrQ8(
  const ACommandBuffer: TTaktMetalCommandBuffer;
  const AInputBuffer, AWeightBuffer: TTaktMetalBuffer; const AIsQ8: Boolean;
  const AScratchWeightF16Buffer, AOutputBuffer: TTaktMetalBuffer;
  const ARows, AInnerDim, AOutCols: NativeUInt);
var
  WeightF16: TTaktMetalBuffer;
begin
  if AIsQ8 then
  begin
    EncodeDequantQ8ToF16(ACommandBuffer, AWeightBuffer,
      AScratchWeightF16Buffer, UInt32(AInnerDim * AOutCols));
    WeightF16 := AScratchWeightF16Buffer;
  end
  else
    WeightF16 := AWeightBuffer;

  EncodeMPSMatrixMultiplyF16(ACommandBuffer, AInputBuffer, WeightF16,
    AOutputBuffer, ARows, AInnerDim, AOutCols);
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
  const ARows, AInnerDim, AOutCols: NativeUInt);
begin
end;

procedure TTaktMetalContext.EncodeDequantQ8ToF16(
  const ACommandBuffer: TTaktMetalCommandBuffer;
  const ASourceQ8Buffer, ADestF16Buffer: TTaktMetalBuffer;
  const AElementCount: UInt32);
begin
end;

procedure TTaktMetalContext.EncodeLinearF16OrQ8(
  const ACommandBuffer: TTaktMetalCommandBuffer;
  const AInputBuffer, AWeightBuffer: TTaktMetalBuffer; const AIsQ8: Boolean;
  const AScratchWeightF16Buffer, AOutputBuffer: TTaktMetalBuffer;
  const ARows, AInnerDim, AOutCols: NativeUInt);
begin
end;

{$ENDIF}

initialization
  SetExceptionMask([exInvalidOp, exDenormalized, exZeroDivide, exOverflow,
    exUnderflow, exPrecision]);
end.
