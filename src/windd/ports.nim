## What one run substitutes in a test, as one value: `RunPorts` holds the copy's
## ports (clock, power request, allocator), the device session's, the probe
## and the Ctrl+C setup. `realPorts()` is the product's; the Windows I/O behind
## each lives in the module that owns it (probe.nim, devicewrite.nim,
## interrupt.nim), so this module only names the seams and fills them.

include "warnings.inc"

import vendor/results
import attach, copyphase, devicewrite, elevation, errors, interrupt, probe, probetypes, relaunch, relaunchwire, role, setback, spelling, stop,
       sudoadvice, uac

export relaunch.Launcher

{.push raises: [].}

type
  ProbePort* = proc (path: string; role: Role; stop: StopSignal; spec: SpecKind
                    ): Result[Probed, Setback] {.nimcall, raises: [].}
    ## The zero-access classification of one operand (probe.nim's `probe`).

  DrivesPort* = proc (): set[char] {.nimcall, raises: [].}
    ## The upper-case drive letters defined in this logon session and not globally
    ## (relaunch.nim `sessionDrives`); a port so a test can name the set.

  ConsentPort* = proc (): bool {.nimcall, raises: [].}
    ## Whether policy auto-denies this standard user's elevation requests
    ## (elevation.nim's `consentAutoDenies`); asked only after a launch ends 1223.

  StopInstaller* = proc (): Result[void, Cause] {.nimcall, raises: [].}
    ## Sets up Ctrl+C handling, or says what stopped it.

  StandingPort* = proc (): Standing {.nimcall, raises: [].}
    ## What the host answers about this run (elevation.nim's `standing`).

  SourceOpensPort* = proc (spec: OpenSpec; probed: Probed): bool {.nimcall, raises: [].}
    ## Whether this token can open the source for read (elevation.nim's
    ## `sourceOpens`): a measurement, never an access.

  SudoPort* = proc (): SudoState {.nimcall, raises: [].}
    ## The state of sudo for Windows on this host (elevation.nim's `sudoState`).

  Attacher* = proc (r: Relaunch): Result[Attached, AttachFailure] {.nimcall, raises: [].}
    ## The child's attach to its parent (attach.nim's `attachToParent`); a test's
    ## stands for it with an `Attached` it mints.

  ElevationPorts* = object
    ## What the elevation decision asks of the host, as one value: the token,
    ## the session and the console; the source-open measurement; the state of
    ## sudo, asked only on a path that prints advice.
    standing*: StandingPort
    sourceOpens*: SourceOpensPort
    sudo*: SudoPort
    launch*: Launcher     ## starts the elevated copy (relaunch.nim shellLauncher); never nil
    sessionDrives*: DrivesPort
                          ## the per-session drive letters the pre-launch check reads
    consentAutoDenies*: ConsentPort
                          ## read lazily, on the 1223 path only; never nil

  RunPorts* = object
    ## Everything a run substitutes in a test, as one value: `realPorts()` is
    ## the product's.
    copy*: CopyPorts
    device*: DevicePorts
    probe*: ProbePort
    elevation*: ElevationPorts
    installStop*: StopInstaller
    attach*: Attacher     ## the hidden entry's attach; never reached by a user run

proc realProbe(path: string; role: Role; stop: StopSignal; spec: SpecKind
               ): Result[Probed, Setback] =
  probe(path, role, stop, spec)

proc realPorts*(): RunPorts =
  ## The Win32 ports. The copy's allocator is left to the target
  ## (`CopyPorts.alloc`).
  RunPorts(copy: CopyPorts(), device: realDevicePorts(), probe: realProbe,
           installStop: installInterrupt, attach: attachToParent,
           elevation: ElevationPorts(standing: standing, sourceOpens: sourceOpens,
                                     sudo: sudoState,
                                     launch: shellLauncher,
                                     sessionDrives: sessionDrives,
                                     consentAutoDenies: consentAutoDenies))
