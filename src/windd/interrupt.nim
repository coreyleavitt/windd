## Ctrl+C, Ctrl+Break and console close: an atomic stop flag, a manual-reset
## stop event, and a gate that holds the system's handler thread until the main
## thread has finished its orderly stop. The process's signal is `stopSignal()`
## (stop.nim); the engine, the CLI and devquery take it as a value.
##
## The first press sets the flag, sets the event (which ends the engine's wait
## and devquery's ioctl wait) and calls CancelSynchronousIo on the main thread
## (which ends a blocked open, probe, flush or set-end). It then waits for the
## main thread, so the process exits 4 through the normal path. A second press
## while the first is still being handled returns FALSE at once: the default
## handler terminates the process. A forced second press is the operator's
## explicit override of an orderly stop that is taking too long.
##
## The handler runs on a thread the system creates, so it touches only the
## flag and the events, and allocates nothing.

import std/atomics
import endpoint, stop, win32

var stopFlag: Atomic[bool]
var handling: Atomic[bool]    # a press is being handled; the next one is the override
var stopEvent: Handle         # manual-reset, set by the handler beside stopFlag
var finished: Handle          # manual-reset event, set when the main thread is done
var mainThread: Handle        # a real handle to the thread to cancel, for CancelSynchronousIo

const closeWaitMs = 4500'u32
  ## CTRL_CLOSE_EVENT: the system terminates the process about five seconds after
  ## the handler is called (SetConsoleCtrlHandler / HandlerRoutine documentation),
  ## so the wait stays below that. The other events wait without a bound.

proc stopSignal*(): StopSignal =
  ## The process's stop signal: the flag and the event the handler sets. Valid
  ## once `initInterrupt` has run (`installInterrupt` does); before it nothing
  ## ever wakes a wait.
  initStop(addr stopFlag, Waitable(stopEvent))

proc handleCtrl*(ctrlType: DWORD): bool =
  ## What the console handler does, callable without a console: true when the
  ## event is handled (the process then continues to its orderly exit), false
  ## to let the default handler terminate the process.
  {.cast(gcsafe).}:
    case ctrlType
    of CTRL_C_EVENT, CTRL_BREAK_EVENT, CTRL_CLOSE_EVENT:
      # The override: a press while an earlier one is still being handled is
      # the operator insisting. Not handled here, so the default handler runs
      # and ends the process.
      if handling.exchange(true): return false
      stopFlag.store(true)
      if stopEvent != nil: discard setEvent(stopEvent)
      # A blocked synchronous call (an open, probe, flush or set-end) does not
      # watch the event: abort it. The main thread then runs its normal path
      # to exit 4; a call that has not started yet is not affected, and a
      # write in flight is overlapped, which this does not touch.
      if mainThread != nil: discard cancelSynchronousIo(mainThread)
      if finished != nil:
        discard waitForSingleObject(finished,
                                    if ctrlType == CTRL_CLOSE_EVENT: closeWaitMs else: INFINITE)
      true
    else:
      false

proc handler(ctrlType: DWORD): int32 {.stdcall.} =
  if handleCtrl(ctrlType): 1 else: 0

proc initInterrupt*(target: Handle) =
  ## Make the flag and the events, and adopt `target`: a real handle to the
  ## thread CancelSynchronousIo should reach (GetCurrentThread is only a
  ## pseudo-handle, valid on the calling thread alone; the caller duplicates
  ## it). Owned from here and closed by interruptDone.
  stopFlag.store(false)
  handling.store(false)
  finished = createEventW(nil, 1, 0, nil)
  stopEvent = createEventW(nil, 1, 0, nil)
  mainThread = target

proc installInterrupt*() =
  ## Call on the main thread. A process started in a new process group has
  ## Ctrl+C disabled; clear that first, then register the handler.
  var self: Handle
  let me = getCurrentProcess()
  if duplicateHandle(me, getCurrentThread(), me, addr self, 0, 0,
                     DUPLICATE_SAME_ACCESS) == 0:
    self = nil
  initInterrupt(self)
  discard setConsoleCtrlHandler(nil, 0)
  discard setConsoleCtrlHandler(handler, 1)

proc interruptDone*() =
  ## The main thread has finished (summary printed, target finalised): release
  ## a handler thread that is waiting, and close the thread handle. Call on
  ## every path out of main.
  if finished != nil: discard setEvent(finished)
  if mainThread != nil:
    discard closeHandle(mainThread)
    mainThread = nil
