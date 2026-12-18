unit Takt.GGUF;

{$I Takt.Shared.inc}

interface

uses
  Classes,
  Generics.Collections,
  SysUtils,

  Takt.CPU.Math,
  Takt.Quant;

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

  TGGMLTensorType = (
    ggmlF32 = 0,
    ggmlF16 = 1,
    ggmlQ4_0 = 2,
    ggmlQ4_1 = 3,
    ggmlQ5_0 = 6,
    ggmlQ5_1 = 7,
    ggmlQ8_0 = 8,
    ggmlQ8_1 = 9,
    ggmlBF16 = 30
  );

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
    FVersion: UInt32;
    FAlignment: UInt64;
    FDataSectionOffset: UInt64;
    FMetadata: array of TGGUFMetadataEntry;
    FMetadataIndex: TDictionary<UTF8String, Integer>;
    FTensors: array of TGGUFTensorInfo;
    FTensorIndex: TDictionary<UTF8String, Integer>;
    function ReadBytesExact(const ABuffer: Pointer;
      const ACount: SizeInt): Boolean;
    function ReadUInt32Value: UInt32;
    function ReadUInt64Value: UInt64;
    function ReadStringValue: UTF8String;
    procedure ReadScalarIntoEntry(const AValueType: TGGUFValueType;
      var AEntry: TGGUFMetadataEntry);
    procedure SkipValue(const AValueType: TGGUFValueType);
    procedure ReadArrayIntoEntry(var AEntry: TGGUFMetadataEntry);
    procedure ParseHeader;
    procedure ParseMetadata(const ACount: UInt64);
    procedure ParseTensors(const ACount: UInt64);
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

const
  GGUF_MAGIC_LE = $46554747; // 'GGUF' in little-endian
  GGUF_DEFAULT_ALIGNMENT = 32;

constructor TTaktGGUFFile.CreateFromStream(const AStream: TStream;
  const AOwnsStream: Boolean);
begin
  inherited Create;
  FStream := AStream;
  FOwnsStream := AOwnsStream;
  FAlignment := GGUF_DEFAULT_ALIGNMENT;
  FMetadataIndex := TDictionary<UTF8String, Integer>.Create;
  FTensorIndex := TDictionary<UTF8String, Integer>.Create;
  ParseHeader;
end;

constructor TTaktGGUFFile.CreateFromFile(const AFilePath: string);
var
  FileStream: TFileStream;
begin
  FileStream := TFileStream.Create(AFilePath, fmOpenRead or fmShareDenyNone);
  try
    CreateFromStream(FileStream, True);
  except
    FileStream.Free;
    raise;
  end;
end;

destructor TTaktGGUFFile.Destroy;
begin
  FTensorIndex.Free;
  FMetadataIndex.Free;
  if FOwnsStream then
    FStream.Free;
  inherited Destroy;
end;

function TTaktGGUFFile.ReadBytesExact(const ABuffer: Pointer;
  const ACount: SizeInt): Boolean;
begin
  if ACount = 0 then
    Exit(True);
  Result := FStream.Read(ABuffer^, ACount) = ACount;
end;

function TTaktGGUFFile.ReadUInt32Value: UInt32;
begin
  Result := 0;
  if not ReadBytesExact(@Result, SizeOf(Result)) then
    raise Exception.Create('Unexpected EOF reading GGUF UInt32');
end;

function TTaktGGUFFile.ReadUInt64Value: UInt64;
begin
  Result := 0;
  if not ReadBytesExact(@Result, SizeOf(Result)) then
    raise Exception.Create('Unexpected EOF reading GGUF UInt64');
end;

function TTaktGGUFFile.ReadStringValue: UTF8String;
var
  ByteLength: UInt64;
begin
  ByteLength := ReadUInt64Value;
  if ByteLength = 0 then
    Exit('');
  SetLength(Result, ByteLength);
  if not ReadBytesExact(@Result[1], ByteLength) then
    raise Exception.Create('Unexpected EOF reading GGUF string');
end;

procedure TTaktGGUFFile.ReadScalarIntoEntry(const AValueType: TGGUFValueType;
  var AEntry: TGGUFMetadataEntry);
