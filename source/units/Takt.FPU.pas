unit Takt.FPU;

{$I Takt.Shared.inc}
{$S-}

interface

type
  TTaktFPUState = UInt64;

{ Reads the calling thread's hardware floating-point control register(s)
  without touching any FPC RTL threadvar (safe before HookThread/InitThread on
  foreign host threads in a shared library). }
function TaktReadHardwareFPUState: TTaktFPUState; inline;

{ Restores previously saved hardware floating-point control register(s). }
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

{$ELSEIF defined(CPUX86_64)}
{$ASMMODE INTEL}
const
  X86_MXCSR_MASK_ALL = UInt32($1F80);
  X86_FCW_MASK_ALL = UInt16($003F);

function ReadHardwareX86FPU: UInt64;
var
  MXCSRValue: UInt32;
  ControlWordValue: UInt16;
begin
  MXCSRValue := 0;
  ControlWordValue := 0;
  asm
    stmxcsr [MXCSRValue]
    fnstcw [ControlWordValue]
  end;
  Result := UInt64(MXCSRValue) or (UInt64(ControlWordValue) shl 32);
end;

procedure WriteHardwareX86FPU(const AValue: UInt64);
var
  MXCSRValue: UInt32;
  ControlWordValue: UInt16;
begin
  MXCSRValue := UInt32(AValue and $FFFFFFFF);
  ControlWordValue := UInt16((AValue shr 32) and $FFFF);
  asm
    ldmxcsr [MXCSRValue]
    fldcw [ControlWordValue]
  end;
end;

function TaktReadHardwareFPUState: TTaktFPUState;
begin
  Result := ReadHardwareX86FPU;
end;

procedure TaktRestoreHardwareFPUState(const ASavedState: TTaktFPUState);
begin
  if ReadHardwareX86FPU <> ASavedState then
    WriteHardwareX86FPU(ASavedState);
end;

function TaktEnterMaskedFPU: TTaktFPUState;
var
  MaskedMXCSR: UInt32;
  MaskedControlWord: UInt16;
begin
  Result := ReadHardwareX86FPU;
  MaskedMXCSR := UInt32(Result and $FFFFFFFF) or X86_MXCSR_MASK_ALL;
  MaskedControlWord := UInt16((Result shr 32) and $FFFF) or X86_FCW_MASK_ALL;
  WriteHardwareX86FPU(
    UInt64(MaskedMXCSR) or (UInt64(MaskedControlWord) shl 32));
end;

{$ELSE}

function TaktReadHardwareFPUState: TTaktFPUState;
begin
  Result := 0;
end;

{$PUSH}
{$HINTS OFF}
procedure TaktRestoreHardwareFPUState(const ASavedState: TTaktFPUState);
begin
end;
{$POP}

function TaktEnterMaskedFPU: TTaktFPUState;
begin
  Result := 0;
end;
{$ENDIF}

end.
