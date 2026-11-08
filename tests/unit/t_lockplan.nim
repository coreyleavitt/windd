## RFC-0002 s6: the lock, retry and dismount sequence as a pure machine. Every
## path with its exact ask sequence, and a nelli property that any run of outcomes
## ends within the schedule and dismounts only what it has locked. Pure.

import std/[sequtils, strutils, unittest]
import ../../vendor/nelli/nelli/[strategy, engine, datasource]
# int128 is imported for its `<`, as t_plan_props does.
import ../../vendor/nelli/nelli/int128
import windd/[errors, lockplan]

const busyText = "access denied"

proc busyCause(): Cause = ownCause(busyText)

proc render(s: Step): string =
  ## One word per ask or verdict, so a whole path is one comparable string.
  case s.kind
  of sNeed:
    case s.need.kind
    of nLock: "lock" & $s.need.volume & "#" & $s.need.attempt
    of nDismount: "dismount" & $s.need.dismountVolume
    of nWait: "wait" & $s.need.ms
  of sVerdict:
    case s.verdict.kind
    of vHeld: "held"
    of vBusy: "busy" & $s.verdict.busyVolume
    of vFailed: "failed" & $s.verdict.failedVolume
    of vStopped: "stopped"

type Answer = enum
  aOk, aBusy, aFail, aSlept, aStopped

proc outcome(a: Answer): LockOutcome =
  case a
  of aOk: locked()
  of aBusy: lockBusy(busyCause())
  of aFail: lockFailed(ownCause("failed"))
  else: raise newException(Defect, "not an outcome")

proc drive(n: int; answers: openArray[Answer]): seq[string] =
  ## Runs the machine over `n` volumes, answering each ask from `answers` in order,
  ## and records every ask and the verdict. Fails when the answers run out or are
  ## not all used.
  var step = start(n)
  var next = 0
  result.add render(step)
  while step.kind == sNeed:
    doAssert next < answers.len, "answers ran out after " & result.join(" ")
    let a = answers[next]
    inc next
    let need = step.need
    step = case need.kind
      of nLock: afterLock(n, need.volume, need.attempt, outcome(a))
      of nDismount: afterDismount(n, need.dismountVolume, outcome(a))
      of nWait: afterWait(need.waitVolume, need.waitAttempt, a == aStopped)
    result.add render(step)
  doAssert next == answers.len, "unused answers"

suite "the backoff schedule":
  test "its stated total is its sum, and under 30 s":
    var sum = 0
    for ms in backoffMs: sum += ms
    echo "backoff: ", backoffMs.len, " waits, total ", sum, " ms"
    check sum == backoffTotalMs
    check backoffTotalMs < maxBackoffTotalMs
    check maxBackoffTotalMs == 30_000
    check maxAttempts == backoffMs.len + 1

  test "every wait is positive":
    check backoffMs.allIt(it > 0)