var
  ValU8: Byte;
  ValI8: ShortInt;
  ValU16: UInt16;
  ValI16: SmallInt;
  ValU32: UInt32;
  ValI32: Int32;
  ValF32: Single;
  ValU64: UInt64;
  ValI64: Int64;
  ValF64: Double;
begin
  case AValueType of
    gvtUInt8:
      begin
        if not ReadBytesExact(@ValU8, 1) then
          raise Exception.Create('Unexpected EOF reading GGUF UInt8');
        AEntry.UIntValue := ValU8;
        AEntry.IntValue := ValU8;
      end;
    gvtInt8:
      begin
        if not ReadBytesExact(@ValI8, 1) then
          raise Exception.Create('Unexpected EOF reading GGUF Int8');
        AEntry.IntValue := ValI8;
      end;
    gvtUInt16:
      begin
        if not ReadBytesExact(@ValU16, 2) then
          raise Exception.Create('Unexpected EOF reading GGUF UInt16');
        AEntry.UIntValue := ValU16;
        AEntry.IntValue := ValU16;
      end;
    gvtInt16:
      begin
        if not ReadBytesExact(@ValI16, 2) then
          raise Exception.Create('Unexpected EOF reading GGUF Int16');
        AEntry.IntValue := ValI16;
      end;
    gvtUInt32:
      begin
        ValU32 := ReadUInt32Value;
        AEntry.UIntValue := ValU32;
        AEntry.IntValue := ValU32;
      end;
    gvtInt32:
      begin
        ValI32 := Int32(ReadUInt32Value);
        AEntry.IntValue := ValI32;
      end;
    gvtFloat32:
      begin
        ValF32 := 0.0;
        if not ReadBytesExact(@ValF32, 4) then
          raise Exception.Create('Unexpected EOF reading GGUF Float32');
        AEntry.FloatValue := ValF32;
      end;
    gvtBool:
      begin
        if not ReadBytesExact(@ValU8, 1) then
          raise Exception.Create('Unexpected EOF reading GGUF Bool');
        AEntry.BoolValue := ValU8 <> 0;
        AEntry.IntValue := Ord(AEntry.BoolValue);
      end;
    gvtString:
      AEntry.StringValue := ReadStringValue;
    gvtUInt64:
      begin
        ValU64 := ReadUInt64Value;
        AEntry.UIntValue := ValU64;
        AEntry.IntValue := Int64(ValU64);
      end;
    gvtInt64:
      begin
        ValI64 := Int64(ReadUInt64Value);
        AEntry.IntValue := ValI64;
      end;
    gvtFloat64:
      begin
        ValF64 := 0.0;
        if not ReadBytesExact(@ValF64, 8) then
          raise Exception.Create('Unexpected EOF reading GGUF Float64');
        AEntry.FloatValue := ValF64;
      end;
  else
    raise Exception.CreateFmt('Unsupported GGUF scalar type %d',
      [Ord(AValueType)]);
  end;
end;

procedure TTaktGGUFFile.SkipValue(const AValueType: TGGUFValueType);
var
  Dummy: TGGUFMetadataEntry;
  ElementTypeRaw: UInt32;
  ElementCount: UInt64;
  I: UInt64;
begin
  if AValueType = gvtArray then
  begin
    ElementTypeRaw := ReadUInt32Value;
    ElementCount := ReadUInt64Value;
    for I := 1 to ElementCount do
      SkipValue(TGGUFValueType(ElementTypeRaw));
    Exit;
  end;
  Dummy := Default(TGGUFMetadataEntry);
  ReadScalarIntoEntry(AValueType, Dummy);
end;

procedure TTaktGGUFFile.ReadArrayIntoEntry(var AEntry: TGGUFMetadataEntry);
var
  ElementTypeRaw: UInt32;
  ElementCount: UInt64;
  I: UInt64;
begin
  ElementTypeRaw := ReadUInt32Value;
  ElementCount := ReadUInt64Value;
  AEntry.ElementType := TGGUFValueType(ElementTypeRaw);

  if AEntry.ElementType = gvtString then
  begin
    SetLength(AEntry.StringArray, ElementCount);
    for I := 0 to ElementCount - 1 do
      AEntry.StringArray[I] := ReadStringValue;
    Exit;
  end;

  if (AEntry.ElementType = gvtInt32) or (AEntry.ElementType = gvtUInt32) then
  begin
    SetLength(AEntry.IntArray, ElementCount);
    for I := 0 to ElementCount - 1 do
      AEntry.IntArray[I] := Int32(ReadUInt32Value);
    Exit;
  end;

  for I := 1 to ElementCount do
    SkipValue(AEntry.ElementType);
