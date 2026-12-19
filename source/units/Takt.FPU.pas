unit Takt.FPU;

{$I Takt.Shared.inc}

interface

{$IFDEF CPUAARCH64}
type
  TTaktFPUState = UInt64;
{$ELSE}
type
  TTaktFPUState = Cardinal;
{$ENDIF}

{ Reads the calling thread's hardware floating-point control register without
  touching any FPC RTL threadvar (safe before HookThread/InitThread on foreign
  host threads in a shared library). }
function TaktReadHardwareFPUState: TTaktFPUState; inline;

{ Restores a previously saved hardware floating-point control register value. }
procedure TaktRestoreHardwareFPUState(const ASavedState: TTaktFPUState); inline;

{ Saves the calling thread's FPU state and masks hardware FP exception traps. }
function TaktEnterMaskedFPU: TTaktFPUState; inline;

implementation

{$IFDEF CPUAARCH64}
const
  AARCH64_FPCR_TRAP_BITS = UInt64($9F00);

function ReadHardwareFPCR: UInt64; assembler; nostackframe;
asm
  mrs x0, fpcr
end;

procedure WriteHardwareFPCR(AValue: UInt64); assembler; nostackframe;
asm
  msr fpcr, x0
end;

function TaktReadHardwareFPUState: TTaktFPUState;
begin
  Result := ReadHardwareFPCR;
end;

procedure TaktRestoreHardwareFPUState(const ASavedState: TTaktFPUState);
begin
  if ReadHardwareFPCR <> ASavedState then
    WriteHardwareFPCR(ASavedState);
end;

function TaktEnterMaskedFPU: TTaktFPUState;
begin
  Result := ReadHardwareFPCR;
  if (Result and AARCH64_FPCR_TRAP_BITS) <> 0 then
    WriteHardwareFPCR(Result and not AARCH64_FPCR_TRAP_BITS);
end;

{$ELSE}

function TaktReadHardwareFPUState: TTaktFPUState;
begin
  Result := 0;
end;

procedure TaktRestoreHardwareFPUState(const ASavedState: TTaktFPUState);
begin
  if ASavedState <> 0 then
  begin
    // Hardware FPCR save/restore is only required on AArch64.
  end;
end;

function TaktEnterMaskedFPU: TTaktFPUState;
begin
  Result := 0;
end;
{$ENDIF}

end.
