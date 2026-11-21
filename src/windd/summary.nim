## The GNU three-line summary, pure: an Outcome plus the block sizes and an
## injected elapsed time in, text out. The record math lives here.
##
## Follows coreutils src/dd.c print_stats and print_xfer_stats, and gnulib
## lib/human.c human_readable called with dd's human_opts
## (human_autoscale | human_round_to_nearest | human_space_before_unit |
## human_SI | human_B; the IEC form adds human_base_1024).

include "warnings.inc"
include "strict.inc"

import std/[options, times]
import errors, operands, outcome, stopkind

{.push raises: [], tags: [], noSideEffect.}

# Writes only `buf`. The compiler exempts every importc from the effect check, so
# the noSideEffect states the fact; the funcs below are checked on their own bodies.
proc snprintf(buf: cstring; n: csize_t; fmt: cstring): cint
  {.importc: "snprintf", header: "<stdio.h>", varargs, noSideEffect.}

func cFormat(fmt: string; v: float64): string =
  ## C printf of one double; the exact digits GNU would print.
  var buf = default(array[64, char])
  let n = snprintf(cast[cstring](addr buf[0]), csize_t(buf.len), fmt.cstring, v)
  result = newString(max(n, 0))
  for i in 0 ..< result.len: result[i] = buf[i]

const powerLetter = "\0KMGTPEZY"

func suffix(exponent: int; base1024: bool): string =
  ## human_SI | human_B | human_space_before_unit.
  result = " "
  if exponent > 0:
    result.add(if not base1024 and exponent == 1: 'k' else: powerLetter[exponent])
    if base1024: result.add 'i'
  result.add 'B'

func humanReadable(n, fromBlock, toBlock: uint64; base1024: bool): string =
  ## gnulib human_readable with dd's options.
  let base = if base1024: 1024'u64 else: 1000'u64
  let exponentMax = powerLetter.len - 2
  var amt, tenths, rounding = 0'u64
  var exact = false
  if toBlock <= fromBlock:
    if fromBlock mod toBlock == 0:
      let multiplier = fromBlock div toBlock
      amt = n * multiplier
      if amt div multiplier == n:
        exact = true
  elif fromBlock != 0 and toBlock mod fromBlock == 0:
    let divisor = toBlock div fromBlock
    let r10 = (n mod divisor) * 10
    let r2 = (r10 mod divisor) * 2
    amt = n div divisor
    tenths = r10 div divisor
    rounding = if r2 < divisor: (if r2 > 0: 1'u64 else: 0'u64)
               else: 2'u64 + (if divisor < r2: 1'u64 else: 0'u64)
    exact = true

  if exact:
    var exponent = 0
    var decimals = ""
    if base <= amt:
      while true:
        let r10 = (amt mod base) * 10 + tenths
        let r2 = (r10 mod base) * 2 + (rounding shr 1)
        amt = amt div base
        tenths = r10 div base
        rounding = if r2 < base: (if r2 + rounding != 0: 1'u64 else: 0'u64)
                   else: 2'u64 + (if base < r2 + rounding: 1'u64 else: 0'u64)
        inc exponent
        if not (base <= amt and exponent < exponentMax): break
      if amt < 10:
        if 2 < rounding + (tenths and 1):
          inc tenths
          rounding = 0
          if tenths == 10:
            inc amt
            tenths = 0
        if amt < 10:
          decimals = "." & $tenths
          tenths = 0
          rounding = 0
    let up = 5'u64 < tenths + (if 0 < rounding + (amt and 1): 1'u64 else: 0'u64)
    if up:
      inc amt
      if amt == base and exponent < exponentMax:
        inc exponent
        decimals = ".0"
        amt = 1
    return $amt & decimals & suffix(exponent, base1024)

  # Not exactly representable: floating point, as human.c does.
  let damt = float64(n) * (float64(fromBlock) / float64(toBlock))
  var e = 1.0
  var exponent = 0
  while true:
    e *= float64(base)
    inc exponent
    if not (e * float64(base) <= damt and exponent < exponentMax): break
  let scaled = damt / e
  var num = cFormat("%.1f", scaled)
  if 1 + 2 + (if base1024: 0 else: 1) < num.len:
    num = cFormat("%.0f", (scaled * 10) / 10)
  num & suffix(exponent, base1024)

