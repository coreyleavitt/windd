## s16: error values rendered purely. The system text is injected, so nothing
## here calls FormatMessageW; the e2e gate checks the real text.

import std/[options, unittest]
import windd/[errors, inventory]

const lockText = "The process cannot access the file because another process " &
                 "has locked a portion of the file"

suite "tidyMessage":
  test "FormatMessageW's trailing period and CRLF go":
    check tidyMessage(lockText & ".\r\n") == lockText
    check tidyMessage(lockText & ". \r\n") == lockText
    check tidyMessage(lockText & "\r\n") == lockText

  test "interior periods and text are untouched":
    check tidyMessage("a. b\r\n") == "a. b"
    check tidyMessage("") == ""
    check tidyMessage("\r\n") == ""

suite "rendering":
  test "a read names the operation, the endpoint, the offset and the code":
    let e = WinddError(op: opRead, role: rSrc, endpoint: "C:\\data\\in.img",
                       offset: 8388608, code: 33, msg: tidyMessage(lockText & ".\r\n"))
    check $e == "reading source C:\\data\\in.img at offset 8388608: " & lockText &
                " (error 33)"

  test "a write names the target":
    let e = WinddError(op: opWrite, role: rDst, endpoint: "out.img", offset: 512,
                       code: 112, msg: "There is not enough space on the disk")
    check $e == "writing target out.img at offset 512: " &
                "There is not enough space on the disk (error 112)"

  test "an open has no offset":
    let e = WinddError(op: opOpen, role: rDst, endpoint: "out.img", code: 32,
                       msg: "The process cannot access the file")
    check $e == "opening target out.img: The process cannot access the file (error 32)"

  test "windd's own conditions carry no code":
    let e = WinddError(op: opRead, role: rSrc, endpoint: "in.img", offset: 4096,
                       msg: sourceShorterMsg)
    check $e == "reading source in.img at offset 4096: " & sourceShorterMsg

  test "the end of the target and a flush say what they did":
    check $WinddError(op: opSetEof, role: rDst, endpoint: "o", offset: 10,
                      code: 87, msg: "x") == "setting the end of target o at offset 10: x (error 87)"
    check $WinddError(op: opFlush, role: rDst, endpoint: "o", code: 6,
                      msg: "x") == "flushing target o: x (error 6)"

  test "a code with no system text still shows the code":
    let e = WinddError(op: opRead, role: rSrc, endpoint: "in", offset: 0, code: 99999)
    check $e == "reading source in at offset 0: (error 99999)"

  test "no endpoint yet renders without a gap":
    let e = WinddError(op: opOpen, role: rSrc, code: 2, msg: "not found")
    check $e == "opening source: not found (error 2)"

suite "exitCode":
  ## Policy: an error before any I/O (open, buffers) is 2; any other copy error
  ## or a failed final flush is 3; otherwise a stop is 4; otherwise 0. 3 beats 4.
  test "the truth table":
    let e = some(WinddError(op: opRead, role: rSrc))
    check exitCode(copyClass(none(WinddError), stopped = false, flushFailed = false)) == 0
    check exitCode(copyClass(none(WinddError), stopped = true, flushFailed = false)) == 4
    check exitCode(copyClass(none(WinddError), stopped = false, flushFailed = true)) == 3
    check exitCode(copyClass(none(WinddError), stopped = true, flushFailed = true)) == 3
    check exitCode(copyClass(e, stopped = false, flushFailed = false)) == 3
    check exitCode(copyClass(e, stopped = true, flushFailed = false)) == 3
    check exitCode(copyClass(e, stopped = false, flushFailed = true)) == 3
    check exitCode(copyClass(e, stopped = true, flushFailed = true)) == 3

  test "an error before any I/O (an open, or the buffers) is 2, not 3":
    let open = some(WinddError(op: opOpen, role: rDst))
    let alloc = some(WinddError(op: opAlloc, code: 8))
    for e in [open, alloc]:
      check exitCode(copyClass(e, stopped = false, flushFailed = false)) == 2
      check exitCode(copyClass(e, stopped = true, flushFailed = false)) == 2

suite "exit classes":
  test "the numbers are the RFC table, and appear nowhere else":
    check exitCode(ecOk) == 0
    check exitCode(ecUsage) == 1
    check exitCode(ecOpen) == 2
    check exitCode(ecCopy) == 3
    check exitCode(ecStopped) == 4

  test "an error value's class follows its operation":
    check failureClass(WinddError(op: opOpen)) == ecOpen
    check failureClass(WinddError(op: opAlloc)) == ecOpen
    for op in [opRead, opWrite, opSetEof, opFlush]:
      check failureClass(WinddError(op: op)) == ecCopy

  test "a changed target is a refusal (1), by kind and not by its words":
    let e = WinddError(kind: ekTargetChanged, op: opOpen, role: rDst)
    check failureClass(e) == ecUsage
    check copyClass(some(e), stopped = false, flushFailed = false) == ecUsage
    check $e == "target changed while opening"
    var named = e
    named.endpoint = "out.img"
    check $named == "target changed while opening: out.img"
    # the same words on an ordinary open failure stay a set-up failure
    check failureClass(WinddError(op: opOpen, msg: "target changed while opening")) == ecOpen

  test "copyClass: 3 beats 4, a flush failure is 3":
    check copyClass(none(WinddError), true, true) == ecCopy
    check copyClass(none(WinddError), true, false) == ecStopped
    check copyClass(none(WinddError), false, false) == ecOk

suite "rendering the transfer buffers":
  test "an allocation names neither endpoint nor an offset":
    let e = WinddError(op: opAlloc, code: 8,
                       msg: "4294967296 bytes requested: Not enough memory",
                       hint: "use a smaller bs=")
    check $e == "allocating the transfer buffers: 4294967296 bytes requested: " &
                "Not enough memory (error 8); use a smaller bs="

suite "listing failures are not copy errors (F14)":
  test "a ListFailure renders its step, the system text and the code":
    let f = ListFailure(step: "enumerating volumes (FindFirstVolumeW)", code: 5,
                        text: "Access is denied")
    check $f == "listing disks: enumerating volumes (FindFirstVolumeW): " &
                "Access is denied (error 5)"
    check reason(f) == "enumerating volumes (FindFirstVolumeW): Access is denied (error 5)"

  test "no system text leaves the step and the code":
    check $ListFailure(step: "enumerating disk devices", code: 99999) ==
          "listing disks: enumerating disk devices (error 99999)"
