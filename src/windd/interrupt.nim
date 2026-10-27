## Ctrl+C, Ctrl+Break and console close: an atomic stop flag the engine polls,
## a manual-reset stop event the engine's wait includes, and a gate that holds
## the system's handler thread until the main thread has finished its orderly
## stop. The handler runs on a thread the system creates, so it touches only
## the flag and the events, and allocates nothing.

import std/atomics
import endpoint, win32

var stopFlag*: Atomic[bool]
var stopEvent: Handle         # manual-reset, set by the handler beside stopFlag
var finished: Handle          # manual-reset event, set when the main thread is done
var mainThread: Handle        # a real handle to the main thread, for CancelSynchronousIo

const closeWaitMs = 4500'u32
  ## CTRL_CLOSE_EVENT: the system terminates the process about five seconds after
  ## the handler is called (SetConsoleCtrlHandler / HandlerRoutine documentation),
  ## so the wait stays below that. The other events wait without a bound.

proc stopWaitable*(): Waitable =
  ## The stop event as something an executor waits on; nil before
  ## installInterrupt (nothing then wakes a wait).
  Waitable(stopEvent)

proc mainThreadHandle*(): Handle = mainThread
  ## The duplicated main-thread handle (GetCurrentThread is only a
  ## pseudo-handle, valid on the calling thread alone): what another thread
  ## needs to CancelSynchronousIo a blocked synchronous call. Owned by this
  ## module and closed by interruptDone.

proc handler(ctrlType: DWORD): int32 {.stdcall.} =
  {.cast(gcsafe).}:
    case ctrlType
    of CTRL_C_EVENT, CTRL_BREAK_EVENT, CTRL_CLOSE_EVENT:
      stopFlag.store(true)
      if stopEvent != nil: discard setEvent(stopEvent)
      if finished != nil:
        discard waitForSingleObject(finished,
                                    if ctrlType == CTRL_CLOSE_EVENT: closeWaitMs else: INFINITE)
      1
    else:
      0

proc installInterrupt*() =
  ## A process started in a new process group has Ctrl+C disabled; clear that
  ## first, then register the handler. Call on the main thread.
  finished = createEventW(nil, 1, 0, nil)
  stopEvent = createEventW(nil, 1, 0, nil)
  let me = getCurrentProcess()
  if duplicateHandle(me, getCurrentThread(), me, addr mainThread, 0, 0,
                     DUPLICATE_SAME_ACCESS) == 0:
    mainThread = nil
  discard setConsoleCtrlHandler(nil, 0)
  discard setConsoleCtrlHandler(handler, 1)

proc interruptDone*() =
  ## The main thread has finished (summary printed, target finalised): release
  ## a handler thread that is waiting, and close the duplicated thread handle.
  ## Call on every path out of main.
  if finished != nil: discard setEvent(finished)
  if mainThread != nil:
    discard closeHandle(mainThread)
    mainThread = nil