suite "the lock sequence":
  test "no volume holds at once":
    check drive(0, []) == @["held"]

  test "one volume: lock, then dismount":
    check drive(1, [aOk, aOk]) == @["lock0#1", "dismount0", "held"]

  test "many volumes: every lock first, then every dismount":
    check drive(3, [aOk, aOk, aOk, aOk, aOk, aOk]) ==
      @["lock0#1", "lock1#1", "lock2#1", "dismount0", "dismount1", "dismount2", "held"]

  test "busy then success: waits the first interval and tries again":
    check drive(1, [aBusy, aSlept, aOk, aOk]) ==
      @["lock0#1", "wait100", "lock0#2", "dismount0", "held"]

  test "busy on the second volume retries that volume, not the first":
    check drive(2, [aOk, aBusy, aSlept, aBusy, aSlept, aOk, aOk, aOk]) ==
      @["lock0#1", "lock1#1", "wait100", "lock1#2", "wait200", "lock1#3",
        "dismount0", "dismount1", "held"]

  test "busy until the schedule is exhausted is busy, after every wait":
    var answers: seq[Answer]
    var expected = @["lock0#1"]
    for k in 1 .. backoffMs.len:
      answers.add [aBusy, aSlept]
      expected.add "wait" & $backoffMs[k - 1]
      expected.add "lock0#" & $(k + 1)
    answers.add aBusy
    expected.add "busy0"
    check drive(1, answers) == expected
    check expected.len == 2 * backoffMs.len + 2

  test "the last attempt is the schedule's length plus one":
    check render(afterLock(1, 0, maxAttempts, lockBusy(busyCause()))) == "busy0"
    check render(afterLock(1, 0, maxAttempts - 1, lockBusy(busyCause()))) ==
      "wait" & $backoffMs[^1]

  test "a lock failure ends it at once, naming the volume and keeping the cause":
    check drive(3, [aOk, aFail]) == @["lock0#1", "lock1#1", "failed1"]
    let s = afterLock(3, 2, 1, lockFailed(ownCause("denied for good")))
    check s.kind == sVerdict and s.verdict.kind == vFailed
    check s.verdict.failedVolume == 2 and s.verdict.failure.text == "denied for good"

  test "a lock failure after a busy attempt still fails, with no more waiting":
    check drive(1, [aBusy, aSlept, aFail]) == @["lock0#1", "wait100", "lock0#2", "failed0"]

  test "a dismount failure ends it, naming the volume":
    check drive(2, [aOk, aOk, aOk, aFail]) ==
      @["lock0#1", "lock1#1", "dismount0", "dismount1", "failed1"]
    check drive(2, [aOk, aOk, aFail]) == @["lock0#1", "lock1#1", "dismount0", "failed0"]

  test "a busy dismount is a failure, not a wait":
    check drive(1, [aOk, aBusy]) == @["lock0#1", "dismount0", "failed0"]
    let s = afterDismount(1, 0, lockBusy(busyCause()))
    check s.verdict.kind == vFailed and s.verdict.failure.text == busyText

  test "a stop between attempts ends it, with nothing more asked":
    check drive(1, [aBusy, aStopped]) == @["lock0#1", "wait100", "stopped"]
    check drive(2, [aOk, aBusy, aSlept, aBusy, aStopped]) ==
      @["lock0#1", "lock1#1", "wait100", "lock1#2", "wait200", "stopped"]

  test "a stop at the last wait is still a stop":
    var answers: seq[Answer]
    for k in 1 .. backoffMs.len - 1: answers.add [aBusy, aSlept]
    answers.add [aBusy, aStopped]
    check drive(1, answers)[^1] == "stopped"

# ---- the property -----------------------------------------------------------

proc drawI(src: var DataSource; lo, hi: int): int = generate(integers(lo, hi), src)

type Run = object
  n: int
  answers: seq[int]      ## the draw per ask: 0 ok, 1 busy, 2 fail, 3 stop (for a wait)

proc runs(): Strategy[Run] =
  newStrategy(proc (src: var DataSource): Run =
    result.n = drawI(src, 0, 6)
    for _ in 0 ..< 200:
      result.answers.add (case drawI(src, 0, 9)
                          of 0 .. 4: 0
                          of 5 .. 7: 1
                          of 8: 2
                          else: 3))

proc outcomeOf(a: int): LockOutcome =
  if a == 0: locked() elif a == 1: lockBusy(busyCause()) else: lockFailed(busyCause())

proc holdsProperty(r: Run) =
  var step = start(r.n)
  var held = newSeq[bool](r.n)
  var asks = 0
  # every attempt and its wait, per volume, then the dismounts
  let bound = r.n * (2 * maxAttempts) + r.n + 1
  while step.kind == sNeed:
    inc asks
    doAssert asks <= bound, "no end within the schedule: " & $asks
    let a = r.answers[asks - 1]
    let need = step.need
    case need.kind
    of nLock:
      doAssert need.volume in 0 ..< r.n and need.attempt in 1 .. maxAttempts
      if a == 0: held[need.volume] = true
      step = afterLock(r.n, need.volume, need.attempt, outcomeOf(a))
    of nDismount:
      doAssert need.dismountVolume in 0 ..< r.n
      doAssert held[need.dismountVolume], "dismount of a volume not locked"
      doAssert held.allIt(it), "dismount before every lock is held"
      step = afterDismount(r.n, need.dismountVolume, outcomeOf(a))
    of nWait:
      doAssert need.ms in backoffMs
      step = afterWait(need.waitVolume, need.waitAttempt, a == 3)
  if step.verdict.kind == vHeld: doAssert held.allIt(it)

suite "lock plan properties":
  test "any outcome sequence ends within the schedule and dismounts only what it locked":
    let res = forAll(runs(), holdsProperty,
                     Settings(maxExamples: 400, seed: 0x4c4f434b'u64, testId: "lockplan",
                              printEvents: false))
    if res.outcome != otPassed:
      doAssert false, repro(res)
