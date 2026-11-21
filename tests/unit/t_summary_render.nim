## s11: the pure GNU summary renderer. Every expected string below was worked
## out by hand from coreutils dd.c print_stats / print_xfer_stats and gnulib
## human.c (human_readable with human_autoscale | human_round_to_nearest |
## human_space_before_unit | human_SI | human_B), not read back from windd.

import std/[options, strutils, times, unittest]
import windd/[errors, operands, outcome, stopkind, summary]

proc outcome(n: int64): Outcome =
  Outcome(bytesIn: n, bytesOut: n)

proc lines(s: string): seq[string] =
  s.strip(leading = false, trailing = true, chars = {'\n'}).split('\n')

proc secs(s: int): Duration = initDuration(seconds = s)

suite "records":
  test "3*bs+17 bytes is 3+1 in and 3+1 out":
    let r = render(outcome(3 * 512 + 17), 512, 512, secs(2), none(Status))
    check r == "3+1 records in\n3+1 records out\n" &
               "1553 bytes (1.6 kB, 1.5 KiB) copied, 2 s, 776 B/s\n"

  test "ibs=512 obs=4096 over 9000 bytes: 17+1 in, 2+1 out":
    let r = render(outcome(9000), 512, 4096, secs(1), none(Status))
    check r == "17+1 records in\n2+1 records out\n" &
               "9000 bytes (9.0 kB, 8.8 KiB) copied, 1 s, 9.0 kB/s\n"

  test "an exact multiple has no partial record":
    let r = render(outcome(4096), 512, 4096, secs(1), none(Status))
    check r.lines[0] == "8+0 records in"
    check r.lines[1] == "1+0 records out"

  test "in and out use their own byte counts":
    let r = render(Outcome(bytesIn: 1024, bytesOut: 512), 512, 512, secs(1), none(Status))
    check r.lines[0] == "2+0 records in"
    check r.lines[1] == "1+0 records out"

  test "0 bytes and no elapsed time: 0+0 and Infinity B/s":
    let r = render(outcome(0), 512, 512, DurationZero, none(Status))
    check r == "0+0 records in\n0+0 records out\n" &
               "0 bytes copied, 0 s, Infinity B/s\n"

  test "0 bytes with elapsed time has a zero rate":
    check render(outcome(0), 512, 512, secs(1), none(Status)).lines[2] ==
          "0 bytes copied, 1 s, 0 B/s"

suite "byte counts around the 1000 and 1024 boundaries":
  proc third(n: int64): string =
    render(outcome(n), 512, 512, secs(1), none(Status)).lines[2]

  test "below 1000 only bytes, singular for 1":
    check third(1) == "1 byte copied, 1 s, 1 B/s"
    check third(999) == "999 bytes copied, 1 s, 999 B/s"

  test "1000 to 1023: SI prefix only, IEC lacks a prefix":
    check third(1000) == "1000 bytes (1.0 kB) copied, 1 s, 1.0 kB/s"
    check third(1023) == "1023 bytes (1.0 kB) copied, 1 s, 1.0 kB/s"

  test "1024 has both":
    check third(1024) == "1024 bytes (1.0 kB, 1.0 KiB) copied, 1 s, 1.0 kB/s"

  test "one mebibyte":
    check third(1048576) == "1048576 bytes (1.0 MB, 1.0 MiB) copied, 1 s, 1.0 MB/s"

  test "999999 rounds up into the next prefix in SI":
    check third(999999) == "999999 bytes (1.0 MB, 977 KiB) copied, 1 s, 1.0 MB/s"

  test "ten and above lose the decimal":
    check third(12345) == "12345 bytes (12 kB, 12 KiB) copied, 1 s, 12 kB/s"

