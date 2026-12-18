unit Takt.GGUF;

{$I Takt.Shared.inc}

interface

uses
  Classes,
  Generics.Collections,
  SysUtils,

  Takt.CPU.Math;

type
  TGGUFValueType = (
    gvtUInt8 = 0,
    gvtInt8 = 1,
    gvtUInt16 = 2,
    gvtInt16 = 3,
    gvtUInt32 = 4,
    gvtInt32 = 5,
    gvtFloat32 = 6,
    gvtBool = 7,
    gvtString = 8,
    gvtArray = 9,
    gvtUInt64 = 10,
    gvtInt64 = 11,
    gvtFloat64 = 12
  );

  TGGUFValueTypeSet = set of TGGUFValueType;

  TInt32Array = array of Int32;
  TUTF8StringArray = array of UTF8String;

  TGGUFMetadataEntry = record
    Key: UTF8String;
    ValueType: TGGUFValueType;
    ElementType: TGGUFValueType;
    IntValue: Int64;
    UIntValue: UInt64;
    FloatValue: Double;
    BoolValue: Boolean;
    StringValue: UTF8String;
    StringArray: TUTF8StringArray;
    IntArray: TInt32Array;
  end;

  TGGUFTensorInfo = record
    Name: UTF8String;
    DimensionCount: UInt32;
    Dimensions: array[0..3] of UInt64;
    TensorType: UInt32;
    RelativeOffset: UInt64;
    AbsoluteOffset: UInt64;
    ElementCount: Int64;
    ByteSize: Int64;
  end;

  TTaktGGUFFile = class
  private
    FStream: TStream;
    FOwnsStream: Boolean;
    FStreamSize: Int64;
    FVersion: UInt32;
    FAlignment: UInt64;
    FDataSectionOffset: UInt64;
    FMetadata: array of TGGUFMetadataEntry;
    FMetadataIndex: TDictionary<UTF8String, Integer>;
    FTensors: array of TGGUFTensorInfo;
    FTensorIndex: TDictionary<UTF8String, Integer>;
    function RemainingBytes: Int64;
    procedure EnsureAvailable(const AByteCount: UInt64;
      const AContext: string);
    function ReadBytesExact(const ABuffer: Pointer;
      const ACount: SizeInt): Boolean;
    procedure ReadExactOrRaise(const ABuffer: Pointer; const ACount: SizeInt;
      const ALabel: string);
    function ReadUInt32Value: UInt32;
    function ReadUInt64Value: UInt64;
    function ReadStringValue: UTF8String;
    function ParseValueType(const ARawType: UInt32): TGGUFValueType;
    procedure ReadScalarIntoEntry(const AValueType: TGGUFValueType;
      var AEntry: TGGUFMetadataEntry);
    procedure SkipScalarValue(const AValueType: TGGUFValueType);
    procedure ReadArrayIntoEntry(var AEntry: TGGUFMetadataEntry);
    procedure ParseHeader;
    procedure ParseMetadata(const ACount: UInt64);
    procedure ParseTensors(const ACount: UInt64);
    procedure ResolveAlignmentAndOffsets;
    function TryFindMetadataEntry(const AKey: UTF8String;
      const AAllowedTypes: TGGUFValueTypeSet; out AIndex: Integer): Boolean;
    function ReadTensorRawByInfo(const AInfo: TGGUFTensorInfo;
      out ABytes: TBytes): Boolean;
  public
    constructor CreateFromStream(const AStream: TStream;
      const AOwnsStream: Boolean = False);
    constructor CreateFromFile(const AFilePath: string);
    destructor Destroy; override;

    function MetadataCount: Integer;
    function TensorCount: Integer;
    function GetTensorByIndex(const AIndex: Integer): TGGUFTensorInfo;
    function TryFindTensor(const AName: UTF8String;
      out AInfo: TGGUFTensorInfo): Boolean;

    function TryGetString(const AKey: UTF8String;
      out AValue: UTF8String): Boolean;
    function TryGetUInt32(const AKey: UTF8String; out AValue: UInt32): Boolean;
    function TryGetInt32(const AKey: UTF8String; out AValue: Int32): Boolean;
    function TryGetFloat32(const AKey: UTF8String; out AValue: Single): Boolean;
    function TryGetBool(const AKey: UTF8String; out AValue: Boolean): Boolean;
    function TryGetStringArray(const AKey: UTF8String;
      out AValues: TUTF8StringArray): Boolean;
    function TryGetInt32Array(const AKey: UTF8String;
      out AValues: TInt32Array): Boolean;
    function FindMetadataKeysWithPrefix(
      const APrefix: UTF8String): TUTF8StringArray;

    function ReadTensorRaw(const AName: UTF8String;
      out ABytes: TBytes): Boolean;
    function ReadTensorFloat32(const AName: UTF8String;
      out AValues: TSingleArray): Boolean;

    property Version: UInt32 read FVersion;
    property Alignment: UInt64 read FAlignment;
    property DataSectionOffset: UInt64 read FDataSectionOffset;
  end;

