## s13: the pure progress fold. The clock is injected as an elapsed Duration;
## the expected line text follows coreutils dd.c print_xfer_stats(progress_time):
## "%.0f s" seconds, the same byte and rate fields as the summary line.

import std/[options, strutils, times, unittest]
import windd/progress

proc ms(n: int): Duration = initDuration(milliseconds = n)

const oneSec = "1048576 bytes (1.0 MB, 1.0 MiB) copied, 1 s, 1.0 MB/s"

suite "interval gating":
  test "no line before the first interval":
    var p = initProgress(ms(1000))
    check p.tick(1000, ms(0), 0) == ""
    check p.tick(2000, ms(999), 0) == ""

  test "one line once the interval has elapsed":
    var p = initProgress(ms(1000))
    check p.tick(1048576, ms(1000), 0) == oneSec & "\n"

  test "never two lines for one interval, however many samples":
    var p = initProgress(ms(1000))
    var n = 0
    for i in 0 .. 999:
      if p.tick(int64(i) * 1000, ms(1000 + i), 0).len > 0: inc n
    check n == 1          # samples at 1000..1999 ms all sit in one interval

  test "one line per elapsed interval":
    var p = initProgress(ms(1000))
    var n = 0
    for i in 0 .. 3499:   # a sample per ms over 3.5 s
      if p.tick(int64(i), ms(i), 0).len > 0: inc n
    check n == 3

  test "a stall does not queue a burst of catch-up lines":
    var p = initProgress(ms(1000))
    check p.tick(10, ms(5000), 0).len > 0
    check p.tick(20, ms(5001), 0) == ""
    check p.tick(30, ms(6000), 0).len > 0

  test "a 1 ms interval makes a copy observable":
    var p = initProgress(ms(1))
    check p.tick(1, ms(1), 0).len > 0
    check p.tick(2, ms(2), 0).len > 0

suite "interval override":
  test "a positive integer is milliseconds":
    check intervalMsFromText("250") == some(250'u32)
    check intervalOf(intervalMsFromText("250")) == ms(250)

  test "empty, zero, negative and non-numeric are no override, and the meter takes the default":
    for text in ["", "0", "-5", "abc", "99999999999999999999"]:
      check intervalMsFromText(text).isNone
    check intervalOf(none(uint32)) == ms(defaultProgressIntervalMs)
    check defaultProgressIntervalMs == 1000

  test "the largest integer clamps to the wire's width instead of overflowing":
    let o = intervalMsFromText("9223372036854775807")
    check o == some(high(uint32))
    let d = intervalOf(o)
    check d == initDuration(milliseconds = int64(high(uint32)))
    var p = initProgress(d)
    check p.tick(1, ms(1000), 0) == ""

  test "an interval at the clamp leaves the next-line arithmetic headroom at a century of elapsed time":
    var p = initProgress(intervalOf(some(high(uint32))))
    # a century of elapsed time: the next boundary is formed from it without
    # overflowing int64
    let line = p.tick(1, initDuration(days = 36500), 0)
    check line.len > 0

suite "redirected form":
  test "whole newline-terminated lines, no carriage return":
    var p = initProgress(ms(1000))
    let a = p.tick(1048576, ms(1000), 0)
    let b = p.tick(2097152, ms(2000), 0)
    check a.endsWith("\n") and b.endsWith("\n")
    check '\r' notin a and '\r' notin b
    check b == "2097152 bytes (2.1 MB, 2.0 MiB) copied, 2 s, 1.0 MB/s\n"

  test "seconds are whole, as GNU prints them while progressing":
    var p = initProgress(ms(1))
    check p.tick(1000, ms(1500), 0) == "1000 bytes (1.0 kB) copied, 2 s, 0.7 kB/s\n"

suite "console form":
  test "carriage return first, no newline":
    var p = initProgress(ms(1000))
    let l = p.tick(1048576, ms(1000), 80)
    check l == "\r" & oneSec

  test "clipped to one column short of width 40":
    var p = initProgress(ms(1000))
    let l = p.tick(1048576, ms(1000), 40)
    check l == "\r" & oneSec[0 ..< 39]
    check l.len - 1 < 40

  test "clipped at width 20":
    var p = initProgress(ms(1000))
    let l = p.tick(1048576, ms(1000), 20)
    check l == "\r" & oneSec[0 ..< 19]

  test "a shorter line is padded to erase a longer previous one":
    var p = initProgress(ms(1000))
    let a = p.tick(1048576, ms(1000), 80)
    let b = p.tick(1000, ms(2000), 80)
    check b.startsWith("\r1000 bytes (1.0 kB) copied, 2 s, 500 B/s")
    check b.len == a.len             # same visible extent as the line it replaces
    check b.endsWith(" ")

  test "padding follows the clipped length, not the full one":
    var p = initProgress(ms(1000))
    discard p.tick(1048576, ms(1000), 20)       # shown 19 columns
    let b = p.tick(1048576, ms(2000), 20)
    check b.len == 1 + 19

  test "finish ends an unfinished console line once":
    var p = initProgress(ms(1000))
    check p.finish() == ""
    discard p.tick(1048576, ms(1000), 80)
    check p.finish() == "\n"
    check p.finish() == ""

  test "finish after a redirected line adds nothing":
    var p = initProgress(ms(1000))
    discard p.tick(1048576, ms(1000), 0)
    check p.finish() == ""
