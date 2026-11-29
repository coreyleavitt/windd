## s16: error values rendered purely. The system text is injected, so nothing
## here calls FormatMessageW; the e2e gate checks the real text.

import std/[options, strutils, unittest]
import windd/[errors, help, inventory, lockplan]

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

suite "the internal error":
  test "its class is exit 6":
    check exitCode(ecInternal) == 6

  test "each phase claims what it knows and no more about the target":
    check internalErrorMessage("boom", phNoCopy) == "windd: internal error: boom"
    check internalErrorMessage("boom", phBeforeCopy) ==
      "windd: internal error before the copy started: boom; nothing was copied, " &
      "but an empty target may have been created"
    check internalErrorMessage("boom", phDuringCopy) ==
      "windd: internal error during the copy: boom; the target may be partial"
    check internalErrorMessage("boom", phAfterCopy) ==
      "windd: internal error after the copy: boom; the copy loop had finished, " &
      "the final flush or the summary did not"
    check internalErrorMessage("boom", phAfterDeviceCopy) ==
      "windd: internal error after the copy: boom; the copy loop had finished, but " &
      "the flush, the partition-table update or the unlock may not have run: " &
      "replug the device (or detach and reattach it) before using it"

suite "rendering":
  test "a read names the operation, the endpoint, the offset and the code":
    let e = WinddError(op: opRead, role: rSrc, endpoint: "C:\\data\\in.img",
                       at: 8388608, cause: win32Cause(Win32Code(33), tidyMessage(lockText & ".\r\n")))
    check $e == "reading source C:\\data\\in.img at offset 8388608: " & lockText &
                " (error 33)"

  test "a write names the target":
    let e = WinddError(op: opWrite, role: rDst, endpoint: "out.img", at: 512,
                       cause: win32Cause(Win32Code(112), "There is not enough space on the disk"))
    check $e == "writing target out.img at offset 512: " &
                "There is not enough space on the disk (error 112)"

  test "an open has no offset":
    let e = WinddError(op: opOpen, role: rDst, endpoint: "out.img",
                       cause: win32Cause(Win32Code(32), "The process cannot access the file"))
    check $e == "opening target out.img: The process cannot access the file (error 32)"

  test "windd's own conditions carry no code":
    let e = WinddError(op: opRead, role: rSrc, endpoint: "in.img", at: 4096,
                       cause: ownCause(sourceShorterMsg))
    check $e == "reading source in.img at offset 4096: " & sourceShorterMsg

  test "the end of the target and a flush say what they did":
    check $WinddError(op: opSetEof, role: rDst, endpoint: "o", at: 10,
                      cause: win32Cause(Win32Code(87), "x")) == "setting the end of target o at offset 10: x (error 87)"
    check $WinddError(op: opFlush, role: rDst, endpoint: "o",
                      cause: win32Cause(Win32Code(6), "x")) == "flushing target o: x (error 6)"

  test "a code with no system text still shows the code":
    let e = WinddError(op: opRead, role: rSrc, endpoint: "in", at: 0, cause: win32Cause(Win32Code(99999)))
    check $e == "reading source in at offset 0: (error 99999)"

  test "no endpoint yet renders without a gap":
    let e = WinddError(op: opOpen, role: rSrc, cause: win32Cause(Win32Code(2), "not found"))
    check $e == "opening source: not found (error 2)"