implementation

uses
  Takt.Quant;

const
  GGUF_MAGIC_LE = $46554747; // 'GGUF' in little-endian
  GGUF_DEFAULT_ALIGNMENT = 32;
  GGUF_MIN_METADATA_ENTRY_BYTES = 12;
  GGUF_MIN_TENSOR_ENTRY_BYTES = 24;
  SCALAR_MIN_BYTES: array[TGGUFValueType] of UInt64 = (
    1, 1, 2, 2, 4, 4, 4, 1, 8, 1, 8, 8, 8
  );

function SafeMultiplyDimensions(const ACurrent: Int64;
  const ADimension: UInt64): Int64;
begin
  if ADimension > UInt64(High(Int64)) then
    raise Exception.Create('GGUF tensor dimension exceeds Int64 range');
  if (ACurrent > 0) and (Int64(ADimension) > High(Int64) div ACurrent) then
    raise Exception.Create('GGUF tensor element count overflow');
  Result := ACurrent * Int64(ADimension);
end;

constructor TTaktGGUFFile.CreateFromStream(const AStream: TStream;
  const AOwnsStream: Boolean);
begin
  inherited Create;
  FStream := AStream;
  FOwnsStream := AOwnsStream;
  FStreamSize := FStream.Size;
  FAlignment := GGUF_DEFAULT_ALIGNMENT;
  FMetadataIndex := TDictionary<UTF8String, Integer>.Create;
  FTensorIndex := TDictionary<UTF8String, Integer>.Create;
  ParseHeader;
end;

constructor TTaktGGUFFile.CreateFromFile(const AFilePath: string);
begin
  CreateFromStream(TFileStream.Create(AFilePath, fmOpenRead or fmShareDenyNone),
    True);
end;

destructor TTaktGGUFFile.Destroy;
begin
  FTensorIndex.Free;
  FMetadataIndex.Free;
  if FOwnsStream and (FStream <> nil) then
    FStream.Free;
  inherited Destroy;
end;

function TTaktGGUFFile.RemainingBytes: Int64;
begin
  Result := FStreamSize - FStream.Position;
  if Result < 0 then
    Result := 0;
end;

procedure TTaktGGUFFile.EnsureAvailable(const AByteCount: UInt64;
  const AContext: string);
begin
  if AByteCount > UInt64(RemainingBytes) then
    raise Exception.CreateFmt(
      'GGUF truncated or malformed while reading %s', [AContext]);
end;

function TTaktGGUFFile.ReadBytesExact(const ABuffer: Pointer;
  const ACount: SizeInt): Boolean;
begin
  if ACount = 0 then
    Exit(True);
  Result := FStream.Read(ABuffer^, ACount) = ACount;
end;

procedure TTaktGGUFFile.ReadExactOrRaise(const ABuffer: Pointer;
  const ACount: SizeInt; const ALabel: string);
begin
  if not ReadBytesExact(ABuffer, ACount) then
    raise Exception.CreateFmt('Unexpected EOF reading GGUF %s', [ALabel]);
end;

function TTaktGGUFFile.ReadUInt32Value: UInt32;
begin
  Result := 0;
  ReadExactOrRaise(@Result, SizeOf(Result), 'UInt32');
end;

function TTaktGGUFFile.ReadUInt64Value: UInt64;
begin
  Result := 0;
  ReadExactOrRaise(@Result, SizeOf(Result), 'UInt64');
end;

function TTaktGGUFFile.ReadStringValue: UTF8String;
var
  ByteLength: UInt64;
begin
  ByteLength := ReadUInt64Value;
  if ByteLength = 0 then
    Exit('');
  EnsureAvailable(ByteLength, 'string payload');
  SetLength(Result, SizeInt(ByteLength));
  ReadExactOrRaise(@Result[1], SizeInt(ByteLength), 'string');
