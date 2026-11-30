## The relaunch wire: what the unelevated parent tells the elevated child it
## starts with ShellExecuteExW `runas`, and the one parse of a command line
## into a user run or a relaunched run. Pure: the Win32 calls that read the
## parent's facts and act on the child's are other modules'.
##
## The line the child receives is
##
##   "<exe>" --elevated=<fields> "<cwd>" "<trace path>" <the user's tail>
##
## The grammar of <fields> is nine dot-separated tokens, ASCII only, so the
## argument holds no space, quote, backslash or non-ASCII text and needs no
## quoting for CommandLineToArgvW:
##
##   1.<pid>.<created>.<stdin>.<stdout>.<stderr>.<stop>.<interval>.<sid>
##
## `1` is the wire version. <pid>, <created> (the parent's FILETIME) and
## <interval> are canonical decimal (no sign, no leading zero); <interval> and
## <sid> are `-` when absent (a SID string begins with `S`, so `-` is never
## one). A stream and the stop are `c` (the console), `a` (absent) or `h<hex>`
## (a handle value in the parent, canonical lowercase hex). Only the two paths
## are free text: they follow as quoted arguments (an empty path is `""`, the
## absent trace path), and the one quoting is the Microsoft rule of
## CommandLineToArgvW, which t_relaunch_cmdline reads back through that very
## call. The user's arguments are positional after the three header
## arguments: the header is recognised by position, never by scan, so `--` or
## `--elevated` among the user's arguments is user text.
##
## A decoder accepts the canonical encoding only, so `header` and `entry` are
## exact inverses and a hand-typed line cannot mean two things. A user who
## types `--elevated=...` by hand reaches only the child's attach, which
## demands the live parent named by the pid and creation time; the hidden
## entry can deny more than a user run, never grant more. `parentSid` is a SID
## string: an empty one is not representable and decodes as a usage error.

include "warnings.inc"
include "strict.inc"

import std/[options, strutils]
import vendor/results
import operands

{.push raises: [], tags: [], noSideEffect.}

type
  ParentHandle* = distinct uint
  StdSourceKind* = enum
    sdConsole   ## reopen CONIN$ or CONOUT$ on the parent's console
    sdAbsent    ## the parent had no such stream
    sdParent    ## duplicate this handle value from the parent
  StdSource* = object
    case kind*: StdSourceKind
    of sdConsole, sdAbsent: discard
    of sdParent: value*: ParentHandle
  StdStream* = enum
    ssIn
    ssOut
    ssErr
  ParentId* = object
    pid*: uint32
    created*: uint64     ## GetProcessTimes creation FILETIME: pid reuse check
  Relaunch* = object
    parent*: ParentId
    std*: array[StdStream, StdSource]
    stop*: StdSource           ## the stop event value; sdAbsent until s4a
    cwd*: string
    tracePath*: string         ## empty: no trace
    progressInterval*: Option[uint32]
    parentSid*: Option[string] ## advisory; none until s3e
  EntryKind* = enum
    enUser
    enElevated
  Entry* = object
    case kind*: EntryKind
    of enUser:
      args*: seq[string]
    of enElevated:
      relaunch*: Relaunch
      userArgs*: seq[string]

const
  hiddenPrefix = "--elevated="
  wireVersion = "1"
  absentToken = "-"
  fieldCount = 9
  headerArgs = 3

func `==`*(a, b: ParentHandle): bool {.borrow.}

func `==`*(a, b: StdSource): bool =
  case a.kind
  of sdConsole: b.kind == sdConsole
  of sdAbsent: b.kind == sdAbsent
  of sdParent:
    case b.kind
    of sdParent: a.value == b.value
    of sdConsole, sdAbsent: false

func sdParentOf*(v: uint): StdSource =
  StdSource(kind: sdParent, value: ParentHandle(v))

# ---- encoding -------------------------------------------------------------

func quoted(s: string): string =
  ## The CommandLineToArgvW rule: always quoted, a run of backslashes before a
  ## quote or the closing quote doubled, a quote escaped.
  result = "\""
  var bs = 0
  for c in s:
    case c
    of '\\':
      inc bs
      result.add c
    of '"':
      result.add repeat('\\', bs)
      result.add "\\\""
      bs = 0
    else:
      bs = 0
      result.add c
  result.add repeat('\\', bs)
  result.add '"'

func hexOf(v: uint): string =
  ## Canonical lowercase hex: no leading zero, `0` for zero.
  const digits = "0123456789abcdef"
  result = ""
  var n = v
  if n == 0: return "0"
  while n != 0:
    result.insert($digits[int(n and 15)], 0)
    n = n shr 4

func token(s: StdSource): string =
  case s.kind
  of sdConsole: "c"
  of sdAbsent: "a"
  of sdParent: "h" & hexOf(uint(s.value))

