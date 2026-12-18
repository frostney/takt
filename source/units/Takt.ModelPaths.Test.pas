program Takt.ModelPaths.Test;

{$I Takt.Shared.inc}

uses
  Classes,
  SysUtils,

  Takt.ModelPaths,
  TestingPascalLibrary;

type
  TModelPathsSuite = class(TTestSuite)
  public
    procedure SetupTests; override;
    procedure TestExplicitFileAndDirectoryResolution;
    procedure TestSHA256Verification;
  end;

procedure TModelPathsSuite.TestExplicitFileAndDirectoryResolution;
var
  TempDir: string;
  ModelFile: string;
  Resolved: string;
  Content: TStringList;
begin
  TempDir := IncludeTrailingPathDelimiter(GetTempDir(False)) +
    'takt-modelpaths-' + IntToStr(GetTickCount64);
  ForceDirectories(TempDir);
  ModelFile := IncludeTrailingPathDelimiter(TempDir) + 'sample.gguf';
  Content := TStringList.Create;
  try
    Content.Text := 'abc';
    Content.SaveToFile(ModelFile);
    Expect<Boolean>(TaktResolveModelPath(ModelFile, '', Resolved)).ToBe(True);
    Expect<string>(Resolved).ToBe(ExpandFileName(ModelFile));

    Expect<Boolean>(TaktResolveModelPath(TempDir, 'sample.gguf', Resolved))
      .ToBe(True);
    Expect<string>(Resolved).ToBe(ExpandFileName(ModelFile));

    Expect<Boolean>(TaktResolveModelPath(TempDir, 'missing.gguf', Resolved))
      .ToBe(False);
  finally
    Content.Free;
    DeleteFile(ModelFile);
    RemoveDir(TempDir);
  end;
end;

procedure TModelPathsSuite.TestSHA256Verification;
var
  TempFile: string;
  Stream: TFileStream;
  Bytes: RawByteString;
  ActualHex: UTF8String;
begin
  TempFile := IncludeTrailingPathDelimiter(GetTempDir(False)) +
    'takt-sha-' + IntToStr(GetTickCount64) + '.bin';
  Bytes := 'abc';
  Stream := TFileStream.Create(TempFile, fmCreate);
  try
    Stream.WriteBuffer(Bytes[1], Length(Bytes));
  finally
    Stream.Free;
  end;
  try
    Expect<Boolean>(TaktVerifyFileSHA256(TempFile,
      'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      ActualHex)).ToBe(True);
    Expect<Boolean>(TaktVerifyFileSHA256(TempFile,
      '0000000000000000000000000000000000000000000000000000000000000000',
      ActualHex)).ToBe(False);
  finally
    DeleteFile(TempFile);
  end;
end;

procedure TModelPathsSuite.SetupTests;
begin
  Test('resolve explicit file and directory paths',
    TestExplicitFileAndDirectoryResolution);
  Test('verify file SHA-256 digest', TestSHA256Verification);
end;

begin
  TestRunnerProgram.AddSuite(
    TModelPathsSuite.Create('Takt.ModelPaths: local lookup and checksum'));
  TestRunnerProgram.Run;
end.