end;

function TTaktGGUFFile.ParseValueType(const ARawType: UInt32): TGGUFValueType;
begin
  if ARawType > UInt32(Ord(High(TGGUFValueType))) then
    raise Exception.CreateFmt('Unsupported GGUF metadata type %d', [ARawType]);
  Result := TGGUFValueType(ARawType);
end;

procedure TTaktGGUFFile.ReadScalarIntoEntry(const AValueType: TGGUFValueType;
  var AEntry: TGGUFMetadataEntry);
var
  UnsignedByte: Byte;
  SignedByte: ShortInt;
  UnsignedWord: UInt16;
  SignedWord: SmallInt;
  UnsignedDoubleWord: UInt32;
  SignedDoubleWord: Int32;
  SingleFloat: Single;
  UnsignedQuadWord: UInt64;
  SignedQuadWord: Int64;
  DoubleFloat: Double;
begin
  case AValueType of
    gvtUInt8:
      begin
        ReadExactOrRaise(@UnsignedByte, 1, 'UInt8');
        AEntry.UIntValue := UnsignedByte;
        AEntry.IntValue := UnsignedByte;
      end;
    gvtInt8:
      begin
        ReadExactOrRaise(@SignedByte, 1, 'Int8');
        AEntry.IntValue := SignedByte;
      end;
    gvtUInt16:
      begin
        ReadExactOrRaise(@UnsignedWord, 2, 'UInt16');
        AEntry.UIntValue := UnsignedWord;
        AEntry.IntValue := UnsignedWord;
      end;
    gvtInt16:
      begin
        ReadExactOrRaise(@SignedWord, 2, 'Int16');
        AEntry.IntValue := SignedWord;
      end;
    gvtUInt32:
      begin
        UnsignedDoubleWord := ReadUInt32Value;
        AEntry.UIntValue := UnsignedDoubleWord;
        AEntry.IntValue := UnsignedDoubleWord;
      end;
    gvtInt32:
      begin
        SignedDoubleWord := Int32(ReadUInt32Value);
        AEntry.IntValue := SignedDoubleWord;
      end;
    gvtFloat32:
      begin
        SingleFloat := 0.0;
        ReadExactOrRaise(@SingleFloat, 4, 'Float32');
        AEntry.FloatValue := SingleFloat;
      end;
    gvtBool:
      begin
        ReadExactOrRaise(@UnsignedByte, 1, 'Bool');
        AEntry.BoolValue := UnsignedByte <> 0;
        AEntry.IntValue := Ord(AEntry.BoolValue);
      end;
    gvtString:
      AEntry.StringValue := ReadStringValue;
    gvtUInt64:
      begin
        UnsignedQuadWord := ReadUInt64Value;
        AEntry.UIntValue := UnsignedQuadWord;
        AEntry.IntValue := Int64(UnsignedQuadWord);
      end;
    gvtInt64:
      begin
        SignedQuadWord := Int64(ReadUInt64Value);
        AEntry.IntValue := SignedQuadWord;
      end;
    gvtFloat64:
      begin
        DoubleFloat := 0.0;
        ReadExactOrRaise(@DoubleFloat, 8, 'Float64');
        AEntry.FloatValue := DoubleFloat;
      end;
  else
    raise Exception.CreateFmt('Unsupported GGUF scalar type %d',
      [Ord(AValueType)]);
  end;
end;

procedure TTaktGGUFFile.SkipScalarValue(const AValueType: TGGUFValueType);
var
  UnusedEntry: TGGUFMetadataEntry;
begin
  if AValueType = gvtArray then
    raise Exception.Create('Nested GGUF metadata arrays are not supported');
  UnusedEntry := Default(TGGUFMetadataEntry);
  ReadScalarIntoEntry(AValueType, UnusedEntry);
end;

procedure TTaktGGUFFile.ReadArrayIntoEntry(var AEntry: TGGUFMetadataEntry);
var
  ElementCount: UInt64;
  MinElementBytes: UInt64;
  I: Int64;
