## R2b (F52): an operation the stop request aborted (ERROR_OPERATION_ABORTED
## while the stop flag is set) is exit 4 wherever it happened; the same code
## with the flag clear is an ordinary failure. One place decides: errors.nim.

import std/[options, unittest]
import windd/errors

const aborted = 995'u32

proc err(op: IoOp; code = aborted): WinddError =
  WinddError(op: op, role: rDst, code: code, msg: "x")

suite "an abort the stop request caused":
  test "995 with the flag set is interrupted for every operation":
    for op in [opOpen, opRead, opWrite, opSetEof, opFlush]:
      check failureClass(err(op), stopRequested = true) == ecStopped
      check exitCode(failureClass(err(op), stopRequested = true)) == 4

  test "995 with the flag clear keeps its ordinary class":
    check failureClass(err(opOpen)) == ecOpen
    check failureClass(err(opRead)) == ecCopy
    check failureClass(err(opFlush), stopRequested = false) == ecCopy
    check failureClass(err(opSetEof)) == ecCopy

  test "another code with the flag set is still a failure":
    check failureClass(err(opRead, 33), stopRequested = true) == ecCopy
    check failureClass(err(opOpen, 5), stopRequested = true) == ecOpen

  test "a refusal is not an abort":
    let changed = WinddError(kind: ekTargetChanged, op: opOpen, code: aborted)
    check failureClass(changed, stopRequested = true) == ecUsage

  test "copyClass: an abort in the final set-end is an interrupt only with the flag set":
    let e = some(err(opSetEof))
    check exitCode(copyClass(e, stopped = false, flushFailed = false,
                             stopRequested = true)) == 4
    check exitCode(copyClass(e, stopped = false, flushFailed = false)) == 3
    check exitCode(copyClass(e, stopped = true, flushFailed = false)) == 3

  test "the interrupted text says the target may be incomplete where a write could have been cut":
    check interruptedText(err(opOpen)) == "interrupted while opening"
    check interruptedText(err(opFlush)) ==
      "interrupted while flushing; the target may be incomplete or not fully flushed"
    check interruptedText(err(opSetEof)) ==
      "interrupted while setting the end of the target; the target may be incomplete or not fully flushed"
