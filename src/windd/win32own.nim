## One owner for every kind of Win32 handle. The raw kinds (`EventHandle`,
## `ThreadHandle`, `TokenHandle`, `WinFileHandle`, `LinkHandle`, in win32types.nim) are borrowed views: they are what C-layout
## fields and call arguments hold. `Owned[K]` holds the lifetime. `adopt` is the
## only way in and checks the kind's failure value once, `borrow` is the explicit
## way to the view, and the owner releases what it holds when it goes.
##
## A kind joins by giving two procs, resolved per kind where a generic below is
## instantiated: `failure(K)`, the value its create returns on failure, and
## `release(h)`.

include "warnings.inc"

import vendor/results
import errors, wide, win32, win32error

{.push raises: [].}

type
  Owned*[K] = object
    ## Empty when default-made or moved from: all-zero bits, whatever the kind's
    ## failure value, because that is what a move leaves behind.
    raw: K

proc release*(h: EventHandle) =
  discard closeHandle(h)

proc release*(h: ThreadHandle) =
  discard closeHandle(h)

proc release*(h: PortHandle) =
  discard closeHandle(h)

proc release*(h: FindHandle) =
  discard findVolumeClose(h)

proc release*(h: DevInfo) =
  discard setupDiDestroyDeviceInfoList(h)

proc release*(h: TokenHandle) =
  discard closeHandle(h)

proc release*(h: WinFileHandle) =
  discard closeHandle(h)

proc release*(h: LinkHandle) =
  discard closeHandle(h)

proc release*(h: OpenedProcess) =
  discard closeHandle(h)

proc failure*(_: typedesc[EventHandle]): EventHandle = EventHandle(nil)

proc failure*(_: typedesc[ThreadHandle]): ThreadHandle = ThreadHandle(nil)

proc failure*(_: typedesc[PortHandle]): PortHandle = PortHandle(nil)

proc failure*(_: typedesc[TokenHandle]): TokenHandle = TokenHandle(nil)

proc failure*(_: typedesc[LinkHandle]): LinkHandle = LinkHandle(nil)

proc failure*(_: typedesc[OpenedProcess]): OpenedProcess = OpenedProcess(nil)

# A duplicate of another process's handle (holders.nim) is a WinFileHandle and is
# owned like any other, with one stated exception: the duplicate a stalled worker
# thread holds is never released. The thread is abandoned in a kernel call that
# may never return, nothing can run its destructor, and the process exits soon
# after; the handle goes with the process.

proc failure*(_: typedesc[WinFileHandle]): WinFileHandle = WinFileHandle(invalidHandleValue)

proc failure*(_: typedesc[FindHandle]): FindHandle = FindHandle(invalidHandleValue)

proc failure*(_: typedesc[DevInfo]): DevInfo = DevInfo(invalidHandleValue)

proc releaseChecked[K](h: K) =
  ## Not a hook, so a kind's `release` that can raise is refused here: the compiler
  ## only warns about a raising `=destroy`, and it runs where nothing can catch.
  mixin release
  release(h)

proc `=destroy`*[K](o: Owned[K]) =
  if pointer(o.raw) != nil:
    releaseChecked(o.raw)

proc `=copy`*[K](dst: var Owned[K]; src: Owned[K]) {.error.}

proc adopt*[K](raw: K): Result[Owned[K], Cause] =
  ## Take ownership of what a create returned, or say why it failed. The argument
  ## is the create call itself, so nothing runs between the failure and this read
  ## of its code, and a success builds no Cause.
  mixin failure
  if pointer(raw) == pointer(failure(K)):
    return err(lastCause())
  ok(Owned[K](raw: raw))

proc borrow*[K](o: Owned[K]): K {.inline.} = o.raw
  ## The view, for a C-layout field or a call argument. Valid while `o` holds it.

proc held*[K](o: Owned[K]): bool = pointer(o.raw) != nil
  ## Whether `o` holds a handle. Total, as `borrow` is, so the console handler can
  ## ask with nothing that can raise.

proc surrender*[K](o: sink Owned[K]): K =
  ## Lets go of the handle without closing it, for a handle that becomes the
  ## process's own for the rest of its life (a std handle). Whoever takes the
  ## value owns it; the owner is empty afterwards and closes nothing.
  var m = o
  result = m.raw
  m.raw = default(K)

# ---- the copy's power request (RFC-0003 s26) ----------------------------------

proc release*(h: PowerRequest) =
  ## Clears both kinds, then closes. Clearing a kind that was never set fails and
  ## is ignored, so a request that stopped at its first set releases the same way.
  discard powerClearRequest(h, prtSystemRequired)
  discard powerClearRequest(h, prtExecutionRequired)
  discard closeHandle(h)

proc failure*(_: typedesc[PowerRequest]): PowerRequest = PowerRequest(invalidHandleValue)

type
  Awake* = object
    ## The outcome of `holdAwake`: the owner (empty when the create failed) and
    ## whether every step held. `step` and `code` are meaningful when `ok` is false.
    request*: Owned[PowerRequest]
    ok*: bool
    step*: AwakeStep
    code*: uint32

proc holdAwake*(reason: string): Awake =
  ## One power request, SystemRequired and ExecutionRequired set, for as long as
  ## the result lives. It never raises and never reports: a step that fails is
  ## recorded in the result, and the later steps are still tried. The reason's
  ## buffer outlives the create, which copies it.
  let w = toWide(reason)
  var ctx = ReasonContext(version: powerRequestContextVersion,
                          flags: powerRequestContextSimpleString,
                          simpleReasonString: if w.len > 0: unsafeAddr w[0] else: nil)
  let raw = powerCreateRequest(addr ctx)
  let createCode = getLastErrorRaw()    # read before anything else can reset it
  if pointer(raw) == pointer(failure(PowerRequest)):
    return Awake(ok: false, step: awCreate, code: createCode)
  result = Awake(request: Owned[PowerRequest](raw: raw), ok: true)
  for (kind, step) in [(prtSystemRequired, awSystem), (prtExecutionRequired, awExecution)]:
    if powerSetRequest(borrow(result.request), kind) == 0 and result.ok:
      result.ok = false
      result.step = step
      result.code = getLastErrorRaw()