begin
  AEntry.ElementType := ParseValueType(ReadUInt32Value);
  if AEntry.ElementType = gvtArray then
    raise Exception.Create('Nested GGUF metadata arrays are not supported');

  ElementCount := ReadUInt64Value;
  if ElementCount = 0 then
    Exit;

  MinElementBytes := SCALAR_MIN_BYTES[AEntry.ElementType];
  if ElementCount > UInt64(RemainingBytes) div MinElementBytes then
    raise Exception.Create('GGUF array count exceeds remaining file size');

  if AEntry.ElementType = gvtString then
  begin
    SetLength(AEntry.StringArray, SizeInt(ElementCount));
    for I := 0 to Int64(ElementCount) - 1 do
      AEntry.StringArray[I] := ReadStringValue;
    Exit;
  end;

  if (AEntry.ElementType = gvtInt32) or (AEntry.ElementType = gvtUInt32) then
  begin
    SetLength(AEntry.IntArray, SizeInt(ElementCount));
    for I := 0 to Int64(ElementCount) - 1 do
      AEntry.IntArray[I] := Int32(ReadUInt32Value);
    Exit;
  end;

  for I := 0 to Int64(ElementCount) - 1 do
    SkipScalarValue(AEntry.ElementType);
end;

procedure TTaktGGUFFile.ParseMetadata(const ACount: UInt64);
var
  I: Int64;
  Entry: TGGUFMetadataEntry;
begin
  SetLength(FMetadata, 0);
  if ACount = 0 then
    Exit;
  if ACount > UInt64(RemainingBytes) div GGUF_MIN_METADATA_ENTRY_BYTES then
    raise Exception.Create('GGUF metadata count exceeds remaining file size');

  SetLength(FMetadata, SizeInt(ACount));
  for I := 0 to Int64(ACount) - 1 do
  begin
    Entry := Default(TGGUFMetadataEntry);
    Entry.Key := ReadStringValue;
    if FMetadataIndex.ContainsKey(Entry.Key) then
      raise Exception.CreateFmt('Duplicate GGUF metadata key "%s"',
        [string(Entry.Key)]);
    Entry.ValueType := ParseValueType(ReadUInt32Value);
    if Entry.ValueType = gvtArray then
      ReadArrayIntoEntry(Entry)
    else
      ReadScalarIntoEntry(Entry.ValueType, Entry);
    FMetadata[I] := Entry;
    FMetadataIndex.Add(Entry.Key, Integer(I));
  end;
end;

procedure TTaktGGUFFile.ResolveAlignmentAndOffsets;
var
  AlignmentValue: UInt32;
  Remainder: UInt64;
  I: Integer;
begin
  if TryGetUInt32('general.alignment', AlignmentValue) then
  begin
    if (AlignmentValue = 0) or
      ((AlignmentValue and (AlignmentValue - 1)) <> 0) then
      raise Exception.CreateFmt(
        'GGUF general.alignment (%d) must be a positive power of two',
        [AlignmentValue]);
    FAlignment := AlignmentValue;
  end
  else
    FAlignment := GGUF_DEFAULT_ALIGNMENT;

  FDataSectionOffset := UInt64(FStream.Position);
  Remainder := FDataSectionOffset mod FAlignment;
  if Remainder <> 0 then
    FDataSectionOffset := FDataSectionOffset + (FAlignment - Remainder);

  for I := 0 to High(FTensors) do
  begin
    if FTensors[I].RelativeOffset > High(UInt64) - FDataSectionOffset then
      raise Exception.CreateFmt('GGUF tensor "%s" offset overflow',
        [string(FTensors[I].Name)]);
    FTensors[I].AbsoluteOffset := FDataSectionOffset +
      FTensors[I].RelativeOffset;
  end;
end;

procedure TTaktGGUFFile.ParseTensors(const ACount: UInt64);
var
  I: Int64;
  DimensionIndex: Integer;
  Info: TGGUFTensorInfo;
  Elements: Int64;