func header*(r: Relaunch): string =
  ## The hidden argument and the two path arguments, space-joined, with no
  ## trailing space.
  let interval =
    if r.progressInterval.isSome: $r.progressInterval.get else: absentToken
  let sid = if r.parentSid.isSome: r.parentSid.get else: absentToken
  let fields = [wireVersion, $r.parent.pid, $r.parent.created,
                token(r.std[ssIn]), token(r.std[ssOut]), token(r.std[ssErr]),
                token(r.stop), interval, sid]
  hiddenPrefix & fields.join(".") & " " & quoted(r.cwd) & " " & quoted(r.tracePath)

# ---- decoding -------------------------------------------------------------

func malformed(what: string): UsageError =
  UsageError(msg: "malformed relaunch header: " & what, showUsage: false)

func canonical(s: string; base: uint64; digits: set[char]): Option[uint64] =
  ## A non-empty digit run with no leading zero (but `0`) that fits uint64.
  if s.len == 0 or s.len > 1 and s[0] == '0': return none(uint64)
  var v = 0'u64
  for c in s:
    if c notin digits: return none(uint64)
    let d =
      if c in {'0' .. '9'}: uint64(ord(c) - ord('0'))
      else: uint64(ord(c) - ord('a') + 10)
    if v > (high(uint64) - d) div base: return none(uint64)
    v = v * base + d
  some(v)

func decimal(s: string): Option[uint64] = canonical(s, 10, {'0' .. '9'})

func stdSourceOf(t: string): Option[StdSource] =
  if t == "c": return some(StdSource(kind: sdConsole))
  if t == "a": return some(StdSource(kind: sdAbsent))
  if t.len > 1 and t[0] == 'h':
    let v = canonical(t[1 .. ^1], 16, {'0' .. '9', 'a' .. 'f'})
    if v.isSome and v.get <= uint64(high(uint)):
      return some(sdParentOf(uint(v.get)))
  none(StdSource)

func sidOk(s: string): bool =
  s.len > 2 and s.startsWith("S-") and s.allCharsInSet({'0' .. '9', 'S', '-'})

func fieldsOf(arg, cwd, tracePath: string): Result[Relaunch, UsageError] =
  let f = arg[hiddenPrefix.len .. ^1].split('.')
  if f.len != fieldCount: return err(malformed("field count"))
  if f[0] != wireVersion: return err(malformed("version"))
  var r = Relaunch(cwd: cwd, tracePath: tracePath)
  let pid = decimal(f[1])
  if pid.isNone or pid.get > uint64(high(uint32)): return err(malformed("parent pid"))
  r.parent.pid = uint32(pid.get)
  let created = decimal(f[2])
  if created.isNone: return err(malformed("parent creation time"))
  r.parent.created = created.get
  for s in StdStream:
    let src = stdSourceOf(f[3 + ord(s)])
    if src.isNone: return err(malformed("stream"))
    r.std[s] = src.get
  let stop = stdSourceOf(f[6])
  if stop.isNone: return err(malformed("stop"))
  r.stop = stop.get
  if f[7] != absentToken:
    let iv = decimal(f[7])
    if iv.isNone or iv.get > uint64(high(uint32)):
      return err(malformed("progress interval"))
    r.progressInterval = some(uint32(iv.get))
  if f[8] != absentToken:
    if not sidOk(f[8]): return err(malformed("user sid"))
    r.parentSid = some(f[8])
  ok(r)

func entry*(args: seq[string]): Result[Entry, UsageError] =
  ## The one parse. A first argument that starts `--elevated=` is the hidden
  ## header (it and the two path arguments, then the user's arguments); any
  ## other line is the user's. Never a Defect.
  if args.len == 0 or not args[0].startsWith(hiddenPrefix):
    return ok(Entry(kind: enUser, args: args))
  if args.len < headerArgs: return err(malformed("missing path arguments"))
  let r = fieldsOf(args[0], args[1], args[2])
  if r.isErr: return err(r.error)
  ok(Entry(kind: enElevated, relaunch: r.get, userArgs: args[headerArgs .. ^1]))

# ---- the raw tail ---------------------------------------------------------

func tailAfterProgram*(commandLine: string): string =
  ## The text after the program token, byte for byte, with the whitespace
  ## that separates it dropped (the header joins with one space). The token
  ## follows CommandLineToArgvW: quoted, it ends at the next quote (no
  ## escapes, and the text may follow the closing quote directly); else it
  ## ends at the first space or tab, and a line that begins with whitespace
  ## has an empty token. An unterminated quote runs to the end.
  const ws = {' ', '\t'}
  var i = 0
  if commandLine.len > 0 and commandLine[0] == '"':
    i = 1
    while i < commandLine.len and commandLine[i] != '"': inc i
    if i < commandLine.len: inc i
  else:
    while i < commandLine.len and commandLine[i] notin ws: inc i
  while i < commandLine.len and commandLine[i] in ws: inc i
  commandLine[i .. ^1]
