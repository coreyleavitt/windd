## A test's own stop signal: the flag and the manual-reset event of a real
## interrupt, owned by the test and driven by hand. `trigger` does what the
## handler does, in the handler's order (flag, then event). Its Region is there
## for a test to read through `isShielded`; no handler cancels on it.

import std/atomics
import windd/[endpoint, stop, win32, win32io]

const FSCTL_REQUEST_OPLOCK* = 0x00090240'u32
  ## Pends on a granted oplock until another open breaks it.

type
  TestStop* = ref object
    flag: Atomic[bool]      # a ref: the signal holds this field's address
    ev: OsHandle
    region: Region          # likewise
    sig*: StopSignal

proc newTestStop*(withWake = true): TestStop =
  ## `withWake = false` is a signal whose flag is polled but which wakes no wait.
  result = TestStop()
  result.flag.store(false)
  initRegion(result.region)
  if withWake:
    result.ev = OsHandle(h: createEventW(nil, 1, 0, nil))
    result.sig = initStop(addr result.flag, Waitable(result.ev.h), addr result.region)
  else:
    result.sig = initStop(addr result.flag, region = addr result.region)

proc trigger*(t: TestStop) =
  t.flag.store(true)
  if t.ev.h != nil: discard setEvent(t.ev.h)
