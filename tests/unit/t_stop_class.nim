## R3b (F76): an operation the stop request aborted is an `ekStopped` error,
## built where the abort is observed. Its class is exit 4 whatever the op; an
## independent 995 (a write that was never cancelled, with or without a stop
## pressed) is an ordinary I/O error. Nothing here reads a stop flag: the
## classes are a function of the error values alone.

import std/[options, unittest]
import windd/[errors, stop]
import ../support/teststop

const aborted = 995'u32

proc io(op: IoOp; code = aborted): WinddError =
  WinddError(op: op, role: rDst, code: code, msg: "x")

suite "an error the stop caused":
  test "ekStopped is interrupted (4), and always an open-phase call (F100)":
    # The only calls a stop cancels are the pre-copy region's; a read, a write,
    # a set-end or a flush is never reported as stopped (the copy's own stop is
    # Outcome.stopped), so stoppedAt takes no operation to choose.
    for role in [rSrc, rDst]:
      let e = stoppedAt(role)
      check e.kind == ekStopped
      check e.op == opOpen
      check e.role == role
      check failureClass(e) == ecStopped
      check exitCode(failureClass(e)) == 4

  test "the text":
    check $stoppedAt(rSrc, "in.img") == "interrupted while opening"
    check $stoppedAt(rDst) == "interrupted while opening"

suite "an independent 995 is an ordinary error":
  test "a 995 keeps its operation's class, with no stop in sight":
    check failureClass(io(opOpen)) == ecOpen
    check failureClass(io(opRead)) == ecCopy
    check failureClass(io(opWrite)) == ecCopy
    check failureClass(io(opFlush)) == ecCopy
    check failureClass(io(opSetEof)) == ecCopy

  test "a write error with code 995 renders as a write failure":
    check $io(opWrite) == "writing target at offset 0: x (error 995)"

  test "a refusal is not a stop":
    let changed = WinddError(kind: ekTargetChanged, op: opOpen, code: aborted)
    check failureClass(changed) == ecUsage

suite "copyClass classifies each error once":
  test "a copy error decides, whatever the flush and the early end":
    check copyClass(some(io(opRead, 33)), none(WinddError), false) == ecCopy
    check copyClass(some(io(opOpen)), none(WinddError), true) == ecOpen

  test "a flush I/O error is 3, and beats an interrupt":
    check copyClass(none(WinddError), some(io(opFlush)), false) == ecCopy
    check copyClass(none(WinddError), some(io(opFlush, 5)), true) == ecCopy     # 3 beats 4

  test "an early end alone is an interrupt; nothing is success":
    check copyClass(none(WinddError), none(WinddError), true) == ecStopped
    check copyClass(none(WinddError), none(WinddError), false) == ecOk

suite "observed: the region wrapper's one conversion":
  test "an open-class 995 with the stop set is a stop":
    let ts = newTestStop()
    ts.trigger()
    let e = ts.sig.observed(WinddError(op: opOpen, role: rSrc, endpoint: "a", code: aborted))
    check e.kind == ekStopped
    check e.op == opOpen
    check e.role == rSrc
    check e.endpoint == "a"

  test "the same 995 with no stop is ordinary":
    let ts = newTestStop()
    check ts.sig.observed(io(opOpen)).kind == ekIo
    check noStop().observed(io(opOpen)).kind == ekIo

  test "a write or an allocation is never converted":
    let ts = newTestStop()
    ts.trigger()
    check ts.sig.observed(io(opWrite)).kind == ekIo
    check ts.sig.observed(io(opAlloc)).kind == ekIo
    check ts.sig.observed(io(opOpen, 5)).kind == ekIo
