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
import errors, operands, role, spelling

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
    parentSid*: Option[string] ## advisory: the parent's TokenUser SID string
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

func isSidString*(s: string): bool =
  ## The SID string grammar ConvertSidToStringSidW writes: `S-1-<authority>` and
  ## up to 15 `-<subauthority>`, every number canonical decimal (no sign, no
  ## leading zero) within 32 bits. An authority of 2^32 or more prints in hex
  ## and is not accepted: no user SID has one, and a field this strict can only
  ## fail towards `unknown`, never towards `other`. One grammar for the decoder
  ## and `userMatch`, so what crosses the wire is what the compare can read.
  let parts = s.split('-')
  if parts.len < 3 or parts.len > 18 or parts[0] != "S" or parts[1] != "1":
    return false
  for i in 2 ..< parts.len:
    let n = decimal(parts[i])
    if n.isNone or n.get > uint64(high(uint32)): return false
  true

type UserMatch* = enum
  ## How the child's account stands against the parent's. `umUnknown` only when
  ## the wire's SID is absent or malformed.
  umSame
  umOther
  umUnknown

func userMatch*(wire: Option[string]; own: string): UserMatch =
  ## The advisory compare of the parent's TokenUser SID string (from the wire)
  ## with the child's own: it feeds one note and one trace field and gates
  ## nothing. A SID string has one spelling per SID, so string equality is the
  ## SID comparison. An own string that is not a SID (it cannot be, it comes from
  ## ConvertSidToStringSidW) is `umUnknown`, never a guess.
  if wire.isNone or not isSidString(wire.get) or not isSidString(own): return umUnknown
  if wire.get == own: umSame else: umOther

func otherUserNote*(name: string): string =
  ## The one stderr line when the elevated run is another account's. Neutral
  ## about why (an administrator's credentials, or Administrator protection's
  ## system-managed account): it says whose files these will be.
  "windd: running as " & name & "; files it creates belong to that account"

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
    if not isSidString(f[8]): return err(malformed("user sid"))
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

# ---------------------------------------------------------------- the ends

type
  AttachStep* = enum
    ## The steps of the child's attach, in the order it takes them (B5). The
    ## ordinal is the wire value (bits 16..23 of the exit code), so a step is
    ## only ever appended: the order is part of the contract with `childEnd`.
    asIgnoreCtrlC     ## SetConsoleCtrlHandler(nil, TRUE) and the break handler
    asOpenParent      ## OpenProcess on the parent pid
    asCheckParentPid  ## the parent pid is the child's own parent
    asCheckCreated    ## the parent's creation time matches the wire
    asCheckImage      ## the parent's image is the child's own file
    asFreeConsole
    asAttachConsole
    asReopenConsole   ## CONIN$ and CONOUT$ reopened and SetStdHandle'd
    asDuplicate       ## DuplicateHandle of a std handle from the parent
    asSetCwd          ## SetCurrentDirectoryW
    asOpenParentNoDebug ## OpenProcess on the parent pid failed and SeDebugPrivilege
                        ## was not enabled (appended: the privilege is named in the words)
  AttachFailure* = object
    step*: AttachStep
    err*: uint32       ## a Win32 error; the caller converts an NTSTATUS first

const
  attachBase = 0xE000_0000'u32
  attachLow = 0xFFFF'u32  ## the error word's mask
  killedStatus* = 0xC000_013A'u32  ## STATUS_CONTROL_C_EXIT: the default
                                   ## handler's end of a second press

func attachExit*(f: AttachFailure): uint32 =
  ## The child's exit code for an attach failure: nothing is written, the
  ## parent translates. `0xE000_0000` is the customer bit and severity; the
  ## error keeps its low word only, so a Win32 error (all below 0x10000) is
  ## exact and anything wider is truncated, never spilled into the step.
  attachBase or (uint32(ord(f.step)) shl 16) or (f.err and attachLow)

const
  attachTop = attachBase or (uint32(ord(high(AttachStep))) shl 16) or attachLow

