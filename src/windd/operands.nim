## The operand grammar (RFC-0001 "Operand grammar"): argv in, a typed
## Operands value or a usage error out. Pure: no I/O, no printing.
##
## Number parsing follows GNU coreutils `parse_integer` (src/dd.c) over
## `xstrtoumax` (gnulib lib/xstrtol.c) with the valid suffixes
## "bcEGkKMPQRTwYZ0": `c`=1, `w`=2, `b`=512, `K`/`k`=1024, `M`, `G`, `T`, `P`,
## `E` (and `Y Z Q R`) by 1024, any of those with a trailing `B` by 1000 and
## with `iB` by 1024, `x` as a product operator, and a bare trailing `B` after
## a suffix-less or already-suffixed number that is accepted and ignored.
## The letters are case-sensitive exactly as there: `m`, `g` and `t` are not
## suffixes.

include "warnings.inc"
include "strict.inc"

import std/[options, strutils]
import vendor/results
import plan, probetypes

{.push raises: [], tags: [].}

type
  SizeError* = enum seInvalid, seOverflow

  IFlag* = enum ifSkipBytes, ifCountBytes, ifDirect, ifFullblock, ifNocache
  OFlag* = enum ofSeekBytes, ofSync, ofDsync, ofDirect, ofNocache
  Conv* = enum cvNotrunc, cvExcl, cvNocreat, cvFsync, cvFdatasync
  Status* = enum stDefault, stProgress, stNoxfer, stNone
  Action* = enum aCopy, aHelp, aVersion, aList

  Operands* = object
    action*: Action
    src*, dst*: string
    ibs*, obs*: int64              # bytes; bs= sets both
    skip*, seek*: int64            # ibs / obs units, or bytes under the _bytes flag
    count*: Option[int64]          # likewise
    iflag*: set[IFlag]
    oflag*: set[OFlag]
    conv*: set[Conv]
    status*: Status
    transferSize*: Option[int64]   # --transfer-size, bytes

  UsageError* = object
    msg*: string                   # empty: print only the synopsis
    showUsage*: bool               # false for a refusal, which is its own full answer

const
  usageSynopsis* =
    "usage: windd if=<source> of=<target> [bs=N] [ibs=N] [obs=N] [count=N] [skip=N]\n" &
    "             [seek=N] [iflag=FLAGS] [oflag=FLAGS] [conv=CONVS] [status=LEVEL]\n" &
    "             [--transfer-size=N]\n" &
    "       windd list\n" &
    "       windd --help | --version"
  defaultBlock = 512'i64
  maxTransferSize* = 1'i64 shl 40
  maxByteOffset = 1'i64 shl 62     # keeps plan arithmetic clear of int64 overflow

# ---- GNU numbers ----------------------------------------------------------

const validSuffixes = {'b', 'c', 'E', 'G', 'k', 'K', 'M', 'P', 'Q', 'R', 'T', 'w',
                       'Y', 'Z', '0'}

type
  TermStatus = enum tsOk, tsInvalid, tsBadSuffix
  Term = object
    n: uint64
    over: bool        # the number or its scaling overflowed uint64
    status: TermStatus
    pos: int          # tsBadSuffix: index of the offending character; else the end

proc mulOver(a, b: uint64; over: var bool): uint64 =
  if a != 0 and b > high(uint64) div a:
    over = true
    high(uint64)
  else:
    a * b