begin
  SetLength(FTensors, 0);
  if ACount > 0 then
  begin
    if ACount > UInt64(RemainingBytes) div GGUF_MIN_TENSOR_ENTRY_BYTES then
      raise Exception.Create('GGUF tensor count exceeds remaining file size');

    SetLength(FTensors, SizeInt(ACount));
    for I := 0 to Int64(ACount) - 1 do
    begin
      Info := Default(TGGUFTensorInfo);
      Info.Name := ReadStringValue;
      if FTensorIndex.ContainsKey(Info.Name) then
        raise Exception.CreateFmt('Duplicate GGUF tensor name "%s"',
          [string(Info.Name)]);
      Info.DimensionCount := ReadUInt32Value;
      if Info.DimensionCount > 4 then
        raise Exception.CreateFmt('GGUF tensor "%s" exceeds 4 dimensions',
          [string(Info.Name)]);
      Elements := 1;
      for DimensionIndex := 0 to Integer(Info.DimensionCount) - 1 do
      begin
        Info.Dimensions[DimensionIndex] := ReadUInt64Value;
        Elements := SafeMultiplyDimensions(Elements,
          Info.Dimensions[DimensionIndex]);
      end;
      Info.TensorType := ReadUInt32Value;
      Info.RelativeOffset := ReadUInt64Value;
      Info.ElementCount := Elements;
      Info.ByteSize := TaktGGMLTensorByteSize(Info.TensorType, Elements);
      FTensors[I] := Info;
      FTensorIndex.Add(Info.Name, Integer(I));
    end;
  end;

  ResolveAlignmentAndOffsets;
end;

procedure TTaktGGUFFile.ParseHeader;
var
  Magic: UInt32;
  TensorCountValue: UInt64;
  MetadataCountValue: UInt64;
begin
  FStream.Position := 0;
  Magic := ReadUInt32Value;
  if Magic <> GGUF_MAGIC_LE then
    raise Exception.Create('Not a valid GGUF file (bad magic)');

  FVersion := ReadUInt32Value;
  if (FVersion < 2) or (FVersion > 3) then
    raise Exception.CreateFmt('Unsupported GGUF version %d', [FVersion]);

  TensorCountValue := ReadUInt64Value;
  MetadataCountValue := ReadUInt64Value;
  ParseMetadata(MetadataCountValue);
  ParseTensors(TensorCountValue);
end;

function TTaktGGUFFile.MetadataCount: Integer;
begin
  Result := Length(FMetadata);
end;

function TTaktGGUFFile.TensorCount: Integer;
begin
  Result := Length(FTensors);
end;

function TTaktGGUFFile.GetTensorByIndex(const AIndex: Integer): TGGUFTensorInfo;
begin
  Result := FTensors[AIndex];
end;

function TTaktGGUFFile.TryFindTensor(const AName: UTF8String;
  out AInfo: TGGUFTensorInfo): Boolean;
var
  Index: Integer;
begin
  AInfo := Default(TGGUFTensorInfo);
  if FTensorIndex.TryGetValue(AName, Index) then
  begin
    AInfo := FTensors[Index];
    Exit(True);
  end;
  Result := False;
end;

function TTaktGGUFFile.TryFindMetadataEntry(const AKey: UTF8String;
  const AAllowedTypes: TGGUFValueTypeSet; out AIndex: Integer): Boolean;
begin
  Result := FMetadataIndex.TryGetValue(AKey, AIndex) and
    (FMetadata[AIndex].ValueType in AAllowedTypes);
end;

function TTaktGGUFFile.TryGetString(const AKey: UTF8String;
  out AValue: UTF8String): Boolean;
var
  Index: Integer;
begin
  AValue := '';
  Result := TryFindMetadataEntry(AKey, [gvtString], Index);
  if Result then
    AValue := FMetadata[Index].StringValue;
end;

function TTaktGGUFFile.TryGetUInt32(const AKey: UTF8String;
  out AValue: UInt32): Boolean;
var
  Index: Integer;
begin
  AValue := 0;
  Result := TryFindMetadataEntry(AKey,
    [gvtUInt8, gvtUInt16, gvtUInt32, gvtInt32], Index) and
    (FMetadata[Index].IntValue >= 0);
  if Result then
    AValue := UInt32(FMetadata[Index].IntValue);
end;

function TTaktGGUFFile.TryGetInt32(const AKey: UTF8String;
  out AValue: Int32): Boolean;
var
  Index: Integer;
begin
  AValue := 0;
  Result := TryFindMetadataEntry(AKey,
    [gvtInt8, gvtUInt8, gvtInt16, gvtUInt16, gvtInt32, gvtUInt32], Index);
  if Result then
    AValue := Int32(FMetadata[Index].IntValue);
end;

function TTaktGGUFFile.TryGetFloat32(const AKey: UTF8String;
  out AValue: Single): Boolean;
var
  Index: Integer;
begin
  AValue := 0.0;
  Result := TryFindMetadataEntry(AKey, [gvtFloat32, gvtFloat64], Index);
  if Result then
    AValue := Single(FMetadata[Index].FloatValue);
end;

