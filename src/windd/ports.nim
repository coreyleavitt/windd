## What one run substitutes in a test, as one value: `RunPorts` holds the copy's
## ports (clock, power request, allocator), the device session's, the probe
## and the Ctrl+C setup. `realPorts()` is the product's; the Windows I/O behind
## each lives in the module that owns it (probe.nim, devicewrite.nim,
## interrupt.nim), so this module only names the seams and fills them.

include "warnings.inc"

import vendor/results
import copyphase, devicewrite, elevation, errors, interrupt, probe, role, setback, spelling, stop, uac

{.push raises: [].}

type
  ProbePort* = proc (path: string; role: Role; stop: StopSignal; spec: SpecKind
                    ): Result[Probed, Setback] {.nimcall, raises: [].}
    ## The zero-access classification of one operand (probe.nim's `probe`).

  StopInstaller* = proc (): Result[void, Cause] {.nimcall, raises: [].}
    ## Sets up Ctrl+C handling, or says what stopped it.

  StandingPort* = proc (): Standing {.nimcall, raises: [].}
    ## What the host answers about this run (elevation.nim's `standing`).

  ElevationPorts* = object
    ## What the elevation decision asks of the host, as one value: the token,
    ## the session and the console (s1b-i-c adds the source-open measurement
    ## and the sudo state).
    standing*: StandingPort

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
           elevation: ElevationPorts(standing: standing))
