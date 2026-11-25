## A test's own stop signal: the flag and the manual-reset event of a real
## interrupt, owned by the test and driven by hand. `trigger` does what the
## handler does, in the handler's order (flag, then event). Its Region is there
## for a test to read through `isShielded`; no handler cancels on it.

import std/atomics
import vendor/results
import windd/[errors, stop, win32, win32io, win32own]

const FSCTL_REQUEST_OPLOCK* = ctlCode(dtFileSystem, 0x90, imBuffered, caAny)
  ## Pends on a granted oplock until another open breaks it.

const fsctlRequestOplock* = Ioctl[array[12, byte], ReplyBytes](FSCTL_REQUEST_OPLOCK)
  ## The request is a 12-byte REQUEST_OPLOCK_INPUT_BUFFER; the reply is read as bytes.

type
  TestStop* = ref object
    flag: Atomic[bool]      # a ref: the signal holds this field's address
    kind: Atomic[StopKind]  # likewise
    ev: Owned[EventHandle]
    region: Region          # likewise
    sig*: StopSignal

proc newTestStop*(withWake = true): TestStop =
  ## `withWake = false` is a signal whose flag is polled but which wakes no wait.
  result = TestStop()
  result.flag.store(false)
  result.kind.store(skNone)
  initRegion(result.region)
  if withWake:
    var made = adopt(createEventW(nil, 1, 0, nil))
    result.ev = move(made.get)
    result.sig = initStop(addr result.flag, waitable(borrow(result.ev)), addr result.region,
                          addr result.kind)
  else:
    result.sig = initStop(addr result.flag, region = addr result.region,
                          kind = addr result.kind)

proc trigger*(t: TestStop; kind = skInterrupt) =
  ## The handler's order: the kind, the flag, the event, then the waker under
  ## the region's lock.
  escalate(t.kind, kind)
  t.flag.store(true)
  if held(t.ev): discard setEvent(borrow(t.ev))
  locked(t.region): wake(t.region)

proc staleWake*(t: TestStop) =
  ## A wake with no stop behind it: what a packet left over from an earlier copy
  ## is, when the next reap finds it.
  locked(t.region): wake(t.region)

proc quietStop*(): StopSignal =
  ## A signal with a region that nothing ever triggers, for a queue a test builds
  ## but does not stop. Its TestStop is kept for the process (a signal holds the
  ## addresses of its fields).
  let t = newTestStop()
  GC_ref(t)
  t.sig

proc quietQueue*(): Result[Win32Completions, WinddError] =
  ## A queue bound to a `quietStop`: the queue the product builds, with no stop behind it.
  newWin32Completions(quietStop())

proc queueOn*(s: StopSignal): Result[Win32Completions, WinddError] =
  ## A queue bound to `s`: the signal a copy on it may poll, and the quieter views of it.
  newWin32Completions(s)