function TTaktGGUFFile.TryGetBool(const AKey: UTF8String;
  out AValue: Boolean): Boolean;
var
  Index: Integer;
begin
  AValue := False;
  Result := TryFindMetadataEntry(AKey, [gvtBool], Index);
  if Result then
    AValue := FMetadata[Index].BoolValue;
end;

function TTaktGGUFFile.TryGetStringArray(const AKey: UTF8String;
  out AValues: TUTF8StringArray): Boolean;
var
  Index: Integer;
begin
  SetLength(AValues, 0);
  Result := TryFindMetadataEntry(AKey, [gvtArray], Index) and
    (FMetadata[Index].ElementType = gvtString);
  if Result then
    AValues := FMetadata[Index].StringArray;
end;

function TTaktGGUFFile.TryGetInt32Array(const AKey: UTF8String;
  out AValues: TInt32Array): Boolean;
var
  Index: Integer;
begin
  SetLength(AValues, 0);
  Result := TryFindMetadataEntry(AKey, [gvtArray], Index) and
    (FMetadata[Index].ElementType in [gvtInt32, gvtUInt32]);
  if Result then
    AValues := FMetadata[Index].IntArray;
end;

function TTaktGGUFFile.FindMetadataKeysWithPrefix(
  const APrefix: UTF8String): TUTF8StringArray;
var
  I: Integer;
  Count: Integer;
  PrefixLength: Integer;
begin
  SetLength(Result, 0);
  Count := 0;
  PrefixLength := Length(APrefix);
  for I := 0 to High(FMetadata) do
    if Copy(FMetadata[I].Key, 1, PrefixLength) = APrefix then
    begin
      SetLength(Result, Count + 1);
      Result[Count] := FMetadata[I].Key;
      Inc(Count);
    end;
end;

function TTaktGGUFFile.ReadTensorRawByInfo(const AInfo: TGGUFTensorInfo;
  out ABytes: TBytes): Boolean;
begin
  SetLength(ABytes, 0);
  if AInfo.ByteSize = 0 then
    Exit(True);
  if (AInfo.AbsoluteOffset > UInt64(FStreamSize)) or
    (UInt64(AInfo.ByteSize) > UInt64(FStreamSize) - AInfo.AbsoluteOffset) then
    Exit(False);
  SetLength(ABytes, AInfo.ByteSize);
  FStream.Position := Int64(AInfo.AbsoluteOffset);
  Result := ReadBytesExact(@ABytes[0], AInfo.ByteSize);
end;

function TTaktGGUFFile.ReadTensorRaw(const AName: UTF8String;
  out ABytes: TBytes): Boolean;
var
  Info: TGGUFTensorInfo;
begin
  SetLength(ABytes, 0);
  if not TryFindTensor(AName, Info) then
    Exit(False);
  Result := ReadTensorRawByInfo(Info, ABytes);
end;

function TTaktGGUFFile.ReadTensorFloat32(const AName: UTF8String;
  out AValues: TSingleArray): Boolean;
var
  Info: TGGUFTensorInfo;
  RawBytes: TBytes;
  I: Int64;
  HalfBits: UInt16;
begin
  SetLength(AValues, 0);
  if not TryFindTensor(AName, Info) then
    Exit(False);
  if not ReadTensorRawByInfo(Info, RawBytes) then
    Exit(False);
  if Info.ElementCount = 0 then
    Exit(True);

  SetLength(AValues, Info.ElementCount);
  case Info.TensorType of
    GGML_TYPE_F32:
      Move(RawBytes[0], AValues[0], Info.ByteSize);
    GGML_TYPE_F16:
      for I := 0 to Info.ElementCount - 1 do
      begin
        Move(RawBytes[I * 2], HalfBits, 2);
        AValues[I] := TaktHalfToSingle(HalfBits);
      end;
    GGML_TYPE_BF16:
      for I := 0 to Info.ElementCount - 1 do
      begin
        Move(RawBytes[I * 2], HalfBits, 2);
        AValues[I] := TaktBFloat16ToSingle(HalfBits);
      end;
    GGML_TYPE_Q8_0:
      TaktDequantizeQ8_0ToSingle(@RawBytes[0], @AValues[0], Info.ElementCount);
  else
    raise Exception.CreateFmt(
      'Tensor "%s" has unsupported GGML type %d for Float32 read',
      [string(AName), Info.TensorType]);
  end;
  Result := True;
end;

end.
