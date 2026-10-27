## The one place the test-only fault module (faults.nim) is wired in. In the
## release build every proc here is the production behaviour and faults.nim is
## not compiled at all; in the seam build (-d:winddNobufSeam) they inject the
## faults the operand spellings ask for.

import alignedbuf, endpoint, win32file

when defined(winddNobufSeam):
  import faults

  proc fileHooks*(): OpenHooks = faultHooks()
  proc decorate*(ep: Endpoint): Endpoint = withFaults(ep)
  proc allocatorFor*(dst: string): BufAlloc = faultAlloc(dst)
else:
  proc fileHooks*(): OpenHooks = realHooks()
  proc decorate*(ep: Endpoint): Endpoint = ep
  proc allocatorFor*(dst: string): BufAlloc = newAlignedBuf