func inAttachRange(code: uint32): bool =
  code >= attachBase and code <= attachTop

static:
  # step 0x43 would reach 0xE043_xxxx, which holds the CLR (0xE0434352) and
  # C++ (0xE06D7363) exception codes: a crash must stay a crash.
  doAssert ord(high(AttachStep)) < 0x43
  doAssert not inAttachRange(killedStatus)

type
  ChildEndKind* = enum
    ceExited       ## the child ended with one of the exit table's codes
    ceKilled       ## the default handler's end of a second press (B4)
    ceNotAttached  ## the child could not attach: a reserved code
    ceNoResult     ## any other code, a crash status included
  ChildEnd* = object
    case kind*: ChildEndKind
    of ceExited: class*: ExitClass
    of ceKilled: discard
    of ceNotAttached:
      step*: AttachStep
      err*: uint32
    of ceNoResult: code*: uint32

func `==`*(a, b: ChildEnd): bool =
  case a.kind
  of ceExited:
    case b.kind
    of ceExited: a.class == b.class
    of ceKilled, ceNotAttached, ceNoResult: false
  of ceKilled: b.kind == ceKilled
  of ceNotAttached:
    case b.kind
    of ceNotAttached: a.step == b.step and a.err == b.err
    of ceExited, ceKilled, ceNoResult: false
  of ceNoResult:
    case b.kind
    of ceNoResult: a.code == b.code
    of ceExited, ceKilled, ceNotAttached: false

func childEnd*(raw: uint32): ChildEnd =
  ## The parent's reading of the child's exit code: the exit table (derived
  ## from the ExitClass enum, so a later class passes with no edit here), the
  ## killed status, an attach code, or no result for everything else.
  for c in ExitClass:
    if raw == uint32(exitCode(c)):
      return ChildEnd(kind: ceExited, class: c)
  if raw == killedStatus:
    return ChildEnd(kind: ceKilled)
  if inAttachRange(raw):
    let step = int((raw shr 16) and 0xFF)
    if step <= ord(high(AttachStep)):
      return ChildEnd(kind: ceNotAttached, step: AttachStep(step),
                      err: raw and attachLow)
  ChildEnd(kind: ceNoResult, code: raw)

static:
  # no exit class collides with an attach code (the enum has no 5, and its
  # codes are all small) and the killed status is outside the range
  for c in ExitClass:
    doAssert not inAttachRange(uint32(exitCode(c)))
    doAssert uint32(exitCode(c)) != killedStatus

type
  LaunchedKind* = enum
    lkNotStarted
    lkEnded
  Launched* = object
    ## What the launch came to, as I/O reports it: no process (the Win32
    ## error the launcher returned) or a process that ended with `raw`.
    case kind*: LaunchedKind
    of lkNotStarted: code*: uint32
    of lkEnded: raw*: uint32
  ParentEndKind* = enum
    peMirror
    peKilled
    peStopped
    peNotStarted
    peFailed
  ParentEnd* = object
    ## The whole end decision of the unelevated parent.
    case kind*: ParentEndKind
    of peMirror: class*: ExitClass   # exit with the child's class
    of peKilled: status*: uint32     # exit with the child's own status
    of peStopped: discard            # exit 4: a stop with no child
    of peNotStarted: code*: uint32   # cli turns this into launchError
    of peFailed: words*: string      # exit 2 with these words

func `==`*(a, b: ParentEnd): bool =
  case a.kind
  of peMirror:
    case b.kind
    of peMirror: a.class == b.class
    of peKilled, peStopped, peNotStarted, peFailed: false
  of peKilled:
    case b.kind
    of peKilled: a.status == b.status
    of peMirror, peStopped, peNotStarted, peFailed: false
  of peStopped: b.kind == peStopped
  of peNotStarted:
    case b.kind
    of peNotStarted: a.code == b.code
    of peMirror, peKilled, peStopped, peFailed: false
  of peFailed:
    case b.kind
    of peFailed: a.words == b.words
    of peMirror, peKilled, peStopped, peNotStarted: false