proc parseTerm(s: string; start: int): Term =
  ## `xstrtoumax (str, &suffix, 10, &n, "bcEGkKMPQRTwYZ0")` for one term.
  var i = start
  while i < s.len and s[i] in {' ', '\t', '\n', '\v', '\f', '\r'}: inc i
  if i < s.len and s[i] == '-':
    return Term(status: tsInvalid)
  var j = i
  if j < s.len and s[j] == '+': inc j
  let digits = j
  var t = Term(status: tsOk)
  while j < s.len and s[j] in Digits:
    let d = uint64(ord(s[j]) - ord('0'))
    if t.over or t.n > (high(uint64) - d) div 10:
      t.over = true
      t.n = high(uint64)
    else:
      t.n = t.n * 10 + d
    inc j
  if j == digits:
    # No digits: a valid suffix letter first means "1 of that".
    if start >= s.len or s[start] notin validSuffixes:
      return Term(status: tsInvalid)
    t.n = 1
    j = start
  t.pos = j
  if j >= s.len: return t

  let c = s[j]
  if c notin validSuffixes:
    t.status = tsBadSuffix
    return t
  var base = 1024'u64
  var width = 1
  if c in {'E', 'G', 'k', 'K', 'M', 'P', 'Q', 'R', 'T', 'Y', 'Z'}:
    if j + 1 < s.len:
      if s[j + 1] == 'i' and j + 2 < s.len and s[j + 2] == 'B':
        width = 3
      elif s[j + 1] in {'B', 'D'}:
        base = 1000
        width = 2
  var power = 0
  var factor = 1'u64
  case c
  of 'b': factor = 512
  of 'c': factor = 1
  of 'w': factor = 2
  of 'k', 'K': power = 1
  of 'M': power = 2
  of 'G': power = 3
  of 'T': power = 4
  of 'P': power = 5
  of 'E': power = 6
  of 'Z': power = 7
  of 'Y': power = 8
  of 'R': power = 9
  of 'Q': power = 10
  else:
    t.status = tsBadSuffix      # '0' alone is not a multiplier
    return t
  for _ in 0 ..< power: factor = mulOver(factor, base, t.over)
  t.n = mulOver(t.n, factor, t.over)
  t.pos = j + width
  if t.pos < s.len: t.status = tsBadSuffix
  t

