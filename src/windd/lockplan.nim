## The lock, retry and dismount sequence of a device write (RFC-0002 s6), apart
## from making the calls. Pure, shaped like openplan.nim: `start`, then each
## answer's function gives the next ask or the verdict, so the decisions and
## their order are all here and win32lock only makes the calls, each at most once.
##
## The order: every volume of the set is locked first, in the set's order, and
## only then is each dismounted, in the same order. A dismount invalidates the
## volume's open handles, so none is done until every lock is held: a volume that
## is busy leaves the others locked but mounted, not dismounted for nothing.
##
## A busy volume (the outcome kind, whatever Win32 code the adapter read it from:
## access denied, a sharing violation) is retried after each wait of `backoffMs`
## in turn; when the schedule is exhausted the verdict is vBusy. Any other failure
## of a lock, and any failure of a dismount, is vFailed with its cause.
##
## A stop between attempts is an answer to the wait: the session checks stop while
## it serves nWait and says whether it slept the whole time.

include "warnings.inc"
include "strict.inc"

import errors

{.push raises: [], tags: [], noSideEffect.}

const
  backoffMs*: array[11, int] = [100, 200, 400, 800, 1600, 2000, 2000, 2000, 2000, 2000, 2000]
    ## The wait after each busy attempt, in order: attempt k busy waits `backoffMs[k-1]`
    ## and tries again, so a volume is tried `backoffMs.len + 1` times.
  backoffTotalMs* = 15_100
    ## Their sum, stated: 15.1 s, and held under 30 s below, so the contention script
    ## (RFC-0002 s14) fits its 300 s cap with the volumes of a disk to spare.
  maxBackoffTotalMs* = 30_000
  maxAttempts* = backoffMs.len + 1

func total(): int =
  result = 0
  for ms in backoffMs: result += ms

static:
  doAssert total() == backoffTotalMs, "backoffTotalMs states the sum of backoffMs"
  doAssert backoffTotalMs < maxBackoffTotalMs, "the backoff stays under 30 s"

type
  NeedKind* = enum
    nLock      ## FSCTL_LOCK_VOLUME on volume i, attempt k
    nDismount  ## FSCTL_DISMOUNT_VOLUME on volume i, which is locked
    nWait      ## sleep ms, watching for a stop, then answer `afterWait`

  Need* = object
    ## What the session does next. The index is the volume's place in the set.
    case kind*: NeedKind
    of nLock:
      volume*: int
      attempt*: int     ## 1-based: the number the trace line carries
    of nDismount:
      dismountVolume*: int
    of nWait:
      ms*: int
      waitVolume*: int  ## the volume the wait is for and the attempt it follows,
      waitAttempt*: int ## which `afterWait` reads back

  LockOutcome* = object
    ## How a lock or a dismount ended, read once where the call returned.
    case succeeded*: bool
    of true: discard
    of false:
      busy*: bool       ## someone holds the volume open: worth a wait and a retry
      cause*: Cause

  VerdictKind* = enum
    vHeld       ## every volume is locked and dismounted
    vBusy       ## volume i stayed busy through the whole schedule
    vFailed     ## volume i failed for another reason, with its cause
    vStopped    ## a stop was seen between attempts: nothing more is asked

  Verdict* = object
    case kind*: VerdictKind
    of vHeld, vStopped: discard
    of vBusy: busyVolume*: int
    of vFailed:
      failedVolume*: int
      failure*: Cause

  StepKind* = enum sNeed, sVerdict

  Step* = object
    case kind*: StepKind
    of sNeed: need*: Need
    of sVerdict: verdict*: Verdict

func locked*(): LockOutcome = LockOutcome(succeeded: true)

func lockBusy*(cause: Cause): LockOutcome =
  LockOutcome(succeeded: false, busy: true, cause: cause)

func lockFailed*(cause: Cause): LockOutcome =
  LockOutcome(succeeded: false, busy: false, cause: cause)

func asks(n: Need): Step = Step(kind: sNeed, need: n)

func says(v: Verdict): Step = Step(kind: sVerdict, verdict: v)

func lockAsk(i, attempt: int): Step =
  asks(Need(kind: nLock, volume: i, attempt: attempt))

func start*(n: int): Step =
  ## The first ask, for a set of `n` volumes; the empty set holds at once.
  if n <= 0: says(Verdict(kind: vHeld)) else: lockAsk(0, 1)

func afterLock*(n, i, attempt: int; outcome: LockOutcome): Step =
  ## The lock of volume `i` (of `n`), on its `attempt`th try, ended as `outcome`.
  case outcome.succeeded
  of true:
    if i + 1 < n: lockAsk(i + 1, 1)
    else: asks(Need(kind: nDismount, dismountVolume: 0))   # all held: now dismount
  of false:
    if not outcome.busy:
      says(Verdict(kind: vFailed, failedVolume: i, failure: outcome.cause))
    elif attempt >= 1 and attempt <= backoffMs.len:
      asks(Need(kind: nWait, ms: backoffMs[attempt - 1], waitVolume: i, waitAttempt: attempt))
    else:
      says(Verdict(kind: vBusy, busyVolume: i))

func afterWait*(i, attempt: int; stopped: bool): Step =
  ## The wait ended: slept the time, or cut short by a stop.
  if stopped: says(Verdict(kind: vStopped)) else: lockAsk(i, attempt + 1)

func afterDismount*(n, i: int; outcome: LockOutcome): Step =
  ## The dismount of volume `i` (of `n`) ended as `outcome`. A busy dismount is no
  ## different from any other failure: the volume is locked, so nothing is to wait for.
  case outcome.succeeded
  of true:
    if i + 1 < n: asks(Need(kind: nDismount, dismountVolume: i + 1))
    else: says(Verdict(kind: vHeld))
  of false:
    says(Verdict(kind: vFailed, failedVolume: i, failure: outcome.cause))