func stepName*(s: AttachStep): string =
  ## A stable lowercase name for the words; one per step, never reordered.
  case s
  of asIgnoreCtrlC: "ignore-ctrl-c"
  of asOpenParent: "open-parent"
  of asCheckParentPid: "check-parent-pid"
  of asCheckCreated: "check-created"
  of asCheckImage: "check-image"
  of asFreeConsole: "free-console"
  of asAttachConsole: "attach-console"
  of asReopenConsole: "reopen-console"
  of asDuplicate: "duplicate"
  of asSetCwd: "set-cwd"
  of asOpenParentNoDebug: "open-parent-no-privilege"

func codeText(code: uint32): string =
  ## A process exit code in words. One rule by value: a code with the high
  ## bit set is an NTSTATUS or HRESULT-style status, whose documented form
  ## (and the one a search finds) is hex, so it is `0xC0000005`; any other
  ## is a plain exit code or Win32 number, decimal. An attach error is always
  ## a Win32 error (a low word), decimal, and does not come through here.
  if code >= 0x8000_0000'u32: "0x" & toHex(BiggestInt(code), 8)
  else: $code

func failedWords(e: ChildEnd): string =
  case e.kind
  of ceNotAttached:
    # The child could not enable SeDebugPrivilege before it opened the parent
    # (the token does not hold it, or the adjust failed): the open's failure is
    # named with the privilege, so the words say what to look at.
    let why = if e.step == asOpenParentNoDebug:
                "; SeDebugPrivilege could not be enabled"
              else: ""
    "the elevated run could not attach (" & stepName(e.step) & ", error " &
      $e.err & why & ")"
  of ceNoResult:
    "the elevated run ended without a result (code " & codeText(e.code) & ")"
  of ceExited, ceKilled: ""

func parentEnd*(l: Launched; stopped: bool): ParentEnd =
  ## A stop beats a decline or a failed launch (exit 4); a child's second
  ## press (0xC000013A) is the parent's own end only when the parent's stop
  ## is set, otherwise it is a result-less end; everything else is the
  ## child's class mirrored or exit 2 with words.
  case l.kind
  of lkNotStarted:
    if stopped: ParentEnd(kind: peStopped)
    else: ParentEnd(kind: peNotStarted, code: l.code)
  of lkEnded:
    let e = childEnd(l.raw)
    case e.kind
    of ceExited: ParentEnd(kind: peMirror, class: e.class)
    of ceKilled:
      if stopped: ParentEnd(kind: peKilled, status: killedStatus)
      else:
        ParentEnd(kind: peFailed, words: failedWords(
          ChildEnd(kind: ceNoResult, code: l.raw)))
    of ceNotAttached, ceNoResult:
      ParentEnd(kind: peFailed, words: failedWords(e))

# ---- the pre-launch check (B5) ---------------------------------------------

type
  OperandPath* = EndpointSpec
    ## A path-bearing operand as the parent holds it; only an esPath one is
    ## examined, as the others name no file.
  LaunchDenied* = enum
    ldTooLong        ## the whole line is over the ShellExecuteExW limit
    ldDriveRelative  ## `D:img`: relative to a per-drive cwd the child lacks
    ldSessionDrive   ## absolute on a letter the elevated session cannot see
    ldCwdMismatch    ## the crossed cwd would resolve an operand differently
    ldCwdTooLong     ## the crossed cwd is longer than SetCurrentDirectoryW takes

const
  bsl = '\x5c'
  ntPrefix = $bsl & "??" & $bsl
  uncNtPrefix = ntPrefix & "UNC" & $bsl
  redirectorPrefix = $bsl & "Device" & $bsl & "LanmanRedirector" & $bsl
  maxLineUnits* = 32766
    ## Fact m, measured (2026-11-29, build 26200): the whole line, the quoted
    ## exe path included, launches at 32766 UTF-16 units and fails at 32767
    ## with 1223, the code of a declined dialog. A line over this bound is
    ## denied before ShellExecuteExW, so it is never read as a decline.
  maxCwdUnits = 259
    ## SetCurrentDirectoryW (MS docs): the path, with the trailing backslash
    ## the call adds when it is missing, is at most MAX_PATH - 1 = 259 units,
    ## so 259 with the backslash and 258 without.

