## The stop signal: what Ctrl+C, Ctrl+Break and console close leave behind for
## the code that does the work. One value, so a flag without its wake (or the
## reverse) cannot be passed by mistake: a wait on `wake` ends because `flag`
## is already set, and `flag` alone is enough for a caller that never waits.
##
## This module owns no handler; interrupt.nim produces the process's signal.
## The engine, the CLI and devquery take the value and import nothing from the
## handler, so tests build their own with `initStop` and drive it by hand.
##
## The signal also reaches the cancellable region: which blocking calls the
## handler may abort. `cancellable` opens it for one call; `shielded` holds the
## handler's cancel off for a step that must finish once begun, and hands that
## step a signal with no stop in it. The shield means one thing to the handler
## and to the waits: nothing cancels the step, its waits do not end on the stop
## and its calls are not refused, so the cleanup that runs after a stop can
## still issue its ioctls.

include "warnings.inc"

import std/atomics
import vendor/results
import errors, win32

{.push raises: [].}

type
  Region* {.byref.} = object
    ## What the handler reads to decide whether it may cancel. By reference: the
    ## lock has one address, and a copy would read the fields outside it.
    lock: SrwLock    # held by the handler across {check, cancel}; taken by the
                     # main thread to change either field below
    inside: bool     # the main thread is inside the cancellable region
    shields: int     # shielded scopes the main thread is inside

  StopSignal* = object
    flag: ptr Atomic[bool]   # nil: no stop can ever be requested
    wake: Waitable           # a manual-reset event set after the flag, or nil
    region: ptr Region       # nil: no handler cancels anything for this signal

  Stopped* = object
    ## A stop is not an error: it carries nothing, because the code that asked
    ## already knows where it was.

  Answer*[T] = Result[T, Stopped]
    ## What a wait or a question comes back with: the answer, or the stop. A
    ## question the device simply does not answer is an answer (none, or the
    ## documented fallback), never an error.

  Asked*[T] = Answer[Result[T, WinddError]]
    ## A call with three outcomes: the value, the stop, or its own failure, so a
    ## stop cannot be mistaken for a failure. `?` does not cross the inner Result
    ## (it converts only to the same error type), so: `?` peels the stop where a
    ## failure is an answer, `through` passes both where a failure propagates,
    ## and `failed` and `answered` build the two inner outcomes.

template failed*(e: untyped): untyped =
  ## The call's own failure, in a proc that returns the three outcomes.
  typeof(result).ok(typeof(result.get).err(e))

template answered*(v: untyped): untyped =
  ## The call's value, in a proc that returns the three outcomes.
  typeof(result).ok(typeof(result.get).ok(v))

template answered*(): untyped =
  typeof(result).ok(typeof(result.get).ok())

template through*(a: untyped): untyped =
  ## The value of `a`; a stop or a failure returns from the proc as itself. The
  ## failure types must match: a caller with its own converts after a `?`.
  let asked = a
  if asked.isErr: return err(typeof(result), asked.error)
  if asked.get.isErr: return failed(asked.get.error)
  asked.get.get

proc noStop*(): StopSignal = StopSignal()
  ## No interrupt: `stopped` is always false and nothing wakes a wait.

proc initStop*(flag: ptr Atomic[bool]; wake: Waitable = Waitable(nil);
               region: ptr Region = nil): StopSignal =
  ## The flag and the region must outlive the signal. The wake, when given, is
  ## set only after the flag is, so a wait that ends on it finds `stopped` true.
  doAssert flag != nil, "initStop: a stop signal needs its flag"
  StopSignal(flag: flag, wake: wake, region: region)

proc stopped*(s: StopSignal): bool =
  s.flag != nil and s.flag[].load()

proc waitable*(s: StopSignal): Waitable = s.wake
  ## What a multi-wait adds to wake on a stop; nil when nothing can wake it.

proc hasWake*(s: StopSignal): bool = pointer(s.wake) != nil
  ## Whether a wait can be woken by a stop (false for `noStop`, or a flag alone).

proc aborted*(c: Cause): bool =
  ## What a cancelled call comes back with, by its cause alone: 995, or the
  ## STATUS_CANCELLED of an Nt query. For a wait that already knows who asked.
  case c.origin
  of oOwn: false
  of oWin32: c.code == errOperationAborted
  of oNt: c.status == STATUS_CANCELLED

proc aborted*(s: StopSignal; c: Cause): bool =
  ## A call came back cancelled while the stop is set: the stop's own cancel
  ## (CancelSynchronousIo, CancelIoEx) is the only thing that asks for one.
  s.stopped and aborted(c)

# The region. A template expands in its caller, which cannot see these fields,
# so each reaches them through a private proc.

proc takeLock(r: var Region) = acquireSRWLockExclusive(addr r.lock)

proc dropLock(r: var Region) = releaseSRWLockExclusive(addr r.lock)

proc initRegion*(r: var Region) =
  ## Closed, unshielded and unlocked.
  initializeSRWLock(addr r.lock)
  r.inside = false
  r.shields = 0

template locked*(r: var Region; body: untyped) =
  ## For interrupt.nim: `body` holds the region's lock, so what it reads of the
  ## region stays true until it ends. Leaving the region takes the same lock.
  takeLock(r)
  try: body
  finally: dropLock(r)

proc mayCancel*(r: Region): bool =
  ## For interrupt.nim, inside `locked`: the main thread is in the region and
  ## not in a shielded step.
  r.inside and r.shields == 0

proc enterRegion(s: StopSignal) =
  if s.region != nil:
    locked(s.region[]): s.region.inside = true

proc leaveRegion(s: StopSignal) =
  ## Takes the lock, so it returns only after a cancel the handler was issuing
  ## has been issued, and no cancel can follow it.
  if s.region != nil:
    locked(s.region[]): s.region.inside = false

proc enterShield(s: StopSignal) =
  if s.region != nil:
    locked(s.region[]): inc s.region.shields

proc leaveShield(s: StopSignal) =
  if s.region != nil:
    locked(s.region[]): dec s.region.shields

proc isShielded*(s: StopSignal): bool =
  ## Whether a `shielded` scope of this signal is open; false with no region.
  if s.region != nil:
    locked(s.region[]): result = s.region.shields > 0

template cancellable*(stop: StopSignal; body: untyped): untyped =
  ## Run `body` as the cancellable region: a stop's cancel may abort a blocking
  ## call in it. The region is closed on every exit.
  let entered = stop
  enterRegion(entered)
  try: body
  finally: leaveRegion(entered)

template blocking*(stop: StopSignal; whenStopped, call: untyped): untyped =
  ## One blocking call of a phase, and only that call, is the cancellable
  ## region: a press cancels it, and nothing the caller does between two calls
  ## can be cancelled. The stop is checked first: once it is up the call is not
  ## made and the enclosing proc returns `whenStopped` (an expression of its
  ## own result type, evaluated only then). For use in a proc returning a Result.
  if stop.stopped: return whenStopped
  cancellable(stop, call)

template shielded*(stop: StopSignal; quiet, body: untyped): untyped =
  ## Run `body` shielded from the handler's cancel, even inside the region, with
  ## `quiet` bound to `noStop()`: what it waits on or issues through `quiet` sees
  ## no stop. Lifted on every exit, and a cancel the shield was holding off then
  ## reaches whatever call comes next.
  let entered = stop
  enterShield(entered)
  try:
    let quiet {.used.} = noStop()
    body
  finally: leaveShield(entered)
