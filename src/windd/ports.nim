## What one run substitutes in a test, as one value: `RunPorts` holds the copy's
## ports (clock, power request, allocator), the device session's, the probe
## and the Ctrl+C setup. `realPorts()` is the product's; the Windows I/O behind
## each lives in the module that owns it (probe.nim, devicewrite.nim,
## interrupt.nim), so this module only names the seams and fills them.

include "warnings.inc"

import vendor/results
import copyphase, devicewrite, elevation, errors, interrupt, probe, probetypes, role, setback, spelling, stop,
       sudoadvice, uac, win32types

{.push raises: [].}

type
  ProbePort* = proc (path: string; role: Role; stop: StopSignal; spec: SpecKind
                    ): Result[Probed, Setback] {.nimcall, raises: [].}
    ## The zero-access classification of one operand (probe.nim's `probe`).

  StopInstaller* = proc (): Result[void, Cause] {.nimcall, raises: [].}
    ## Sets up Ctrl+C handling, or says what stopped it.

  StandingPort* = proc (): Standing {.nimcall, raises: [].}
    ## What the host answers about this run (elevation.nim's `standing`).

  SourceOpensPort* = proc (spec: OpenSpec; probed: Probed): bool {.nimcall, raises: [].}
    ## Whether this token can open the source for read (elevation.nim's
    ## `sourceOpens`): a measurement, never an access.

  SudoPort* = proc (): SudoState {.nimcall, raises: [].}
    ## The state of sudo for Windows on this host (elevation.nim's `sudoState`).

  Launcher* = proc (exe, params, cwd: string; hwnd: pointer
                   ): Result[ProcessHandle, uint32] {.nimcall, raises: [].}
    ## Starts the elevated copy of this program: the program, its command line,
    ## the working directory and the owner window, or the Win32 code of the
    ## failure. No field of `ElevationPorts` holds one yet.

  ElevationPorts* = object
    ## What the elevation decision asks of the host, as one value: the token,
    ## the session and the console; the source-open measurement; the state of
    ## sudo, asked only on a path that prints advice.
    standing*: StandingPort
    sourceOpens*: SourceOpensPort
    sudo*: SudoPort

  RunPorts* = object
    ## Everything a run substitutes in a test, as one value: `realPorts()` is
    ## the product's.
    copy*: CopyPorts
    device*: DevicePorts
    probe*: ProbePort
    elevation*: ElevationPorts
    installStop*: StopInstaller

proc realProbe(path: string; role: Role; stop: StopSignal; spec: SpecKind
               ): Result[Probed, Setback] =
  probe(path, role, stop, spec)

proc realPorts*(): RunPorts =
  ## The Win32 ports. The copy's allocator is left to the target
  ## (`CopyPorts.alloc`).
  RunPorts(copy: CopyPorts(), device: realDevicePorts(), probe: realProbe,
           installStop: installInterrupt,
           elevation: ElevationPorts(standing: standing, sourceOpens: sourceOpens,
                                     sudo: sudoState))
