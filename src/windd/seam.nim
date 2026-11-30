## The one place the test-only fault module (faults.nim) is wired in. In the
## release build every proc here is the production behaviour and faults.nim is
## not compiled at all; in the seam build (-d:winddNobufSeam) they inject the
## faults the operand spellings ask for.

include "warnings.inc"

import alignedbuf, endpoint, errors, relaunch, role, stop, tracewriter, uac, win32file, win32io

{.push raises: [].}

when defined(winddNobufSeam):
  import faults

  proc fileHooks*(stop: StopSignal; sink: TraceSink): OpenHooks = faultHooks(stop, sink)
  proc decorate*(ep: Endpoint; sink: TraceSink): Endpoint = withFaults(ep, sink)
  proc allocatorFor*(dst: string; base: BufAlloc): BufAlloc = faultAlloc(dst, base)
  proc newQueue*(dst: string; stop: StopSignal): Result[Win32Completions, WinddError] = faultQueue(dst, stop)

  proc armSeam*(origin: RunOrigin; src, dst: string) =
    ## Arms a user's run with the elevation markers its operand names carry (the
    ## relaunched child's run is never armed: it asks the real host).
    armElevation(origin, src, dst)
  proc seamStanding*(real: Standing): Standing = markedStanding(real)
  proc seamLauncher*(real: Launcher): Launcher =
    ## The container's launcher for an armed run; the real one otherwise.
    if armed(): containerLauncher else: real
  proc markedSide*(role: Role; n: SideNeed): SideNeed = markedNeed(role, n)
else:
  proc fileHooks*(stop: StopSignal; sink: TraceSink): OpenHooks = realHooks()
  proc decorate*(ep: Endpoint; sink: TraceSink): Endpoint = ep
  proc allocatorFor*(dst: string; base: BufAlloc): BufAlloc = base
  proc newQueue*(dst: string; stop: StopSignal): Result[Win32Completions, WinddError] = newWin32Completions(stop)

  proc armSeam*(origin: RunOrigin; src, dst: string) = discard
  proc seamStanding*(real: Standing): Standing = real
  proc seamLauncher*(real: Launcher): Launcher = real
  proc markedSide*(role: Role; n: SideNeed): SideNeed = n