suite "seconds and rate":
  test "fractional seconds print as %g":
    check render(outcome(3000), 512, 512, initDuration(milliseconds = 1500),
                 none(Status)).lines[2] == "3000 bytes (3.0 kB, 2.9 KiB) copied, 1.5 s, 2.0 kB/s"

  test "a rate that divides the clock exactly uses integer arithmetic":
    check render(outcome(100), 512, 512, initDuration(milliseconds = 500),
                 none(Status)).lines[2] == "100 bytes copied, 0.5 s, 200 B/s"

  test "a rate that rounds to even":
    check render(outcome(10), 512, 512, secs(3), none(Status)).lines[2] ==
          "10 bytes copied, 3 s, 3 B/s"

suite "status":
  test "noxfer omits the third line":
    let r = render(outcome(1553), 512, 512, secs(2), some(stNoxfer))
    check r == "3+1 records in\n3+1 records out\n"

  test "none renders nothing":
    check render(outcome(1553), 512, 512, secs(2), some(stNone)) == ""

  test "progress ends in the same summary as the default":
    check render(outcome(1553), 512, 512, secs(2), some(stProgress)) ==
          render(outcome(1553), 512, 512, secs(2), none(Status))

suite "endingNotices (RFC-0003 s18)":
  proc write87(at: int64; role = rDst): WinddError =
    WinddError(op: opWrite, role: role, at: at,
               cause: win32Cause(Win32Code(87), "The parameter is incorrect."))

  const pastTwo = "windd: 2 windows past the reported output may have been written to the target; " &
                  "their content is indeterminate\n"
  const pastOne = "windd: 1 window past the reported output may have been written to the target; " &
                  "its content is indeterminate\n"

  test "a clean ending says nothing":
    check endingNotices(Outcome(bytesIn: 8, bytesOut: 8), skNone, true, "a", "b") == ""

  test "windows past the output on an indeterminate target: counted, content indeterminate":
    let o = Outcome(bytesIn: 8, bytesOut: 4, beyond: 2, ending: failedEnd(write87(4)))
    check endingNotices(o, skNone, true, "a", "b") == pastTwo

  test "one window is singular":
    check endingNotices(Outcome(beyond: 1, ending: failedEnd(write87(0))), skNone, true, "a", "b") == pastOne

  test "a target that is cut to the confirmed prefix has no indeterminate windows":
    check endingNotices(Outcome(beyond: 3, ending: failedEnd(write87(0))), skNone, false, "a", "b") == ""

  test "a stopped copy with windows past the output says so too":
    check endingNotices(Outcome(beyond: 1, ending: stoppedEnd()), skInterrupt, true, "a", "b") == pastOne

  test "a console close: in-flight reads and writes were cancelled":
    check endingNotices(Outcome(ending: stoppedEnd()), skClose, true, "a", "b") ==
      "windd: the console was closed; in-flight reads and writes were cancelled\n"

  test "a Ctrl+C stop adds no close notice":
    check endingNotices(Outcome(ending: stoppedEnd()), skInterrupt, true, "a", "b") == ""

  test "a close that ended nothing early says nothing":
    check endingNotices(Outcome(ending: Ending(kind: ekEnded)), skClose, true, "a", "b") == ""

  test "drained errors: the count and the first, named by the side's spelling":
    let o = Outcome(ending: failedEnd(write87(4)), later: @[write87(8), write87(12)])
    let t = endingNotices(o, skNone, false, "src.bin", "dst.bin")
    check t.startsWith("windd: 2 more errors arrived after the copy's ending was decided; the first: " &
                       "writing target dst.bin")
    check t.endsWith("\n")
    check "offset 8" in t

  test "one drained error is singular":
    let o = Outcome(ending: failedEnd(write87(4)), later: @[write87(8)])
    check endingNotices(o, skNone, false, "s", "d").startsWith(
      "windd: 1 more error arrived after the copy's ending was decided; the first: ")

  test "order: close, windows, drained":
    let o = Outcome(beyond: 1, ending: stoppedEnd(), later: @[write87(8)])
    let t = endingNotices(o, skClose, true, "a", "b")
    check t.find("console was closed") < t.find("past the reported output")
    check t.find("past the reported output") < t.find("more error")
