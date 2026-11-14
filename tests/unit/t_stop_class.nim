## R3b (F76), RFC-0007 s29b: a stop is not an error value. The question layer
## answers `Stopped`, and each adapter's exit makes it `sbStopped` once, through
## `setback`, whose class is exit 4; an independent 995 (a write that was never
## cancelled, with or without a stop pressed) stays an ordinary I/O error.

import std/[options, unittest]
import vendor/results
import windd/[errors, refusal, setback, stop]
import ../support/teststop

const
  cancelledCode = 995'u32
  cancelledStatus = NtStatus(0xC0000120'u32)   # STATUS_CANCELLED, as an Nt query returns it

proc io(op: IoOp; code = cancelledCode): WinddError =
  WinddError(op: op, role: rDst, cause: win32Cause(Win32Code(code), "x"))

proc asked(e: WinddError): Asked[int] = failed(e)

suite "a stop that became a setback":
  test "sbStopped is interrupted (4), whoever it came from":
    check classOf(Setback(kind: sbStopped)) == ecStopped
    check exitCode(classOf(Setback(kind: sbStopped, created: true))) == 4

  test "a failure keeps the class of its error":
    check classOf(Setback(kind: sbFailed, err: io(opOpen, 5))) == ecOpen
    check classOf(Setback(kind: sbFailed, err: io(opWrite))) == ecCopy

  test "a refusal is class 1, by its kind and not by its words":
    check classOf(Setback(kind: sbRefused, refusal: aboutSide(Why(kind: wTargetChanged), rDst))) == ecUsage
    check exitCode(classOf(Setback(kind: sbRefused, refusal: aboutSide(Why(kind: wTargetChanged), rDst), created: true))) == 1
    let sameWords = WinddError(op: opOpen, cause: ownCause("target changed while opening"))
    check classOf(Setback(kind: sbFailed, err: sameWords)) == ecOpen

  test "the text":
    let ops = spelled("in", "x")
    check render(Setback(kind: sbStopped), ops) == interruptedWhileOpening
    check render(Setback(kind: sbStopped, created: true), ops) == "interrupted while opening"
    check render(Setback(kind: sbFailed, err: io(opWrite)), ops) == $io(opWrite)
    check render(Setback(kind: sbRefused, refusal: aboutSide(Why(kind: wTargetChanged), rDst)), ops) ==
      "target changed while opening, so nothing was written: x"

suite "an independent 995 is an ordinary error":
  test "a 995 keeps its operation's class, with no stop in sight":
    check failureClass(io(opOpen)) == ecOpen
    check failureClass(io(opRead)) == ecCopy
    check failureClass(io(opWrite)) == ecCopy
    check failureClass(io(opFlush)) == ecCopy
    check failureClass(io(opSetEof)) == ecCopy

  test "a write error with code 995 renders as a write failure":
    check $io(opWrite) == "writing target at offset 0: x (error 995)"

suite "copyClass classifies each error once":
  test "a copy error decides, whatever the flush":
    check copyClass(failedEnd(io(opRead, 33)), none(WinddError)) == ecCopy
    check copyClass(failedEnd(io(opOpen)), none(WinddError)) == ecOpen

  test "a flush I/O error is 3, and beats an interrupt":
    check copyClass(Ending(kind: ekEnded), some(io(opFlush))) == ecCopy
    check copyClass(stoppedEnd(), some(io(opFlush, 5))) == ecCopy     # 3 beats 4

  test "a stop alone is an interrupt; nothing is success":
    check copyClass(stoppedEnd(), none(WinddError)) == ecStopped
    check copyClass(Ending(kind: ekEnded), none(WinddError)) == ecOk

suite "aborted: a call that came back cancelled under the stop":
  let cancelledWin32 = win32Cause(Win32Code(cancelledCode))
  let cancelledNt = ntCause("NtQueryInformationFile", cancelledStatus)

  test "either origin of the cancel, with the stop set":
    let ts = newTestStop()
    ts.trigger()
    check ts.sig.aborted(cancelledWin32)
    check ts.sig.aborted(cancelledNt)

  test "either origin of the cancel, by its cause alone, stop or no stop":
    check aborted(cancelledWin32)
    check aborted(cancelledNt)

  test "no stop, no abort":
    let ts = newTestStop()
    check not ts.sig.aborted(cancelledWin32)
    check not ts.sig.aborted(cancelledNt)
    check not noStop().aborted(cancelledWin32)
    check not noStop().aborted(cancelledNt)

  test "another code is never the stop's":
    let ts = newTestStop()
    ts.trigger()
    check not ts.sig.aborted(win32Cause(Win32Code(5)))
    check not ts.sig.aborted(win32Cause(Win32Code(0)))
    check not ts.sig.aborted(ntCause("NtQueryInformationFile", NtStatus(0xC0000022'u32)))

  test "each number means its cancel only in its own origin, and windd's words are never one":
    let ts = newTestStop()
    ts.trigger()
    check not ts.sig.aborted(win32Cause(Win32Code(uint32(cancelledStatus))))
    check not ts.sig.aborted(ntCause("NtQueryInformationFile", NtStatus(cancelledCode)))
    check not ts.sig.aborted(ownCause("cancelled"))

suite "setback: the one conversion":
  test "Stopped becomes sbStopped, with what the exit knows of the target":
    let stoppedCall = Asked[int].err(Stopped())
    let plain = setback(stoppedCall, noStop())
    check plain.isErr
    check plain.error.kind == sbStopped
    check not plain.error.created
    check setback(stoppedCall, noStop(), created = true).error.created

  test "an answer is the value":
    proc answering(): Asked[int] = answered(7)
    check setback(answering(), noStop()).get == 7

  test "an open-class 995 with the stop set is a stop: a synchronous call has no Answer":
    let ts = newTestStop()
    ts.trigger()
    let r = setback(asked(WinddError(op: opOpen, role: rSrc, endpoint: "a", cause: win32Cause(Win32Code(cancelledCode)))),
                    ts.sig)
    check r.error.kind == sbStopped

  test "the same 995 with no stop is ordinary":
    let ts = newTestStop()
    check setback(asked(io(opOpen)), ts.sig).error.kind == sbFailed
    check setback(asked(io(opOpen)), noStop()).error.kind == sbFailed

  test "a write or an allocation is never converted":
    let ts = newTestStop()
    ts.trigger()
    check setback(asked(io(opWrite)), ts.sig).error.kind == sbFailed
    check setback(asked(io(opAlloc)), ts.sig).error.kind == sbFailed
    check setback(asked(io(opOpen, 5)), ts.sig).error.kind == sbFailed

  test "a failure carries its error and what the exit knows of the target":
    let r = setback(asked(io(opOpen, 5)), noStop(), created = true)
    check r.error.err.cause.code == errAccessDenied
    check r.error.created

suite "Asked: three outcomes, and the templates that cross them":
  proc refused(): Asked[int] = failed(io(opOpen, 5))
  proc stoppedCall(): Asked[int] = err(Stopped())
  proc fine(): Asked[int] = answered(3)
  proc doneVoid(): Asked[void] = answered()

  proc peeled(a: Asked[int]): Answer[bool] =
    ## A failure is an answer: `?` peels the stop and leaves the inner Result.
    let r = ?a
    if r.isErr: return ok(false)
    ok(r.get == 3)

  proc passed(a: Asked[int]): Asked[string] =
    ## A failure propagates: `through` passes both and leaves the value.
    answered($through(a))

  test "`?` passes the stop and leaves the failure to the caller":
    check peeled(fine()).get
    check not peeled(refused()).get
    check peeled(stoppedCall()).isErr

  test "`through` passes the stop and the failure and leaves the value":
    check passed(fine()).get.get == "3"
    check passed(refused()).get.error.cause.code == errAccessDenied
    check passed(stoppedCall()).isErr

  test "the void form":
    proc viaVoid(): Asked[int] =
      through(doneVoid())
      answered(1)
    check viaVoid().get.get == 1
