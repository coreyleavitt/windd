## Ctrl+C, Ctrl+Break and console close: an atomic stop flag the engine polls,
## and a gate that holds the system's handler thread until the main thread has
## finished its orderly stop. The handler runs on a thread the system creates,
## so it touches only the flag and the event, and allocates nothing.

import std/atomics
import win32

var stopFlag*: Atomic[bool]
var finished: Handle          # manual-reset event, set when the main thread is done

const closeWaitMs = 4500'u32
  ## CTRL_CLOSE_EVENT: the system terminates the process about five seconds after
  ## the handler is called (SetConsoleCtrlHandler / HandlerRoutine documentation),
  ## so the wait stays below that. The other events wait without a bound.

proc handler(ctrlType: DWORD): int32 {.stdcall.} =
  {.cast(gcsafe).}:
    case ctrlType
    of CTRL_C_EVENT, CTRL_BREAK_EVENT, CTRL_CLOSE_EVENT:
      stopFlag.store(true)
      if finished != nil:
        discard waitForSingleObject(finished,
                                    if ctrlType == CTRL_CLOSE_EVENT: closeWaitMs else: INFINITE)
      1
    else:
      0

proc installInterrupt*() =
  ## A process started in a new process group has Ctrl+C disabled; clear that
  ## first, then register the handler.
  finished = createEventW(nil, 1, 0, nil)
  discard setConsoleCtrlHandler(nil, 0)
  discard setConsoleCtrlHandler(handler, 1)

proc interruptDone*() =
  ## The main thread has finished (summary printed, target finalised): release
  ## a handler thread that is waiting. Call on every path out of main.
  if finished != nil: discard setEvent(finished)
