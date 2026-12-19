{$mode delphi}
{$H+}
{$modeswitch advancedrecords}
{$IFDEF PRODUCTION}
  {$optimization autoInline}
  {$overflowchecks off}
  {$rangechecks off}
  {$S-}
  {$OBJECTCHECKS OFF}
  {$C-}
{$ELSE}
  {$overflowchecks on}
  {$rangechecks on}
  {$IFDEF TAKT_SHARED_LIBRARY}
    {$S-}
  {$ELSE}
    {$S+}
  {$ENDIF}
  {$OBJECTCHECKS ON}
  {$C+}
{$ENDIF}