func humanIec*(n: int64): string =
  ## The IEC form of the summary line ("64 MiB", "1.5 GiB", "512 B").
  humanReadable(uint64(max(n, 0)), 1, 1, true)

func abbreviationLacksPrefix(s: string): bool =
  s[s.len - 2] == ' '

func records(n: int64; bs: int): tuple[full, partial: int64] =
  if n <= 0 or bs <= 0: return
  (n div bs, int64(n mod bs > 0))

func transferLine*(bytes: int64; elapsed: Duration; progress = false): string =
  ## print_xfer_stats(0), or with `progress` print_xfer_stats(progress_time):
  ## whole seconds ("%.0f s") instead of "%g s"; the caller adds the framing.
  let w = uint64(max(bytes, 0))
  let si = humanReadable(w, 1, 1, false)
  let iec = humanReadable(w, 1, 1, true)
  let deltaNs = elapsed.inNanoseconds
  var deltaS = 0.0
  var rate: string
  if deltaNs > 0:
    deltaS = float64(deltaNs) / 1e9
    rate = humanReadable(w, 1_000_000_000'u64, uint64(deltaNs), false) & "/s"
  else:
    rate = "Infinity B/s"
  let secs = cFormat(if progress: "%.0f" else: "%g", deltaS) & " s"
  if abbreviationLacksPrefix(si):
    $w & (if w == 1: " byte" else: " bytes") & " copied, " & secs & ", " & rate
  elif abbreviationLacksPrefix(iec):
    $w & " bytes (" & si & ") copied, " & secs & ", " & rate
  else:
    $w & " bytes (" & si & ", " & iec & ") copied, " & secs & ", " & rate

func render*(o: Outcome; ibs, obs: int; elapsed: Duration; status: Option[Status]): string =
  ## print_stats: records in and out, then the transfer line. Records are
  ## counted as GNU would have by reading in ibs units and writing in obs
  ## units: full blocks plus at most one partial.
  if status == some(stNone): return ""
  let r = records(o.bytesIn, ibs)
  let w = records(o.bytesOut, obs)
  result = $r.full & "+" & $r.partial & " records in\n" &
           $w.full & "+" & $w.partial & " records out\n"
  if status != some(stNoxfer):
    result.add transferLine(o.bytesOut, elapsed) & "\n"

func plural(n: int; one, many: string): string =
  $n & " " & (if n == 1: one else: many)

func endingNotices*(o: Outcome; stop: StopKind; indeterminate: bool; src, dst: string): string =
  ## The notices of an ending at depth (RFC-0003 s18), each a stderr line with its
  ## newline, in order: a console close (it cancelled in-flight reads and
  ## writes; a Ctrl+C is not one, and a copy that ended whole needs none), the
  ## windows whose write was issued and not confirmed (`indeterminate`: the
  ## target is a device or a notrunc file, which no cut to the confirmed prefix
  ## cleans), and the errors drained after the ending was decided (the count and
  ## the first, named as `complain` names an error). `src` and `dst` are the
  ## spellings the user typed.
  result = ""
  if stop == skClose and o.ending.kind == ekStopped:
    result.add "windd: the console was closed; in-flight reads and writes were cancelled\n"
  if indeterminate and o.beyond > 0:
    result.add "windd: " & plural(o.beyond, "window", "windows") &
               " past the reported output may have been written to the target; " &
               (if o.beyond == 1: "its" else: "their") & " content is indeterminate\n"
  if o.later.len > 0:
    var first = o.later[0]
    if first.endpoint.len == 0: first.endpoint = (if first.role == rSrc: src else: dst)
    result.add "windd: " & plural(o.later.len, "more error", "more errors") &
               " arrived" &
               " after the copy's ending was decided; the first: " & $first & "\n"