func isSep(c: char): bool = c == bsl or c == '/'

func driveOf(s: string): char =
  ## The upper-case letter of a `X:` prefix, else NUL.
  if s.len >= 2 and s[0] in {'a'..'z', 'A'..'Z'} and s[1] == ':':
    toUpperAscii(s[0])
  else:
    '\0'

func isUncOrDevice(s: string): bool =
  s.len >= 2 and isSep(s[0]) and isSep(s[1])

func rootLen(p: string): int =
  ## The length of the root of an absolute cwd: `C:` or `\server\share`.
  if driveOf(p) != '\0': return 2
  if not isUncOrDevice(p): return 0
  var i = 2
  for k in 0 .. 1:
    while i < p.len and not isSep(p[i]): inc i
    if k == 0 and i < p.len: inc i
  i

func rawParts(s: string): seq[string] = s.split({bsl, '/'})

func normalized(parts: seq[string]): seq[string] =
  ## The lexical rules: `.` and empty parts vanish, `..` pops one part and is
  ## clamped at the root. Nothing is looked up, so no junction is resolved.
  result = @[]
  for p in parts:
    case p
    of "", ".": discard
    of "..":
      if result.len > 0: result.setLen(result.len - 1)
    else: result.add p

func lowered(parts: seq[string]): seq[string] =
  result = @[]
  for p in parts: result.add toLowerAscii(p)

func sameFile(spelling, parentCwd, crossedCwd: string): bool =
  ## The operand, resolved lexically against the parent's cwd and mapped into
  ## the crossed cwd's frame, against its resolution against the crossed cwd.
  ## The crossed cwd is the parent's with its root replaced by `rootComps`
  ## (the subst directory, or nothing for a share root); a cwd that is not
  ## of that shape cannot be proved the same.
  let restP = normalized(rawParts(parentCwd[rootLen(parentCwd) .. ^1]))
  let compsC = normalized(rawParts(crossedCwd[rootLen(crossedCwd) .. ^1]))
  if compsC.len < restP.len: return false
  let cut = compsC.len - restP.len
  if lowered(compsC[cut .. ^1]) != lowered(restP): return false
  let rootComps = compsC[0 ..< cut]
  if spelling.len > 0 and isSep(spelling[0]):
    let both = normalized(rawParts(spelling))   # rooted at each cwd's drive
    lowered(rootComps & both) == lowered(both)
  else:
    let parts = rawParts(spelling)
    lowered(rootComps & normalized(restP & parts)) ==
      lowered(normalized(compsC & parts))

func launchable*(lineUnits: int; paths: seq[OperandPath];
                 parentCwd, crossedCwd: string;
                 sessionDrives: set[char]): Result[void, LaunchDenied] =
  ## Every denial that is knowable in the parent, before the launch. A drive
  ## in `sessionDrives` is an upper-case letter that is not globally defined
  ## (fact k).
  if lineUnits > maxLineUnits: return err(ldTooLong)
  let cwdUnits = crossedCwd.len + (if crossedCwd.len > 0 and
                                      isSep(crossedCwd[^1]): 0 else: 1)
  if cwdUnits > maxCwdUnits: return err(ldCwdTooLong)
  for p in paths:
    if p.kind != esPath: continue
    let s = p.spelling
    if isUncOrDevice(s): continue
    let d = driveOf(s)
    if d != '\0':
      if s.len == 2 or not isSep(s[2]): return err(ldDriveRelative)
      if d in sessionDrives: return err(ldSessionDrive)
    elif parentCwd != crossedCwd and not sameFile(s, parentCwd, crossedCwd):
      return err(ldCwdMismatch)
  ok()

