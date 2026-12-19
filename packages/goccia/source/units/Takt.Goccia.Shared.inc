{ Shared compiler directives for GocciaScript bridge units under
  packages/goccia/. GocciaScript's engine (Goccia.Embed, Goccia.Core,
  Goccia.VM) compiles in delphiunicode (string = UnicodeString) with
  NOFASTMATH; bridge units match that mode and convert explicitly at the
  Takt.Engine UTF8String boundary. }
{$mode delphiunicode}
{$H+}
{$modeswitch advancedrecords}
{$POINTERMATH ON}
{$IFDEF PRODUCTION}
  {$optimization autoInline}
  {$OPTIMIZATION NOFASTMATH}
  {$overflowchecks off}
  {$rangechecks off}
  {$S-}
  {$OBJECTCHECKS OFF}
  {$C-}
{$ELSE}
  {$overflowchecks on}
  {$rangechecks on}
  {$S+}
  {$OBJECTCHECKS ON}
  {$C+}
{$ENDIF}
