library takt;

{$I ../units/Takt.Shared.inc}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Takt.CABI;

const
  SYMBOL_PREFIX = {$IFDEF DARWIN}'_'{$ELSE}''{$ENDIF};

exports
  TaktCABIVersion name SYMBOL_PREFIX + 'takt_version',
  TaktCABILastError name SYMBOL_PREFIX + 'takt_last_error',
  TaktCABIFreeString name SYMBOL_PREFIX + 'takt_free_string',
  TaktCABIModelLoadFile name SYMBOL_PREFIX + 'takt_model_load_file',
  TaktCABIModelLoadReference name SYMBOL_PREFIX + 'takt_model_load_reference',
  TaktCABIModelInfoJSON name SYMBOL_PREFIX + 'takt_model_info_json',
  TaktCABIModelIsLoaded name SYMBOL_PREFIX + 'takt_model_is_loaded',
  TaktCABIModelUnload name SYMBOL_PREFIX + 'takt_model_unload',
  TaktCABIModelFree name SYMBOL_PREFIX + 'takt_model_free',
  TaktCABIEngineCreate name SYMBOL_PREFIX + 'takt_engine_create',
  TaktCABIEngineDecideJSON name SYMBOL_PREFIX + 'takt_engine_decide_json',
  TaktCABIEngineDecideBatchJSON name SYMBOL_PREFIX + 'takt_engine_decide_batch_json',
  TaktCABIEngineFree name SYMBOL_PREFIX + 'takt_engine_free';

begin
  // Enable atomic reference counting across foreign host threads (x86_64
  // HookThread does not set IsMultiThread). This does not trigger BeginThread
  // lazy-init hooks such as Unix timezone locking, which takt does not use.
  IsMultiThread := True;
end.
