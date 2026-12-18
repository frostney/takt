program Takt.SHA256.Test;

{$I Takt.Shared.inc}

uses
  Classes,
  SysUtils,

  Takt.SHA256,
  TestingPascalLibrary;

type
  TSHA256Suite = class(TTestSuite)
  public
    procedure SetupTests; override;
    procedure TestEmptyVector;
    procedure TestAbcVector;
    procedure TestMultiBlockVector;
    procedure TestStreamHashing;
  end;

procedure TSHA256Suite.TestEmptyVector;
begin
  Expect<string>(string(TaktSHA256String(''))).ToBe(
    'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855');
end;

procedure TSHA256Suite.TestAbcVector;
begin
  Expect<string>(string(TaktSHA256String('abc'))).ToBe(
    'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
end;

procedure TSHA256Suite.TestMultiBlockVector;
begin
  Expect<string>(string(TaktSHA256String(
    'abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq'))).ToBe(
    '248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1');
end;

procedure TSHA256Suite.TestStreamHashing;
var
  Stream: TMemoryStream;
  Payload: RawByteString;
begin
  Payload := 'The quick brown fox jumps over the lazy dog';
  Stream := TMemoryStream.Create;
  try
    Stream.WriteBuffer(Payload[1], Length(Payload));
    Stream.Position := 0;
    Expect<string>(string(TaktSHA256Stream(Stream))).ToBe(
      'd7a8fbb307d7809469ca9abcb0082e4f8d5651e46d3cdb762d02d0bf37c9e592');
  finally
    Stream.Free;
  end;
end;

procedure TSHA256Suite.SetupTests;
begin
  Test('FIPS 180-4 empty vector', TestEmptyVector);
  Test('FIPS 180-4 abc vector', TestAbcVector);
  Test('FIPS 180-4 multi-block vector', TestMultiBlockVector);
  Test('stream hashing matches standard digest', TestStreamHashing);
end;

begin
  TestRunnerProgram.AddSuite(TSHA256Suite.Create('Takt.SHA256: digests'));
  TestRunnerProgram.Run;
end.
