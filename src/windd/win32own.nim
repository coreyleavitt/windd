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
import errors, win32, win32error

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
