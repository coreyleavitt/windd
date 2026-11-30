## The one place the test-only fault module (faults.nim) is wired in. In the
## release build every proc here is the production behaviour and faults.nim is
## not compiled at all; in the seam build (-d:winddNobufSeam) they inject the
## faults the operand spellings ask for.

include "warnings.inc"

import alignedbuf, endpoint, errors, stop, tracewriter, win32file, win32io

{.push raises: [].}

when defined(winddNobufSeam):
  import faults

  proc fileHooks*(stop: StopSignal; sink: TraceSink): OpenHooks = faultHooks(stop, sink)
  proc decorate*(ep: Endpoint; sink: TraceSink): Endpoint = withFaults(ep, sink)
  proc allocatorFor*(dst: string; base: BufAlloc): BufAlloc = faultAlloc(dst, base)
  proc newQueue*(dst: string; stop: StopSignal): Result[Win32Completions, WinddError] = faultQueue(dst, stop)
else:
  proc fileHooks*(stop: StopSignal; sink: TraceSink): OpenHooks = realHooks()
  proc decorate*(ep: Endpoint; sink: TraceSink): Endpoint = ep
  proc allocatorFor*(dst: string; base: BufAlloc): BufAlloc = base
  proc newQueue*(dst: string; stop: StopSignal): Result[Win32Completions, WinddError] = newWin32Completions(stop)
