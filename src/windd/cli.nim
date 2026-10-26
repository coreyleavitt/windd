## The only module that prints: argv in, messages out, an exit code back to
## the entry point.
##
## The argv here is the interim surface of RFC-0001 s3: if=, of= and
## --transfer-size=. s10 replaces the parse; s6 replaces the spelling guard.

import std/[options, strutils]
import engine, endpoint, plan, trace, win32file

const
  usage = "usage: windd if=<file> of=<file> [--transfer-size=<n>[K|M|G]]"
  maxTransferSize = 1'i64 shl 40

type Args = object
  src, dst: string
  haveSrc, haveDst: bool
  transferSize: int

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
    else:
      return none(Args)
  if not (a.haveSrc and a.haveDst): return none(Args)
  some(a)

proc isDeviceSpelling(target: string): bool =
  ## Interim interlock (replaced by the object probe in s6): refuse any
  ## spelling that names a device, before anything is opened.
  let t = target.replace('/', '\\').toLowerAscii
  t.startsWith("\\\\.\\") or t.startsWith("\\\\?\\") or
    t.startsWith("disk:") or t.startsWith("vol:") or
    (t.len == 2 and t[0] in {'a' .. 'z'} and t[1] == ':')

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
  if isDeviceSpelling(a.dst):
    return fail("device targets are not supported (planned: RFC-0002, safe device writes): " &
                a.dst)

  let src = openFile(a.src, rSrc)
  if src.isErr:
    stderr.writeLine "windd: " & $src.error
    return 2
  let dst = openFile(a.dst, rDst)
  if dst.isErr:
    stderr.writeLine "windd: " & $dst.error
    return 2

  let p = plan(PlanRequest(transferSize: a.transferSize), src.get.geo, dst.get.geo)
  if p.isErr:
    return fail(p.error.msg)

  for f in [src.get, dst.get]:
    trace(openLine(f.role, f.spelling, f.geo.unit, f.mode, f.attrs))
  trace(xferLine(p.get.transfer))

  let outcome = copy(p.get, src.get, dst.get, nil)
  if outcome.error.isSome:
    stderr.writeLine "windd: " & $outcome.error.get
    return 3
  0
