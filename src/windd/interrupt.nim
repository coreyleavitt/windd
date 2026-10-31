## Ctrl+C, Ctrl+Break and console close: an atomic stop flag, a manual-reset
## stop event, and a gate that holds the system's handler thread until the main
## thread has finished its orderly stop. The process's signal is `stopSignal()`
## (stop.nim); the engine, the CLI and devquery take it as a value.
##
## The first press sets the flag, sets the event (which ends the engine's wait
## and devquery's ioctl wait) and, only while the main thread is inside the
## cancellable region (`withCancellable`: the pre-copy probes, opens and
## queries), calls CancelSynchronousIo on it. The flag and the event come
## first so a thread the cancel releases already sees `stopped`. Outside the
## region (the copy's finalisation, the write probe's restore, the report) a
## press cancels nothing: the main thread sees the flag where the region
## closes. The region is one blocking call wide (the CLI checks the stop before
## each call, so none starts once the flag is up), but a call can start between
## a check and the press, or after a shielded step ends, so the handler repeats
## the cancel on a short period for as long as it waits. The handler waits for
## the main thread, so the process exits 4
## through the normal path. A second press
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
var cancelRoundCount: Atomic[int]   # passes the handler has made through {check region, cancel}
var stopEvent: Handle         # manual-reset, set by the handler beside stopFlag
var finished: Handle          # manual-reset event, set when the main thread is done
var mainThread: Handle        # a real handle to the thread to cancel, for CancelSynchronousIo
var regionLock: SrwLock       # held by the handler across {check region, cancel}; taken by the
                              # main thread to change either field below
var cancellable: bool         # the main thread is inside the cancellable region
var shielded: int             # nonCancellable scopes the main thread is inside

const closeWaitMs = 4500'u32
  ## CTRL_CLOSE_EVENT: the system terminates the process about five seconds after
  ## the handler is called (SetConsoleCtrlHandler / HandlerRoutine documentation),
  ## so the wait stays below that. The other events wait without a bound.

const cancelPeriodMs = 50'u32
  ## How often a press that is waiting for the main thread repeats its cancel.

proc stopSignal*(): StopSignal =
  ## The process's stop signal: the flag and the event the handler sets. Valid
  ## once `initInterrupt` has run (`installInterrupt` does). Before it, the
  ## signal could never wake a wait, which is a caller's bug, not a value.
  doAssert stopEvent != nil, "stopSignal: initInterrupt has not made the stop event"
  initStop(addr stopFlag, Waitable(stopEvent))

proc cancelRounds*(): int =
  ## How many times the handler has decided whether to cancel (and cancelled,
  ## when the main thread was in the region) since `initInterrupt`. A test that
  ## must act only after the cancel has been issued, or ruled out, waits for
  ## this to reach 1 instead of sleeping: the flag and the event are up well
  ## before the first round, so they say nothing about the cancel.
  cancelRoundCount.load()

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
      # to exit 4; a write in flight is overlapped, which this does not touch.
      # One cancel is not enough: a call that starts after it (between the
      # main thread's stop check and the call it guards, or after a shielded
      # step ends) would block unreached. So the cancel is repeated every
      # cancelPeriodMs until the main thread is done.
      # Each cancel is made only while the main thread is inside the
      # cancellable region and not in a shielded step, and the check and the
      # cancel are one step under the region lock: leaving the region takes the
      # same lock, so no cancel can land after the main thread has left (on the
      # finalisation, the write probe's restore or the report). Outside, the
      # flag and the event are all the press does; the main thread sees them
      # at the region's close.
      let started = getTickCount64()
      while true:
        acquireSRWLockExclusive(addr regionLock)
        if cancellable and shielded == 0 and mainThread != nil:
          discard cancelSynchronousIo(mainThread)
        releaseSRWLockExclusive(addr regionLock)
        discard cancelRoundCount.fetchAdd(1)
        # No event to wait on (initInterrupt partly failed): do not spin.
        if finished == nil: break
        if waitForSingleObject(finished, cancelPeriodMs) != WAIT_TIMEOUT: break
        if ctrlType == CTRL_CLOSE_EVENT and
           getTickCount64() - started >= uint64(closeWaitMs): break
      true
    else:
      false

