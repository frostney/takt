unit Takt.ModelPaths;

{$I Takt.Shared.inc}

interface

const
  TAKT_MODEL_PATH_ENV = 'TAKT_MODEL_PATH';
  TAKT_CACHE_SUBDIR = 'takt';

function TaktDefaultCacheDirectory: string;
function TaktResolveModelPath(const AExplicitPath, AModelFileName: string;
  out AResolvedPath: string): Boolean;
function TaktVerifyFileSHA256(const AFilePath: string;
  const AExpectedHex: UTF8String; out AActualHex: UTF8String): Boolean;

implementation

uses
  SysUtils,

  Takt.SHA256;

function TaktDefaultCacheDirectory: string;
var
  CacheRoot: string;
  HomeDirectory: string;
begin
  CacheRoot := Trim(GetEnvironmentVariable('XDG_CACHE_HOME'));
  if CacheRoot <> '' then
    Exit(IncludeTrailingPathDelimiter(CacheRoot) + TAKT_CACHE_SUBDIR);

  HomeDirectory := Trim(GetEnvironmentVariable('HOME'));
  if HomeDirectory <> '' then
    Exit(IncludeTrailingPathDelimiter(HomeDirectory) + '.cache' +
      DirectorySeparator + TAKT_CACHE_SUBDIR);

  Result := TAKT_CACHE_SUBDIR;
end;

function TryResolveCandidate(const ACandidate, AModelFileName: string;
  out AResolvedPath: string): Boolean;
var
  Expanded: string;
  NestedPath: string;
begin
  AResolvedPath := '';
  if Trim(ACandidate) = '' then
    Exit(False);

  Expanded := ExpandFileName(ACandidate);
  if FileExists(Expanded) then
  begin
    AResolvedPath := Expanded;
    Exit(True);
  end;

  if (AModelFileName <> '') and DirectoryExists(Expanded) then
  begin
    NestedPath := IncludeTrailingPathDelimiter(Expanded) + AModelFileName;
    if FileExists(NestedPath) then
    begin
      AResolvedPath := ExpandFileName(NestedPath);
      Exit(True);
    end;
  end;

  Result := False;
end;

function TaktResolveModelPath(const AExplicitPath, AModelFileName: string;
  out AResolvedPath: string): Boolean;
var
  EnvPath: string;
  ExecutableDirectory: string;
  BundleResourcesPath: string;
  CachePath: string;
begin
  AResolvedPath := '';

  if Trim(AExplicitPath) <> '' then
    Exit(TryResolveCandidate(AExplicitPath, AModelFileName, AResolvedPath));

  EnvPath := Trim(GetEnvironmentVariable(TAKT_MODEL_PATH_ENV));
  if TryResolveCandidate(EnvPath, AModelFileName, AResolvedPath) then
    Exit(True);

  if AModelFileName <> '' then
  begin
    ExecutableDirectory := ExtractFileDir(ParamStr(0));
    if ExecutableDirectory <> '' then
    begin
      BundleResourcesPath := IncludeTrailingPathDelimiter(ExecutableDirectory) +
        '..' + DirectorySeparator + 'Resources';
      if TryResolveCandidate(BundleResourcesPath, AModelFileName,
        AResolvedPath) then
        Exit(True);
    end;

    CachePath := TaktDefaultCacheDirectory;
    if TryResolveCandidate(CachePath, AModelFileName, AResolvedPath) then
      Exit(True);
  end;

  Result := False;
end;

function TaktVerifyFileSHA256(const AFilePath: string;
  const AExpectedHex: UTF8String; out AActualHex: UTF8String): Boolean;
var
  ExpectedNormalized: string;
begin
  AActualHex := '';
  if not FileExists(AFilePath) then
    Exit(False);

  AActualHex := TaktSHA256File(AFilePath);
  ExpectedNormalized := LowerCase(Trim(string(AExpectedHex)));
  if ExpectedNormalized = '' then
    Exit(True);
  Result := LowerCase(string(AActualHex)) = ExpectedNormalized;
end;

end.