end;

procedure TTaktGGUFFile.ParseMetadata(const ACount: UInt64);
var
  I: UInt64;
  Entry: TGGUFMetadataEntry;
  RawType: UInt32;
begin
  SetLength(FMetadata, ACount);
  for I := 0 to ACount - 1 do
  begin
    Entry := Default(TGGUFMetadataEntry);
    Entry.Key := ReadStringValue;
    RawType := ReadUInt32Value;
    Entry.ValueType := TGGUFValueType(RawType);
    if Entry.ValueType = gvtArray then
      ReadArrayIntoEntry(Entry)
    else
      ReadScalarIntoEntry(Entry.ValueType, Entry);
    FMetadata[I] := Entry;
    FMetadataIndex.AddOrSetValue(Entry.Key, Integer(I));
  end;
end;

procedure TTaktGGUFFile.ParseTensors(const ACount: UInt64);
var
  I: UInt64;
  DimIndex: UInt32;
  Info: TGGUFTensorInfo;
  Elements: Int64;
  AlignmentValue: UInt32;
  Remainder: UInt64;
begin
  SetLength(FTensors, ACount);
  for I := 0 to ACount - 1 do
  begin
    Info := Default(TGGUFTensorInfo);
    Info.Name := ReadStringValue;
    Info.DimensionCount := ReadUInt32Value;
    if Info.DimensionCount > 4 then
      raise Exception.CreateFmt('GGUF tensor "%s" exceeds 4 dimensions',
        [string(Info.Name)]);
    Elements := 1;
    for DimIndex := 0 to Info.DimensionCount - 1 do
    begin
      Info.Dimensions[DimIndex] := ReadUInt64Value;
      Elements := Elements * Int64(Info.Dimensions[DimIndex]);
    end;
    Info.TensorType := ReadUInt32Value;
    Info.RelativeOffset := ReadUInt64Value;
    Info.ElementCount := Elements;
    Info.ByteSize := TaktGGMLTensorByteSize(Info.TensorType, Elements);
    FTensors[I] := Info;
    FTensorIndex.AddOrSetValue(Info.Name, Integer(I));
  end;

  if TryGetUInt32('general.alignment', AlignmentValue) and
    (AlignmentValue > 0) then
    FAlignment := AlignmentValue
  else
    FAlignment := GGUF_DEFAULT_ALIGNMENT;

  FDataSectionOffset := UInt64(FStream.Position);
  Remainder := FDataSectionOffset mod FAlignment;
  if Remainder <> 0 then
    FDataSectionOffset := FDataSectionOffset + (FAlignment - Remainder);

  for I := 0 to ACount - 1 do
    FTensors[I].AbsoluteOffset := FDataSectionOffset +
      FTensors[I].RelativeOffset;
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

function TTaktGGUFFile.TryGetString(const AKey: UTF8String;
  out AValue: UTF8String): Boolean;
var
  Index: Integer;
begin
  AValue := '';
  if FMetadataIndex.TryGetValue(AKey, Index) and
    (FMetadata[Index].ValueType = gvtString) then
  begin
    AValue := FMetadata[Index].StringValue;
    Exit(True);
  end;
  Result := False;
end;

function TTaktGGUFFile.TryGetUInt32(const AKey: UTF8String;
  out AValue: UInt32): Boolean;
var
  Index: Integer;
begin
  AValue := 0;
  if FMetadataIndex.TryGetValue(AKey, Index) and
    (FMetadata[Index].ValueType in [gvtUInt8, gvtUInt16, gvtUInt32, gvtInt32]) then
  begin
    AValue := UInt32(FMetadata[Index].IntValue);
    Exit(True);
  end;
  Result := False;
end;

function TTaktGGUFFile.TryGetInt32(const AKey: UTF8String;
  out AValue: Int32): Boolean;
var
  Index: Integer;
begin
  AValue := 0;
  if FMetadataIndex.TryGetValue(AKey, Index) and
    (FMetadata[Index].ValueType in [gvtInt8, gvtUInt8, gvtInt16, gvtUInt16,
      gvtInt32, gvtUInt32]) then
  begin
    AValue := Int32(FMetadata[Index].IntValue);
    Exit(True);
  end;
  Result := False;
