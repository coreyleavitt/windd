## The trace vectors (RFC-0007 s0c): e2e copy runs of the exe with WINDD_TRACE
## set, and the decoding that compares a transcript to a committed one.
##
## A transcript is the trace file of one run, one line per event. It depends on
## the machine in a few fields only, and those are masked: `endpoint` (a temp
## path), `id` (where the identity came from, which depends on the filesystem),
## `mode` and `attrs` (raw kernel DWORDs of the handle), `place` (the volume device
## the source lives on) and `ns` (the done line's timing). Everything else is
## compared exactly, key order included. A committed transcript holds `*` for a
## masked value; `masked` gives a live line the same form, so the two compare as
## decoded fields and never as raw text.

import std/[os, sequtils, strutils]
import scratch, spawn, trace_parse

type TraceVector* = object
  name*: string
  srcSize*: int
  dstSize*: int             ## -1: no target file exists before the run
  toNul*: bool              ## the target is `nul`, not a file
  args*: seq[string]

const
  maskedKeys* = ["endpoint", "id", "mode", "attrs", "place", "ns"]
  K = 1024

proc vectors*(): seq[TraceVector] =
  @[TraceVector(name: "copy-aligned", srcSize: 256 * K, dstSize: -1),
    TraceVector(name: "copy-ring-wrap", srcSize: 20 * 4 * K, dstSize: -1,
                args: @["--transfer-size=4K"]),  # 20 windows: more than the default 17 slots
    TraceVector(name: "copy-fsync", srcSize: 256 * K, dstSize: -1, args: @["conv=fsync"]),
    TraceVector(name: "copy-transfer-size", srcSize: 256 * K, dstSize: -1,
                args: @["--transfer-size=64K"]),
    TraceVector(name: "copy-unaligned-size", srcSize: 3 * 512 + 17, dstSize: -1),
    TraceVector(name: "copy-skip-seek-count", srcSize: 256 * K, dstSize: 4 * K,
                args: @["skip=3", "iflag=skip_bytes", "seek=1", "count=5"]),
    TraceVector(name: "copy-notrunc-existing", srcSize: 64 * K, dstSize: 128 * K,
                args: @["conv=notrunc"]),
    TraceVector(name: "copy-truncate-existing", srcSize: 64 * K, dstSize: 128 * K),
    TraceVector(name: "copy-count-zero", srcSize: 64 * K, dstSize: -1, args: @["count=0"]),
    TraceVector(name: "copy-empty-source", srcSize: 0, dstSize: -1),
    TraceVector(name: "copy-to-nul", srcSize: 256 * K, dstSize: -1, toNul: true),
    TraceVector(name: "copy-to-nul-fsync", srcSize: 256 * K, dstSize: -1, toNul: true,
                args: @["conv=fsync"])]

proc keysOf(line: string): seq[string] =
  ## The words of a line in order: the event name, then each key.
  let r = parseTraceLine(line)
  @[r.event] & r.keys

proc masked*(line: string): string =
  ## `line` with the value of every machine-dependent field replaced by `*`.
  ## The awake line (RFC-0003 s26) is masked whole: whether the machine grants a
  ## power request (a container does not) is not the copy's; t_copy_awake reads it.
  if line.startsWith("awake "): return "awake *"
  var parts: seq[string]
  for i, key in keysOf(line):
    if i == 0: parts.add key
    elif key in maskedKeys: parts.add key & "=*"
    else: parts.add key & "=" & field(line, key)
  parts.join(" ")

proc differences*(want, got: seq[string]): seq[string] =
  ## Field-level differences between two transcripts, empty when they agree.
  ## Both sides are masked, so a golden and a live run compare alike.
  if want.len != got.len:
    result.add "line count: want " & $want.len & ", got " & $got.len
  for i in 0 ..< min(want.len, got.len):
    let w = masked(want[i])
    let g = masked(got[i])
    if w != g: result.add "line " & $(i + 1) & ":\n  want " & w & "\n  got  " & g

proc fill(path: string; n: int) =
  var s = newString(n)
  for i in 0 ..< n: s[i] = char(((uint64(i) + 1) * 2654435761'u64 shr 7) and 0xFF)
  writeFile(path, s)

proc runVector*(exe: string; v: TraceVector): ChildRun =
  ## The vector's run, with `trace` filled and the exit code checked by the
  ## caller.
  let src = scratchPath("s0c", "src.bin")
  let dst = if v.toNul: "nul" else: scratchPath("s0c", "dst.bin")
  let traceFile = scratchPath("s0c", "trace.txt")
  fill(src, v.srcSize)
  if v.dstSize >= 0: fill(dst, v.dstSize)
  result = runWindd(exe, @["if=" & src, "of=" & dst] & v.args,
                    env = {"WINDD_TRACE": traceFile}, merge = true)
  result.trace = readTrace(traceFile)
  removeFile(src)
  if not v.toNul: removeFile(dst)

proc traceGoldenDir*(): string = currentSourcePath().parentDir.parentDir / "golden" / "trace"
