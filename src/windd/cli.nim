## The only module that prints: argv in, messages out, an exit code back to
## the entry point.
##
## The argv here is the interim surface of RFC-0001 s3 and s5: if=, of=,
## --transfer-size=, skip=, seek=, count=, iflag=, oflag=seek_bytes and
## conv=notrunc, with a fixed bs of 512. s10 replaces the parse.

import std/[options, strutils]
import engine, endpoint, memendpoint, plan, probe, spelling, trace, win32device, win32file

const
  usage = "usage: windd if=<file> of=<file> [skip=N] [seek=N] [count=N] " &
          "[iflag=skip_bytes,count_bytes] [oflag=seek_bytes] [conv=notrunc] " &
          "[--transfer-size=<n>[K|M|G]]"
  maxTransferSize = 1'i64 shl 40

type Args = object
  src, dst: string
  haveSrc, haveDst: bool
  transferSize: int
  skip, seek: int64             # in blocks, or bytes under the matching flag
  count: Option[int64]          # likewise
  skipBytes, countBytes, seekBytes, notrunc: bool

const block512 = 512'i64     # the fixed bs of this interim parse (bs= arrives in s10)

proc parseCount(s: string): Option[int64] =
  ## A plain non-negative integer: digits only, no suffix, no sign.
  if s.len == 0 or s.len > 15 or not s.allCharsInSet(Digits):
    return none(int64)
  some(parseBiggestInt(s))

proc parseFlags(s: string; allowed: openArray[string]): Option[seq[string]] =
  ## A comma list drawn only from `allowed`.
  var found: seq[string]
  for f in s.split(','):
    if f notin allowed: return none(seq[string])
    found.add f
  some(found)

proc parseSize(s: string): Option[int] =
  ## A positive integer with an optional binary K, M or G suffix.
  var digits = s
  var mult = 1'i64
  if s.len > 0 and s[^1] in {'K', 'k', 'M', 'm', 'G', 'g'}:
    mult = case s[^1].toUpperAscii
      of 'K': 1'i64 shl 10
      of 'M': 1'i64 shl 20
      else: 1'i64 shl 30
    digits = s[0 ..< s.len - 1]
  if digits.len == 0 or digits.len > 12 or not digits.allCharsInSet(Digits):
    return none(int)
  let n = parseBiggestInt(digits) * mult
  if n <= 0 or n > maxTransferSize:
    return none(int)
  some(int(n))

proc parseArgs(args: seq[string]): Option[Args] =
  var a: Args
  for arg in args:
    if arg.startsWith("if="):
      a.src = arg[3 .. ^1]
      a.haveSrc = a.src.len > 0
    elif arg.startsWith("of="):
      a.dst = arg[3 .. ^1]
      a.haveDst = a.dst.len > 0
    elif arg.startsWith("--transfer-size="):
      let n = parseSize(arg["--transfer-size=".len .. ^1])
      if n.isNone: return none(Args)
      a.transferSize = n.get
    elif arg.startsWith("skip="):
      let n = parseCount(arg[5 .. ^1])
      if n.isNone: return none(Args)
      a.skip = n.get
    elif arg.startsWith("seek="):
      let n = parseCount(arg[5 .. ^1])
      if n.isNone: return none(Args)
      a.seek = n.get
    elif arg.startsWith("count="):
      let n = parseCount(arg[6 .. ^1])
      if n.isNone: return none(Args)
      a.count = n
    elif arg.startsWith("iflag="):
      let f = parseFlags(arg[6 .. ^1], ["skip_bytes", "count_bytes"])
      if f.isNone: return none(Args)
      a.skipBytes = "skip_bytes" in f.get
      a.countBytes = "count_bytes" in f.get
    elif arg.startsWith("oflag="):
      let f = parseFlags(arg[6 .. ^1], ["seek_bytes"])
      if f.isNone: return none(Args)
      a.seekBytes = true
    elif arg == "conv=notrunc":
      a.notrunc = true
    else:
      return none(Args)
  if not (a.haveSrc and a.haveDst): return none(Args)
  some(a)

proc fail(msg: string): int =
  stderr.writeLine "windd: " & msg
  stderr.flushFile
  result = 1