end;

function TTaktGGUFFile.TryGetFloat32(const AKey: UTF8String;
  out AValue: Single): Boolean;
var
  Index: Integer;
begin
  AValue := 0.0;
  if FMetadataIndex.TryGetValue(AKey, Index) and
    (FMetadata[Index].ValueType in [gvtFloat32, gvtFloat64]) then
  begin
    AValue := Single(FMetadata[Index].FloatValue);
    Exit(True);
  end;
  Result := False;
end;

function TTaktGGUFFile.TryGetBool(const AKey: UTF8String;
  out AValue: Boolean): Boolean;
var
  Index: Integer;
begin
  AValue := False;
  if FMetadataIndex.TryGetValue(AKey, Index) and
    (FMetadata[Index].ValueType = gvtBool) then
  begin
    AValue := FMetadata[Index].BoolValue;
    Exit(True);
  end;
  Result := False;
end;

function TTaktGGUFFile.TryGetStringArray(const AKey: UTF8String;
  out AValues: TUTF8StringArray): Boolean;
var
  Index: Integer;
begin
  SetLength(AValues, 0);
  if FMetadataIndex.TryGetValue(AKey, Index) and
    (FMetadata[Index].ValueType = gvtArray) and
    (FMetadata[Index].ElementType = gvtString) then
  begin
    AValues := FMetadata[Index].StringArray;
    Exit(True);
  end;
  Result := False;
end;

function TTaktGGUFFile.TryGetInt32Array(const AKey: UTF8String;
  out AValues: TInt32Array): Boolean;
var
  Index: Integer;
begin
  SetLength(AValues, 0);
  if FMetadataIndex.TryGetValue(AKey, Index) and
    (FMetadata[Index].ValueType = gvtArray) and
    (FMetadata[Index].ElementType in [gvtInt32, gvtUInt32]) then
  begin
    AValues := FMetadata[Index].IntArray;
    Exit(True);
  end;
  Result := False;
end;

function TTaktGGUFFile.FindMetadataKeysWithPrefix(
  const APrefix: UTF8String): TUTF8StringArray;
var
  I: Integer;
  Count: Integer;
  PrefixLen: Integer;
begin
  SetLength(Result, 0);
  Count := 0;
  PrefixLen := Length(APrefix);
  for I := 0 to High(FMetadata) do
    if Copy(FMetadata[I].Key, 1, PrefixLen) = APrefix then
    begin
      SetLength(Result, Count + 1);
      Result[Count] := FMetadata[I].Key;
      Inc(Count);
    end;
end;

function TTaktGGUFFile.ReadTensorRaw(const AName: UTF8String;
  out ABytes: TBytes): Boolean;
var
  Info: TGGUFTensorInfo;
begin
  SetLength(ABytes, 0);
  if not TryFindTensor(AName, Info) then
    Exit(False);
  SetLength(ABytes, Info.ByteSize);
  FStream.Position := Int64(Info.AbsoluteOffset);
  Result := ReadBytesExact(@ABytes[0], Info.ByteSize);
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
  if not ReadTensorRaw(AName, RawBytes) then
    Exit(False);

  SetLength(AValues, Info.ElementCount);
  case Info.TensorType of
    Ord(ggmlF32):
      Move(RawBytes[0], AValues[0], Info.ByteSize);
    Ord(ggmlF16):
      for I := 0 to Info.ElementCount - 1 do
      begin
        Move(RawBytes[I * 2], HalfBits, 2);
        AValues[I] := TaktHalfToSingle(HalfBits);
      end;
    Ord(ggmlBF16):
      for I := 0 to Info.ElementCount - 1 do
      begin
        Move(RawBytes[I * 2], HalfBits, 2);
        AValues[I] := TaktBFloat16ToSingle(HalfBits);
      end;
    Ord(ggmlQ8_0):
      TaktDequantizeQ8_0ToSingle(@RawBytes[0], @AValues[0], Info.ElementCount);
  else
    raise Exception.CreateFmt(
      'Tensor "%s" has unsupported GGML type %d for Float32 read',
      [string(AName), Info.TensorType]);
  end;
  Result := True;
end;

end.
