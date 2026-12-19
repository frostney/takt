library takt;

{$I ../units/Takt.Shared.inc}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Takt.CABI;

{$IFDEF DARWIN}
exports
  TaktCABIVersion name '_takt_version',
  TaktCABILastError name '_takt_last_error',
  TaktCABIFreeString name '_takt_free_string',
  TaktCABIModelLoadFile name '_takt_model_load_file',
  TaktCABIModelLoadReference name '_takt_model_load_reference',
  TaktCABIModelInfoJSON name '_takt_model_info_json',
  TaktCABIModelIsLoaded name '_takt_model_is_loaded',
  TaktCABIModelUnload name '_takt_model_unload',
  TaktCABIModelFree name '_takt_model_free',
  TaktCABIEngineCreate name '_takt_engine_create',
  TaktCABIEngineDecideJSON name '_takt_engine_decide_json',
  TaktCABIEngineDecideBatchJSON name '_takt_engine_decide_batch_json',
  TaktCABIEngineFree name '_takt_engine_free';
{$ELSE}
exports
  TaktCABIVersion name 'takt_version',
  TaktCABILastError name 'takt_last_error',
  TaktCABIFreeString name 'takt_free_string',
  TaktCABIModelLoadFile name 'takt_model_load_file',
  TaktCABIModelLoadReference name 'takt_model_load_reference',
  TaktCABIModelInfoJSON name 'takt_model_info_json',
  TaktCABIModelIsLoaded name 'takt_model_is_loaded',
  TaktCABIModelUnload name 'takt_model_unload',
  TaktCABIModelFree name 'takt_model_free',
  TaktCABIEngineCreate name 'takt_engine_create',
  TaktCABIEngineDecideJSON name 'takt_engine_decide_json',
  TaktCABIEngineDecideBatchJSON name 'takt_engine_decide_batch_json',
  TaktCABIEngineFree name 'takt_engine_free';
{$ENDIF}

begin
  // Enable atomic reference counting across foreign host threads (required on
  // x86_64 where HookThread does not set IsMultiThread).
  IsMultiThread := True;
end.