proc runCli*(args: seq[string]): int =
  let parsed = parseArgs(args)
  if parsed.isNone:
    stderr.writeLine usage
    return 1
  let a = parsed.get
  let ss = classify(a.src)
  if ss.isErr: return fail(ss.error.msg)
  let ds = classify(a.dst)
  if ds.isErr: return fail(ds.error.msg)
  if ds.get.hint != hkPath:
    # disk:N and vol:X are devices by their spelling. Still probe the object,
    # with zero access, so the trace records what the target really is; a
    # failed probe changes nothing, the refusal stands.
    let early = probe(ds.get.path, rDst)
    if early.isOk: trace(probeLine(rDst, early.get))
    return fail("device targets are not supported (planned: RFC-0002, safe device writes): " &
                a.dst)

  # Classify what each path opens as, before anything is opened for I/O.
  let sp = probe(ss.get.path, rSrc)
  if sp.isErr:
    stderr.writeLine "windd: " & $sp.error
    return 2
  trace(probeLine(rSrc, sp.get))
  case sp.get.kind
  of okFile, okAbsent: discard    # an absent source fails to open, exit 2
  of okStorageDevice: discard     # opened below as a read-only device
  of okNull:
    return fail("nul is not a source: " & a.src)
  of okDirectory:
    return fail("source is a directory: " & a.src)
  of okPipe, okCharDevice:
    return fail("pipes and character devices are not supported " &
                "(planned: RFC-0006, streams): " & a.src)

  let dp = probe(ds.get.path, rDst)
  if dp.isErr:
    stderr.writeLine "windd: " & $dp.error
    return 2
  trace(probeLine(rDst, dp.get))
  case dp.get.kind
  of okFile, okAbsent, okNull: discard
  of okStorageDevice:
    return fail("device targets are not supported (planned: RFC-0002, safe device writes): " &
                a.dst)
  of okPipe, okCharDevice:
    return fail("pipes and character devices are not supported " &
                "(planned: RFC-0006, streams): " & a.dst)
  of okDirectory:
    return fail("target is a directory: " & a.dst)

  var src: Endpoint
  var srcOpen: string
  if sp.get.kind == okStorageDevice:
    let hint = case ss.get.hint
      of hkDisk: dkDisk
      of hkVolume: dkVolume
      of hkPath: dkUnknown
    let d = openDevice(ss.get.path, a.src, hint, sp.get.deviceType)
    if d.isErr:
      stderr.writeLine "windd: " & $d.error
      return 2
    src = d.get
    srcOpen = openLine(rSrc, a.src, kindName(d.get.kind), d.get.geo.unit,
                       d.get.geo.maxTransfer, d.get.mode, d.get.attrs)
  else:
    let f = openFile(ss.get.path, a.src, rSrc)
    if f.isErr:
      stderr.writeLine "windd: " & $f.error
      return 2
    src = f.get
    srcOpen = openLine(rSrc, a.src, "file", f.get.geo.unit, f.get.geo.maxTransfer,
                       f.get.mode, f.get.attrs)
  var dst: Endpoint
  var dstOpen: string
  if dp.get.kind == okNull:
    # nul has no length and no sectors; take the source's unit, at least 512.
    dst = newNullEndpoint(max(src.geo.unit, 512))
    dstOpen = openLine(rDst, a.dst, "null", dst.geo.unit, dst.geo.maxTransfer, 0, 0)
  else:
    let f = openFile(ds.get.path, a.dst, rDst, dp.get.id)
    if f.isErr:
      if f.error.msg == targetChangedMsg:
        return fail(targetChangedMsg & ": " & a.dst)
      stderr.writeLine "windd: " & $f.error
      return 2
    dst = f.get
    dstOpen = openLine(rDst, a.dst, "file", f.get.geo.unit, f.get.geo.maxTransfer,
                       f.get.mode, f.get.attrs)

  let req = PlanRequest(
    srcOff: a.skip * (if a.skipBytes: 1'i64 else: block512),
    dstOff: a.seek * (if a.seekBytes: 1'i64 else: block512),
    count: if a.count.isSome: some(a.count.get * (if a.countBytes: 1'i64 else: block512))
           else: none(int64),
    notrunc: a.notrunc, transferSize: a.transferSize)
  let p = plan(req, src.geo, dst.geo)
  if p.isErr:
    return fail(p.error.msg)

  trace(srcOpen)
  trace(dstOpen)
  trace(xferLine(p.get.transfer))

  let outcome = copy(p.get, src, dst, nil)
  if outcome.error.isSome:
    stderr.writeLine "windd: " & $outcome.error.get
    return 3
  0