func parseGnuSize*(str: string): Result[int64, SizeError] =
  ## GNU `parse_integer`: terms joined by `x`, each a number with an optional
  ## suffix. A zero term makes the product zero even if another term overflows.
  var product = 1'i64
  var overflow = false
  var start = 0
  while true:
    var t = parseTerm(str, start)
    if t.status == tsBadSuffix and t.pos > start and str[t.pos] == 'B' and
       str[t.pos - 1] != 'B':
      inc t.pos
      if t.pos >= str.len: t.status = tsOk
    let multiply = t.status == tsBadSuffix and str[t.pos] == 'x'
    if multiply: t.status = tsOk
    let tooBig = t.over or t.n > uint64(high(int64))
    if t.status != tsOk:
      if not tooBig: return err(seInvalid)
      overflow = true
    if t.n == 0:
      product = 0
    elif product != 0:
      if tooBig or overflow:
        overflow = true
      elif t.n > uint64(high(int64) div product):
        overflow = true
      else:
        product *= int64(t.n)
    if not multiply: break
    start = t.pos + 1
  if product == 0: return ok(0'i64)
  if overflow: return err(seOverflow)
  ok(product)

# ---- refusals -------------------------------------------------------------

type Owner = object
  rfc, topic: string     # empty rfc: out of scope

const
  noerror = Owner(rfc: "0005", topic: "rescue reads")
  streams = Owner(rfc: "0006", topic: "streams and images")
  outOfScope = Owner()
  convRefusals = [
    ("noerror", noerror), ("sync", noerror), ("sparse", streams),
    ("ascii", outOfScope), ("ebcdic", outOfScope), ("ibm", outOfScope),
    ("block", outOfScope), ("unblock", outOfScope), ("lcase", outOfScope),
    ("ucase", outOfScope), ("swab", outOfScope)]
  oflagRefusals = [("append", outOfScope)]

proc refusalFor(operand, value: string; table: openArray[(string, Owner)]): Option[string] =
  result = none(string)
  for (name, owner) in table:
    if value == name:
      let spelled = operand & "=" & value
      return some(
        if owner.rfc.len == 0: spelled & " is out of scope for windd"
        else: spelled & " is not supported yet (planned: RFC-" & owner.rfc & ", " &
              owner.topic & ")")

proc usageErr(msg: string): UsageError = UsageError(msg: msg, showUsage: true)
proc refusalErr(msg: string): UsageError = UsageError(msg: msg, showUsage: false)

# ---- parse ----------------------------------------------------------------

proc parseNumber(operand, value: string; minimum: int64): Result[int64, UsageError] =
  let n = parseGnuSize(value)
  if n.isErr:
    return err(usageErr(
      (if n.error == seOverflow: "number too large: " else: "invalid number: ") &
      operand & "=" & value))
  if n.get < minimum:
    return err(usageErr("invalid number: " & operand & "=" & value &
                        " (must be at least " & $minimum & ")"))
  ok(n.get)

func parse*(args: openArray[string]): Result[Operands, UsageError] =
  if args.len == 0:
    return err(usageErr(""))

  if args[0] == "list":
    # A command, not an operand: only as the first argument, and alone.
    if args.len > 1:
      return err(usageErr("list takes no arguments"))
    return ok(Operands(action: aList))

  var o = Operands(action: aCopy)
  var bs, ibs, obs = none(int64)
  var haveSrc, haveDst = false
  var skipB, seekB, countB = false

  for arg in args:
    case arg
    of "--help": return ok(Operands(action: aHelp))
    of "--version": return ok(Operands(action: aVersion))
    else: discard

    if arg.startsWith("--transfer-size="):
      let v = arg["--transfer-size=".len .. ^1]
      let n = parseNumber("--transfer-size", v, 1)
      if n.isErr: return err(n.error)
      if n.get > maxTransferSize:
        return err(usageErr("number too large: --transfer-size=" & v))
      o.transferSize = some(n.get)
      continue
    if arg.startsWith("--"):
      return err(usageErr("unrecognized option '" & arg & "'"))

    let eq = arg.find('=')
    if eq < 0:
      return err(usageErr("unrecognized operand '" & arg & "'"))
    let name = arg[0 ..< eq]
    let val = arg[eq + 1 .. ^1]

    case name
    of "if":
      if val.len == 0: return err(usageErr("if= needs a value"))
      o.src = val
      haveSrc = true
    of "of":
      if val.len == 0: return err(usageErr("of= needs a value"))
      o.dst = val
      haveDst = true
    of "bs", "ibs", "obs":
      let n = parseNumber(name, val, 1)
      if n.isErr: return err(n.error)
      case name
      of "bs": bs = some(n.get)
      of "ibs": ibs = some(n.get)
      else: obs = some(n.get)
    of "skip", "seek", "count":
      let n = parseNumber(name, val, 0)
      if n.isErr: return err(n.error)
      # GNU: a value containing 'B' (as in 1kB, 4MiB) counts bytes, not records.
      let bytes = 'B' in val
      case name
      of "skip": (o.skip = n.get; skipB = bytes)
      of "seek": (o.seek = n.get; seekB = bytes)
      else: (o.count = some(n.get); countB = bytes)
    of "iflag":
      for f in val.split(','):
        case f
        of "skip_bytes": o.iflag.incl ifSkipBytes
        of "count_bytes": o.iflag.incl ifCountBytes
        of "direct": o.iflag.incl ifDirect
        of "fullblock": o.iflag.incl ifFullblock
        of "nocache": o.iflag.incl ifNocache
        else: return err(usageErr("invalid input flag: " & f))
    of "oflag":
      for f in val.split(','):
        let r = refusalFor("oflag", f, oflagRefusals)
        if r.isSome: return err(refusalErr(r.get))
        case f
        of "seek_bytes": o.oflag.incl ofSeekBytes
        of "sync": o.oflag.incl ofSync
        of "dsync": o.oflag.incl ofDsync
        of "direct": o.oflag.incl ofDirect
        of "nocache": o.oflag.incl ofNocache
        else: return err(usageErr("invalid output flag: " & f))
    of "conv":
      for f in val.split(','):
        let r = refusalFor("conv", f, convRefusals)
        if r.isSome: return err(refusalErr(r.get))
        case f
        of "notrunc": o.conv.incl cvNotrunc
        of "excl": o.conv.incl cvExcl
        of "nocreat": o.conv.incl cvNocreat
        of "fsync": o.conv.incl cvFsync
        of "fdatasync": o.conv.incl cvFdatasync
        else: return err(usageErr("invalid conversion: " & f))
    of "status":
      for f in val.split(','):
        case f
        of "progress": o.status = stProgress
        of "noxfer": o.status = stNoxfer
        of "none": o.status = stNone
        else: return err(usageErr("invalid status level: " & f))
    else:
      return err(usageErr("unrecognized operand '" & arg & "'"))

  if not haveSrc:
    return err(usageErr("missing if= (reading standard input is planned: " &
                        "RFC-0006, streams and images)"))
  if not haveDst:
    return err(usageErr("missing of= (writing standard output is planned: " &
                        "RFC-0006, streams and images)"))
  if cvExcl in o.conv and cvNocreat in o.conv:
    return err(usageErr("conv=excl and conv=nocreat cannot be combined"))
  if ifDirect in o.iflag and ifNocache in o.iflag or
     ofDirect in o.oflag and ofNocache in o.oflag:
    return err(usageErr("direct and nocache cannot be combined"))

  # bs overrides ibs and obs, wherever it appears.
  o.ibs = bs.get(ibs.get(defaultBlock))
  o.obs = bs.get(obs.get(defaultBlock))
  if skipB: o.iflag.incl ifSkipBytes
  if countB: o.iflag.incl ifCountBytes
  if seekB: o.oflag.incl ofSeekBytes
  ok(o)

# ---- mapping --------------------------------------------------------------

proc mulBytes(operand: string; n, unit: int64): Result[int64, UsageError] =
  if n != 0 and n > maxByteOffset div unit:
    return err(usageErr(operand & " is too large: it overflows a byte offset"))
  ok(n * unit)

type CopyPolicy* = object
  ## What the operands ask of the endpoints, apart from the plan.
  disposition*: TargetDisposition
  writeThrough*, flush*: bool
  srcDirect*, dstDirect*: bool   ## iflag=direct / oflag=direct: no buffered fallback

proc policy*(o: Operands): CopyPolicy =
  # The parse has refused conv=excl with conv=nocreat, so the order here decides nothing.
  CopyPolicy(disposition: if cvExcl in o.conv: tdCreateNew
                          elif cvNocreat in o.conv: tdExisting
                          else: tdAlways,
             writeThrough: o.oflag * {ofSync, ofDsync} != {},
             flush: o.conv * {cvFsync, cvFdatasync} != {},
             srcDirect: ifDirect in o.iflag, dstDirect: ofDirect in o.oflag)

proc toPlanRequest*(o: Operands): Result[PlanRequest, UsageError] =
  ## Applies ibs/obs units and the _bytes flags, with overflow checking, and
  ## picks the transfer size: --transfer-size, else max(ibs, obs, 1 MiB).
  let srcUnit = if ifSkipBytes in o.iflag: 1'i64 else: o.ibs
  let dstUnit = if ofSeekBytes in o.oflag: 1'i64 else: o.obs
  let cntUnit = if ifCountBytes in o.iflag: 1'i64 else: o.ibs
  let so = mulBytes("skip", o.skip, srcUnit)
  if so.isErr: return err(so.error)
  let dof = mulBytes("seek", o.seek, dstUnit)
  if dof.isErr: return err(dof.error)
  var count = none(int64)
  if o.count.isSome:
    # A count past any possible source is just "everything"; clamp, do not fail.
    let c = mulBytes("count", o.count.get, cntUnit)
    count = some(if c.isOk: min(c.get, maxByteOffset) else: maxByteOffset)
  let ts = if o.transferSize.isSome: o.transferSize.get
           else: min(max(max(o.ibs, o.obs), 1'i64 shl 20), maxTransferSize)
  ok(PlanRequest(srcOff: so.get, dstOff: dof.get, count: count,
                 notrunc: cvNotrunc in o.conv, transferSize: int(ts)))
