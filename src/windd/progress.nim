## status=progress, pure: a fold over (bytes, elapsed) samples with the clock
## injected as an elapsed Duration. Decides when a line is due and renders it.
##
## Follows coreutils src/dd.c: the copy loop prints print_xfer_stats
## (progress_time) when next_time <= now, then advances next_time by one
## interval. The line is the summary's transfer line (summary.transferLine) with
## whole seconds ("%.0f s").
##
## Differences from GNU, on purpose (RFC-0001 "Progress, errors, exit codes"):
##  - GNU redraws with '\r' on any stderr; windd does so only on a console and
##    prints whole '\n'-terminated lines on a redirected stream.
##  - GNU advances next_time by one interval, so after a stall it prints a
##    line per block until it catches up; windd skips to the first boundary
##    after the sample, so there is at most one line per interval.
##  - The console line is clipped to one column short of the console width, so
##    a full-width write never wraps and scrolls the redraw.

include "warnings.inc"
include "strict.inc"

import std/[options, strutils, times]
import summary

{.push raises: [], tags: [], noSideEffect.}

const defaultProgressIntervalMs* = 1000  ## the status=progress interval when nothing overrides it
const progressIntervalEnv* = "WINDD_PROGRESS_INTERVAL_MS"  ## overrides the status=progress interval

type Progress* {.requiresInit.} = object
  intervalNs: int64
  nextNs: int64         # elapsed at which the next line is due
  shown: int            # columns of the console line on screen (GNU progress_len)

func intervalMsFromText*(text: string): Option[uint32] =
  ## The WINDD_PROGRESS_INTERVAL_MS override as the run carries it: a positive
  ## integer is milliseconds, clamped to what the wire's uint32 holds (49 days,
  ## an interval that long never fires, which is what was asked for, and
  ## neither the Duration nor the next boundary in `due` can overflow); anything
  ## else is no override.
  var ms = 0'i64
  try: ms = parseBiggestInt(text)
  except ValueError: return none(uint32)
  if ms <= 0: return none(uint32)
  some(uint32(min(ms, int64(high(uint32)))))

func intervalOf*(ms: Option[uint32]): Duration =
  ## The meter's interval: the override, else one second.
  initDuration(milliseconds = if ms.isSome: int64(ms.get)
                              else: defaultProgressIntervalMs.int64)

func initProgress*(interval: Duration): Progress =
  let ns = max(interval.inNanoseconds, 1'i64)
  Progress(intervalNs: ns, nextNs: ns, shown: 0)

func due(p: var Progress; elapsed: Duration): bool =
  let now = elapsed.inNanoseconds
  if now < p.nextNs: return false
  p.nextNs = (now div p.intervalNs + 1) * p.intervalNs
  true

func tick*(p: var Progress; bytes: int64; elapsed: Duration; width: int): string =
  ## The text to write for this sample, or "" when no line is due. `width` is
  ## the console width in columns, or 0 for a redirected stream.
  if not p.due(elapsed): return ""
  let line = transferLine(bytes, elapsed, progress = true)
  if width <= 0: return line & "\n"
  let text = line[0 ..< min(line.len, max(width - 1, 0))]
  let pad = max(p.shown - text.len, 0)
  p.shown = text.len
  "\r" & text & repeat(' ', pad)

func finish*(p: var Progress): string =
  ## Ends a console line left unfinished, before the summary (GNU print_stats).
  result = ""
  if p.shown > 0:
    p.shown = 0
    return "\n"