func crossedPath*(path: string; dosTarget: string): Option[string] =
  ## The path with its drive letter's QueryDosDeviceW target substituted for
  ## the `X:` prefix, lexically (fact k): a subst target `\??\C:\dir`, a
  ## redirector target `\Device\LanmanRedirector\;Z:<luid>\server\share` (or
  ## `\??\UNC\server\share`) as the UNC spelling of the share. Nothing is
  ## queried, so no junction is resolved. None when the path is not
  ## `X:` or `X:\...`, or the target is not one of those forms.
  if driveOf(path) == '\0' or (path.len > 2 and not isSep(path[2])):
    return none(string)
  let rest = path[2 .. ^1]
  let lowT = toLowerAscii(dosTarget)
  var base = ""
  if lowT.startsWith(toLowerAscii(uncNtPrefix)):
    base = $bsl & $bsl & dosTarget[uncNtPrefix.len .. ^1]
  elif lowT.startsWith(toLowerAscii(ntPrefix)):
    let after = dosTarget[ntPrefix.len .. ^1]
    if driveOf(after) == '\0' or (after.len > 2 and not isSep(after[2])):
      return none(string)
    base = after
  elif lowT.startsWith(toLowerAscii(redirectorPrefix)):
    let after = dosTarget[redirectorPrefix.len .. ^1]
    if after.len < 3 or after[0] != ';' or driveOf(after[1 .. ^1]) == '\0':
      return none(string)
    var i = 0
    while i < after.len and not isSep(after[i]): inc i
    if i + 1 >= after.len: return none(string)
    base = $bsl & $bsl & after[i + 1 .. ^1]
  else:
    return none(string)
  while base.len > 0 and isSep(base[^1]): base.setLen(base.len - 1)
  some(base & rest)

func launchDeniedWords*(d: LaunchDenied): string =
  case d
  of ldTooLong: "the command line is too long to pass to the elevated run"
  of ldDriveRelative:
    "a drive-relative path cannot be passed to the elevated run; give the " &
    "full path"
  of ldSessionDrive:
    "a drive letter used here is not visible to the elevated run"
  of ldCwdMismatch:
    "this directory is on a drive the elevated run cannot see, and a " &
    "rooted or parent-climbing path would name a different file there; " &
    "give the full path"
  of ldCwdTooLong: "the current directory is too long for the elevated run"

func launchDeniedError*(about: Role; d: LaunchDenied): WinddError =
  ## Exit 2, no sudo advice: sudo would meet the same path.
  WinddError(op: opOpen, role: about, cause: ownCause(launchDeniedWords(d)))

# ---- the pre-launch notice (B2) ---------------------------------------------

type NoticeTo* = enum
  ntStderr    ## stderr is a console: the notice goes where the user reads
  ntConsole   ## stderr is redirected: the notice goes to CONOUT$, not into the file

const elevationNotice* =
  "windd: needs administrator rights; approve the elevation prompt " &
  "(it may be a flashing taskbar button)"
  ## One text. The clause in brackets stays until fact n shows the prompt takes
  ## the foreground under both hosts (fact n is unmeasured).

func noticeTo*(stderrConsole: bool): NoticeTo =
  ## seInteractive guarantees one of stdin and stderr is a console, so a
  ## redirected stderr leaves the process a console to write the notice on.
  if stderrConsole: ntStderr else: ntConsole

func userTail*(r: Relaunch; commandLine: string): Result[string, UsageError] =
  ## The user's text of a hidden line: what follows the canonical header, byte
  ## for byte. The header is deterministic, so a line that does not carry it
  ## exactly (spelled differently, whatever the split recovered) is tampered
  ## with and is a usage error: the child's invocation never holds the header.
  let tail = tailAfterProgram(commandLine)
  let h = header(r)
  if tail == h: return ok("")
  if tail.len > h.len and tail.startsWith(h) and tail[h.len] == ' ':
    return ok(tail[h.len + 1 .. ^1])
  err(malformed("the line does not carry its header"))