suite "the cause of a failure":
  test "an NTSTATUS is the whole reason: no Win32 code follows it (F31)":
    let e = WinddError(op: opOpen, role: rSrc, endpoint: "\\\\.\\X:",
                       cause: ntCause("NtQueryVolumeInformationFile", NtStatus(0xC00000BB'u32)))
    check $e == "opening source \\\\.\\X:: NtQueryVolumeInformationFile failed (NTSTATUS 0xC00000BB)"

  test "an Nt query cancelled with no stop renders its own status, never 995":
    let e = WinddError(op: opOpen, role: rSrc, endpoint: "in",
                       cause: ntCause("NtQueryInformationFile", NtStatus(0xC0000120'u32)))
    check $e == "opening source in: NtQueryInformationFile failed (NTSTATUS 0xC0000120)"

  test "windd's own words append nothing":
    check $ownCause("short write") == "short write"

  test "a code beside windd's own words keeps both":
    check $win32Cause(Win32Code(5), "the file is read-only") == "the file is read-only (error 5)"

  test "a failed call that left no code states none":
    let e = WinddError(op: opFlush, role: rDst, endpoint: "o", cause: win32Cause(Win32Code(0), "x"))
    check $e == "flushing target o: x"

  test "the context is a prefix over the text, and the code still ends it":
    let e = WinddError(op: opOpen, role: rDst, endpoint: "o", context: "querying the sector size",
                       cause: win32Cause(Win32Code(87), "The parameter is incorrect"))
    check reason(e) == "querying the sector size: The parameter is incorrect"
    check $e == "opening target o: querying the sector size: The parameter is incorrect (error 87)"

  test "a context with no text stands alone, with the code":
    let e = WinddError(op: opOpen, role: rDst, endpoint: "o", context: "doing it",
                       cause: win32Cause(Win32Code(99999)))
    check reason(e) == "doing it"
    check $e == "opening target o: doing it (error 99999)"

  test "a step takes the same shape with text and without":
    check stepFailed("setting up", win32Cause(Win32Code(5), "Access is denied")) ==
          "setting up: Access is denied (error 5)"
    check stepFailed("setting up", win32Cause(Win32Code(99999))) == "setting up (error 99999)"
    check stepFailed("setting up", ownCause("")) == "setting up"

suite "exitCode":
  ## Policy: an error before any I/O (open, buffers) is 2; any other copy error
  ## or a failed final flush is 3; otherwise a stop is 4; otherwise 0. 3 beats 4.
  test "the truth table":
    let e = WinddError(op: opRead, role: rSrc)
    let fl = WinddError(op: opFlush, role: rDst)
    let nothing = none(WinddError)
    let ended = Ending(kind: ekEnded)
    let stopped = stoppedEnd()
    let failed = failedEnd(e)
    check exitCode(copyClass(ended, nothing)) == 0
    check exitCode(copyClass(stopped, nothing)) == 4
    check exitCode(copyClass(ended, some(fl))) == 3
    check exitCode(copyClass(stopped, some(fl))) == 3
    check exitCode(copyClass(failed, nothing)) == 3
    check exitCode(copyClass(failed, some(fl))) == 3
    # The error and the stop are one field, so (error, stopped) has no vector:
    # the type cannot hold it.
    check exitCode(copyClass(failedEnd(WinddError(op: opOpen, role: rDst)), some(fl))) == 2  # the error wins over a flush failure

  test "an error before any I/O (an open, or the buffers) is 2, not 3":
    let open = WinddError(op: opOpen, role: rDst)
    let alloc = WinddError(op: opAlloc, cause: win32Cause(Win32Code(8)))
    for e in [open, alloc]:
      check exitCode(copyClass(failedEnd(e), none(WinddError))) == 2

suite "exit classes":
  test "the numbers are the RFC table, and appear nowhere else":
    check exitCode(ecOk) == 0
    check exitCode(ecUsage) == 1
    check exitCode(ecOpen) == 2
    check exitCode(ecCopy) == 3
    check exitCode(ecStopped) == 4

  test "the pre-copy truncate says what was asked, at the offset":
    check $WinddError(op: opTruncate, role: rDst, endpoint: "o", at: 10,
                      cause: win32Cause(Win32Code(87), "x")) == "truncating target o at offset 10: x (error 87)"

  test "the lock and dismount name what was asked of the volume":
    check $WinddError(op: opLock, role: rDst, endpoint: r"\\.\E:",
                      cause: win32Cause(Win32Code(5), "Access is denied.")) ==
      r"locking target \\.\E:: Access is denied. (error 5)"
    check ($WinddError(op: opDismount, role: rDst, endpoint: "E:")).startsWith("dismounting target E:")

  test "an error value's class follows its operation":
    check failureClass(WinddError(op: opOpen)) == ecOpen
    check failureClass(WinddError(op: opAlloc)) == ecOpen
    check failureClass(WinddError(op: opTruncate)) == ecOpen
    check failureClass(WinddError(op: opLock)) == ecOpen
    check failureClass(WinddError(op: opDismount)) == ecOpen
    for op in [opRead, opWrite, opSetEof, opFlush]:
      check failureClass(WinddError(op: op)) == ecCopy

  test "an error value's class and text are its operation and cause, whatever the words":
    let e = WinddError(op: opOpen, role: rDst, endpoint: "out.img",
                       cause: ownCause("target changed while opening"))
    check failureClass(e) == ecOpen
    check copyClass(failedEnd(e), none(WinddError)) == ecOpen
    check $e == "opening target out.img: target changed while opening"

  test "copyClass: 3 beats 4, a flush failure is 3":
    let fl = WinddError(op: opFlush, role: rDst)
    check copyClass(stoppedEnd(), some(fl)) == ecCopy
    check copyClass(stoppedEnd(), none(WinddError)) == ecStopped
    check copyClass(Ending(kind: ekEnded), none(WinddError)) == ecOk

suite "rendering the transfer buffers":
  test "an allocation names neither endpoint nor an offset":
    let e = WinddError(op: opAlloc,
                       cause: win32Cause(Win32Code(8), "4294967296 bytes requested: Not enough memory"),
                       hint: "use a smaller bs=")
    check $e == "allocating the transfer buffers: 4294967296 bytes requested: " &
                "Not enough memory (error 8); use a smaller bs="

suite "listing failures are not copy errors (F14)":
  test "a ListFailure renders its step, the system text and the code":
    let f = ListFailure(step: "enumerating volumes (FindFirstVolumeW)",
                        cause: win32Cause(Win32Code(5), "Access is denied"))
    check $f == "listing disks: enumerating volumes (FindFirstVolumeW): " &
                "Access is denied (error 5)"
    check reason(f) == "enumerating volumes (FindFirstVolumeW): Access is denied (error 5)"

  test "no system text leaves the step and the code":
    check $ListFailure(step: "enumerating disk devices", cause: win32Cause(Win32Code(99999))) ==
          "listing disks: enumerating disk devices (error 99999)"

suite "exit table":
  test "the lines follow the code, whatever order the classes come in":
    let want = exitTable([ecOk, ecUsage, ecOpen, ecCopy, ecStopped, ecInternal])
    check exitTable([ecInternal, ecStopped, ecCopy, ecOpen, ecUsage, ecOk]) == want
    check exitTable([ecCopy, ecInternal, ecOk, ecStopped, ecUsage, ecOpen]) == want
    check want.startsWith("  0  success\n  1  usage error")
    check want.endsWith("  6  internal error (a bug in windd); the target may be partial\n")

  test "the open class names the remedy the allocation error carries, as one text":
    check allocRemedy in exitDoc[ecOpen]
    check allocRemedy == "use a smaller bs=, --transfer-size= or --queue-depth="
    check "--queue-depth" in allocRemedy

  test "a budget the one slot cannot fit is not helped by a depth: its remedy leaves --queue-depth out":
    let e = allocFailure(1024, win32Cause(Win32Code(8), "Not enough memory"), fitRemedy)
    check e.hint == fitRemedy
    check fitRemedy == "use a smaller bs= or --transfer-size="
    check "--queue-depth" notin $e
    check allocFailure(1024, win32Cause(Win32Code(8), "Not enough memory")).hint == allocRemedy

  test "a line is the code, two spaces, and the class's own text":
    check exitTable([ecOpen]) == "  2  " & exitDoc[ecOpen] & "\n"

  test "every class has a line, and the help carries them all":
    for c in ExitClass:
      check exitDoc[c].len > 0
      check ("  " & $exitCode(c) & "  " & exitDoc[c] & "\n") in helpText

suite "withText":
  test "the words change and the origin, code and status stay":
    let w = win32Cause(Win32Code(5), "a").withText("b")
    check (w.origin, w.code, w.text) == (oWin32, Win32Code(5), "b")
    let n = ntCause("x", NtStatus(7)).withText("y")
    check (n.origin, n.status, n.text) == (oNt, NtStatus(7), "y")
    check ownCause("a").withText("b").origin == oOwn

suite "the hints for a device write refused by policy or by the media (s9d)":
  # writeFailureHint(e, deviceTarget, elevated, nothingWritten)
  let denied = win32Cause(errAccessDenied, "Access is denied")
  proc openDst(c: Cause): WinddError =
    WinddError(op: opOpen, role: rDst, endpoint: "disk:2", cause: c)
  proc writeDst(c: Cause; at: int64 = 0): WinddError =
    WinddError(op: opWrite, role: rDst, endpoint: "disk:2", at: at, cause: c)
  proc hint(e: WinddError; device = true; elevated = true; nothingWritten = true): string =
    writeFailureHint(e, device, elevated, nothingWritten).get("")

  test "the write-open refused while elevated names the removable-storage policy":
    check hint(openDst(denied)) == removableWritePolicyHint
    check "Removable Disks: Deny write access" in removableWritePolicyHint
    check "Removable Storage Access" in removableWritePolicyHint

  test "the write-open refused while not elevated is the elevation hint's, not this one":
    check hint(openDst(denied), elevated = false) == ""

  test "the first write refused with access denied names Controlled Folder Access":
    check hint(writeDst(denied)) == controlledFolderAccessHint
    check "Controlled Folder Access" in controlledFolderAccessHint

  test "the first write is the one with nothing confirmed, wherever it lands":
    check hint(writeDst(denied, at = 1048576)) == controlledFolderAccessHint
    check hint(writeDst(denied, at = 0), nothingWritten = false) == ""

  test "a write-protected medium names its switch, elevated or not, at any write":
    let wp = win32Cause(errWriteProtect, "The media is write protected")
    check hint(writeDst(wp)) == writeProtectHint
    check hint(writeDst(wp), elevated = false) == writeProtectHint
    check hint(writeDst(wp), nothingWritten = false) == writeProtectHint
    check hint(openDst(wp)) == writeProtectHint
    check "write-protect switch" in writeProtectHint

  test "none applies to a file target":
    check hint(openDst(denied), device = false) == ""
    check hint(writeDst(denied), device = false) == ""
    check hint(writeDst(win32Cause(errWriteProtect)), device = false) == ""

  test "none applies to the source, a different code, or a different op":
    check hint(WinddError(op: opOpen, role: rSrc, cause: denied)) == ""
    check hint(WinddError(op: opRead, role: rSrc, cause: denied)) == ""
    check hint(openDst(win32Cause(errSharingViolation))) == ""
    check hint(writeDst(win32Cause(errIoDevice))) == ""
    check hint(WinddError(op: opFlush, role: rDst, cause: denied)) == ""
    check hint(WinddError(op: opLock, role: rDst, cause: denied)) == ""
    check hint(openDst(ntCause("NtCreateFile", STATUS_ACCESS_DENIED))) == ""
    check hint(openDst(ownCause("access denied"))) == ""

  test "the hint renders through the one rendering, after the code":
    var e = writeDst(denied)
    e.hint = hint(e)
    check $e == "writing target disk:2 at offset 0: Access is denied (error 5); " &
                controlledFolderAccessHint

suite "the lock schedule in help":
  test "the device paragraph states the attempts and seconds lockplan holds":
    check ("tried " & $maxAttempts & " times over about " & $(backoffTotalMs div 1000) & " s") in helpText

  test "no help text carries an RFC number the user cannot read":
    check "RFC-0002" notin helpText

  test "the exit text does not repeat the lock schedule as a literal":
    check "15 s" notin exitDoc[ecOpen]

suite "a multi-line hint (RFC-0009 B7)":
  test "the first line follows the code; each further line is its own line, indented two spaces":
    let e = WinddError(op: opOpen, role: rDst, endpoint: "disk:2",
                       cause: ownCause("needs administrator rights"),
                       hint: "elevation is turned off for this run\nrun: sudo windd if=a of=disk:2\nthen retry")
    check $e == "opening target disk:2: needs administrator rights; " &
                "elevation is turned off for this run\n" &
                "  run: sudo windd if=a of=disk:2\n" &
                "  then retry"

  test "no trailing newline, and a one-line hint renders as it always did":
    let one = WinddError(op: opOpen, role: rSrc, endpoint: "x",
                         cause: win32Cause(Win32Code(5), "Access is denied"), hint: elevationHint)
    check $one == "opening source x: Access is denied (error 5); run from an elevated prompt"
    let two = WinddError(op: opOpen, role: rSrc, endpoint: "x",
                         cause: ownCause("c"), hint: "a\nb")
    check not ($two).endsWith("\n")

  test "a denial opens the target with windd's own words and no code":
    let e = WinddError(op: opOpen, role: rDst, endpoint: "disk:2",
                       cause: ownCause("needs administrator rights"),
                       hint: "elevation is turned off for this run")
    check $e == "opening target disk:2: needs administrator rights; " &
                "elevation is turned off for this run"
