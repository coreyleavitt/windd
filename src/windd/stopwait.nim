## The one stop-aware wait, for every caller that holds one in-flight operation
## and a stop signal: the engine's reads, the device queries, the open's read
## probe and the Nt queries. An operation is whatever its adapter says it is;
## each adapter supplies four ops, resolved by mixin and monomorphised, so the
## wait costs no closure and no allocation:
##
##   pending(p): bool     has it not finished? Never blocks.
##   wake(p): Waitable    what signals when it finishes
##   cancel(p)            ask the kernel to abandon it
##   settle(p): Settled   wait for it, however long that takes, and classify it
##
## Each adapter lives where its record does: (Endpoint, Io) here, (WinFileHandle, ptr
## Overlapped) in win32io, the file object in win32handle.
##
## The guarantees, each with its vector:
##  1. It never waits on an operation that already polls complete: a finished
##     transfer counts even with a stop up (t_engine_slots, t_stop_wait).
##  2. No path returns with the operation pending, because the buffer must
##     outlive it. A wait the OS refuses stays stop-aware without losing the
##     transfer: it becomes a poll on the stop's wake alone, a transfer that
##     completes settles uncancelled, a stop cancels and then settles, and a
##     signal with no wake settles plainly (t_engine_slots, t_stop_wait). A
##     cancel never happens without a stop (F88). The one case this cannot reach
##     is the file object's: a handle the OS refuses to wait on is not pending
##     (win32handle, t_low2_win32).
##  3. err(Stopped) means the stop won and the operation settled sdOk or
##     sdCancelled. sdFailed returns ok, and the caller's finish reports it, so
##     an operation that failed on its own is never hidden by a stop
##     (t_engine_slots, t_stop_wait).
##  4. The kernel never writes to memory a Defect has unwound: `settling` holds
##     the issue and the wait of a caller with no engine drain behind it. It is
##     a try/finally because a Defect through `raises: []` frames runs `finally`
##     and skips destructors (t_stop_wait).

include "warnings.inc"

import endpoint, stop, win32

when defined(winddUnitHooks):
  import std/atomics
  import counter

{.push raises: [].}

type
  Settled* = enum
    sdOk         ## it completed, a cancel notwithstanding
    sdCancelled  ## a cancel aborted it
    sdFailed     ## it failed on its own

const
  waitFailed* = -2   ## waitAny's value for a wait the OS refused (bad handle)
  refusedWaitPollMs = 10'u32
    ## How often a refused wait looks at the operation between looks at the stop.

when defined(winddUnitHooks):
  type Mark* = enum
    ## Where `awaitOrStop` is, for a test that must act only once the wait has
    ## taken a given path. Each is counted when the path is taken; a test reads
    ## the count before its call and waits for it to rise.
    mkWait         ## about to block on the operation's wake and the stop's
    mkCancel       ## the stop won and the operation has been asked to cancel
    mkLook         ## a refused wait looked at the stop and found it down
    mkNoWake       ## the stop has no wake: settling with no wait taken
    mkSettled      ## the stop has a wake but the operation is no longer pending: settling with no wait taken

  var marks*: array[Mark, Atomic[int]]
    ## Exists only with -d:winddUnitHooks: the release build has no counter and
    ## `mark` is nothing there.

template mark(m: untyped) =
  # The counter is test instrumentation: its global write must not make the wait
  # (and every pure-typed callback that reaches it) side-effecting in unit builds.
  # The global is an array of atomics, so a gcsafe caller (a thread body) may
  # reach it: the cast hides the global from the gcsafe check as well. Bumped
  # with counter.nim's loop, not fetchAdd, whose vcc fault would make two
  # threads marking at once spin for ever (counter.nim says).
  when defined(winddUnitHooks):
    {.cast(noSideEffect), cast(gcsafe).}: bump(marks[m])

proc waitAny*(wakes: openArray[Waitable]; ms: DWORD): int =
  ## Block until one of the records' events is signalled or `ms` elapses
  ## (INFINITE waits forever). Returns the lowest signalled index, or -1 on
  ## timeout, or `waitFailed` when the OS refuses the wait (a closed or nil
  ## handle): a value, not a raise, so the caller can still settle. At most
  ## MAXIMUM_WAIT_OBJECTS (64) wakes (a caller-contract assertion).
  doAssert wakes.len <= MAXIMUM_WAIT_OBJECTS, "waitAny: more than 64 wakes"
  if wakes.len == 0:
    return -1
  let r = waitForMultipleObjects(DWORD(wakes.len), unsafeAddr wakes[0],
                                 0, ms)
  if r == WAIT_TIMEOUT:
    return -1
  if r >= DWORD(wakes.len):
    return waitFailed
  int(r - WAIT_OBJECT_0)

proc stopWon[P](p: P): Answer[void] =
  mixin cancel, settle
  cancel(p)
  mark(mkCancel)
  if settle(p) == sdFailed: Answer[void].ok()
  else: Answer[void].err(Stopped())

proc awaitOrStop*[P](p: P; stop: StopSignal): Answer[void] =
  ## Wait for `p`, already issued, or for the stop, whichever comes first, and
  ## return with `p` settled. The caller's finish reads what it settled as.
  mixin pending, wake, settle
  if not stop.hasWake:
    mark(mkNoWake)
  elif pending(p):
    let wakes = [wake(p), stop.waitable]
    mark(mkWait)
    case waitAny(wakes, INFINITE)
    of 1:
      return stopWon(p)
    of waitFailed:
      while pending(p):
        let looked = waitAny([stop.waitable], refusedWaitPollMs)
        if looked == 0: return stopWon(p)
        if looked == waitFailed: break      # the stop's own wake is no wake at all
        mark(mkLook)
    else:
      discard
  else:
    mark(mkSettled)
  discard settle(p)
  Answer[void].ok()

proc leaveSettled*[P](p: P; cancels: bool) =
  ## What `settling` does on its way out. Only an unwinding Defect finds the
  ## operation still pending here. Public because `settling` expands in callers.
  mixin pending, cancel, settle
  if pending(p):
    if cancels: cancel(p)
    discard settle(p)

template settling*(p: untyped; cancels: bool; issue, wait: untyped) =
  ## Issue `p` and wait for it, with no way out, a Defect included, that leaves
  ## it pending. `issue` evaluates to whether the OS holds the operation: only
  ## then may `p` be asked anything, because a call refused before the kernel
  ## took it can leave the status word saying pending for good. `wait` runs only
  ## in that case. `cancels` is false for what is never cancelled (a write).
  var inFlight = false
  try:
    inFlight = issue
    if inFlight: wait
  finally:
    if inFlight: leaveSettled(p, cancels)

# The endpoint adapter, for the engine's records. `settle` knows only the code;
# whether a stop asked for that cancel is the wait's to say.

proc pending*(p: (Endpoint, Io)): bool = not p[0].poll(p[1])

proc wake*(p: (Endpoint, Io)): Waitable = p[1].wake

proc cancel*(p: (Endpoint, Io)) = p[0].cancel(p[1])

proc settle*(p: (Endpoint, Io)): Settled =
  let r = p[0].finish(p[1])
  if r.isOk: sdOk
  elif aborted(r.error.cause): sdCancelled
  else: sdFailed