proc handler(ctrlType: DWORD): int32 {.stdcall.} =
  if handleCtrl(ctrlType): 1 else: 0

proc initInterrupt*(target: Handle): uint32 {.discardable.} =
  ## Make the flag and the events, and adopt `target`: a real handle to the
  ## thread CancelSynchronousIo should reach (GetCurrentThread is only a
  ## pseudo-handle, valid on the calling thread alone; the caller duplicates
  ## it). Owned from here and closed by interruptDone. Returns 0, or the Win32
  ## error of the first event that could not be made: without both events the
  ## stop cannot wake a wait, which is a failure to install.
  stopFlag.store(false)
  handling.store(false)
  cancelRoundCount.store(0)
  finished = createEventW(nil, 1, 0, nil)
  if finished == nil: result = getLastError()
  stopEvent = createEventW(nil, 1, 0, nil)
  if stopEvent == nil and result == 0: result = getLastError()
  mainThread = target
  initializeSRWLock(addr regionLock)
  cancellable = false
  shielded = 0

proc installInterruptFor*(thread: Handle): uint32 =
  ## Install the handler for `thread`, the thread CancelSynchronousIo will
  ## reach: duplicated here into a real handle. Returns 0, or the Win32 error
  ## of the step that failed (the duplicate, an event, the registration); the
  ## caller reports it, since a run that cannot be stopped must not start.
  var self: Handle
  let me = getCurrentProcess()
  if duplicateHandle(me, thread, me, addr self, 0, 0, DUPLICATE_SAME_ACCESS) == 0:
    return getLastError()
  let made = initInterrupt(self)
  if made != 0: return made
  # A process started in a new process group has Ctrl+C disabled; clear that
  # first, then register the handler.
  discard setConsoleCtrlHandler(nil, 0)
  if setConsoleCtrlHandler(handler, 1) == 0: return getLastError()
  0

proc installInterrupt*(): uint32 =
  ## Call on the main thread; see `installInterruptFor`.
  installInterruptFor(getCurrentThread())

proc interruptDone*() =
  ## The main thread has finished (summary printed, target finalised): release
  ## a handler thread that is waiting, and close the thread handle. Call on
  ## every path out of main.
  if finished != nil: discard setEvent(finished)
  # The handler reads `mainThread` under the region lock and cancels on it
  # there; the handle is taken out under the same lock and closed after, so
  # a cancel that read it has finished, and none can follow, before it is
  # closed (never against a closed or reused handle).
  acquireSRWLockExclusive(addr regionLock)
  let thread = mainThread
  mainThread = nil
  releaseSRWLockExclusive(addr regionLock)
  if thread != nil: discard closeHandle(thread)

proc enterCancellable*() =
  ## The main thread is about to make synchronous calls a stop may abort (the
  ## pre-copy phase: probes, opens, device queries).
  acquireSRWLockExclusive(addr regionLock)
  cancellable = true
  releaseSRWLockExclusive(addr regionLock)

proc leaveCancellable*() =
  ## Takes the region lock, so it returns only after a cancel the handler was
  ## issuing has been issued, and no cancel can follow it.
  acquireSRWLockExclusive(addr regionLock)
  cancellable = false
  releaseSRWLockExclusive(addr regionLock)

proc enterNonCancellable*() =
  acquireSRWLockExclusive(addr regionLock)
  inc shielded
  releaseSRWLockExclusive(addr regionLock)

proc leaveNonCancellable*() =
  acquireSRWLockExclusive(addr regionLock)
  dec shielded
  releaseSRWLockExclusive(addr regionLock)

template withCancellable*(body: untyped): untyped =
  ## Run `body` as the cancellable region; the region is closed on every exit.
  enterCancellable()
  try: body
  finally: leaveCancellable()

template nonCancellable*(body: untyped): untyped =
  ## Run `body` shielded from the cancel even inside the region (the write
  ## probe and its restoring set-end must not be cut short).
  enterNonCancellable()
  try: body
  finally: leaveNonCancellable()
