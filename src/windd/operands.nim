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
import plan, probetypes, refusal, shape, uac

{.push raises: [], tags: [], noSideEffect.}

type
  SizeError* = enum seInvalid, seOverflow

  # Each flag enum lists every spelling dd knows, in the spelling the operand
  # takes: `$member` is what is typed. A spelling windd does not accept still has
  # a member, so its row says why; a spelling no row names is just invalid.
  IFlag* = enum
    ifSkipBytes = "skip_bytes", ifCountBytes = "count_bytes", ifDirect = "direct",
    ifFullblock = "fullblock", ifNocache = "nocache"
  OFlag* = enum
    ofSeekBytes = "seek_bytes", ofSync = "sync", ofDsync = "dsync", ofDirect = "direct",
    ofNocache = "nocache", ofAppend = "append"
  Conv* = enum
    cvNotrunc = "notrunc", cvExcl = "excl", cvNocreat = "nocreat", cvFsync = "fsync",
    cvFdatasync = "fdatasync", cvNoerror = "noerror", cvSync = "sync", cvSparse = "sparse",
    cvAscii = "ascii", cvEbcdic = "ebcdic", cvIbm = "ibm", cvBlock = "block",
    cvUnblock = "unblock", cvLcase = "lcase", cvUcase = "ucase", cvSwab = "swab"
  Status* = enum
    stProgress = "progress", stNoxfer = "noxfer", stNone = "none"
  Action* = enum
    ## aHelp first: the default arm of Operands must carry no CopyOperands, whose
    ## transfer size has no zero, or Result[Operands, _] will not compile.
    aHelp, aVersion, aList, aCopy

  Operand* = enum
    ## Every operand the copy form takes, spelled as typed. The parse loop is a
    ## `case` over it and `operandRows` is indexed by it, so a new operand needs both.
    opIf = "if", opOf = "of", opBs = "bs", opIbs = "ibs", opObs = "obs",
    opCount = "count", opSkip = "skip", opSeek = "seek", opIflag = "iflag",
    opOflag = "oflag", opConv = "conv", opStatus = "status"

  Switch* = enum
    ## Every option spelled with `--`. The parse takes a `case` over it and
    ## `switchRows` is indexed by it, so a new switch needs both.
    swTransferSize = "--transfer-size", swQueueDepth = "--queue-depth", swAllowFixed = "--allow-fixed", swYes = "--yes", swNoElevate = "--no-elevate", swHelp = "--help", swVersion = "--version"

  SupportKind* = enum supported, planned, outOfScope
  Support* = object
    ## What windd does with a spelling. A planned one names the RFC that will
    ## take it; the refusal message says it and the topic `plannedTopic` holds.
    case kind*: SupportKind
    of supported, outOfScope: discard
    of planned:
      rfc*: PlannedRfc

  Row* = object
    ## One spelling's row. `doc` is the help line of a supported spelling; a
    ## refused one is described by the refusal it gives, and has no help line.
    doc*: string
    support*: Support

  FlagSpec*[T: enum] = object
    ## How one flag operand reads its comma list: `noun` heads the message for a
    ## spelling no row names, `multi` is whether the members accumulate (a set) or
    ## the last one wins (a single value).
    noun*: string
    rows*: array[T, Row]
    multi*: bool

  CopyPolicy* = object
    ## What the operands ask of the endpoints, apart from the plan.
    disposition*: TargetDisposition
    writeThrough*, flush*: bool
    srcDirect*, dstDirect*: bool   ## iflag=direct / oflag=direct: no buffered fallback

  CopyOperands* = object
    ## A copy, resolved: every count is in bytes and the flags that changed how
    ## one is read have been applied, so none of them survives the parse.
    src*, dst*: string
    ibs*, obs*: int64              # bytes; bs= sets both
    skipGiven*: int64              # the skip count parsed, before the unit multiply; the warning prints it
    srcOff*: Pos[rSrc]
    dstOff*: Pos[rDst]
    count*: Option[int64]          # bytes; none: to the end of the source
    eof*: EofPolicy
    transferSize*: TransferSize    # --transfer-size, else max(ibs, obs, 1 MiB)
    queueDepth*: Option[Depth]     # --queue-depth: both sides' depth; none: not given (the default shape)
    policy*: CopyPolicy
    status*: Option[Status]        # none: the operand was not given
    allowFixed*, yes*: bool        # --allow-fixed / --yes: read for a device target only (RFC-0002 s9c)
    elevate*: ElevatePolicy        # --no-elevate: epDeny; else epAsk (RFC-0009 s1c-i; read by s3c-parent)

  Operands* = object
    case action*: Action
    of aCopy: copy*: CopyOperands
    of aHelp, aVersion, aList: discard

  UsageError* = object
    msg*: string                   # empty: print only the synopsis
    showUsage*: bool               # false for a refusal, which is its own full answer

const
  defaultBlock = 512'i64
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

func mulOver(a, b: uint64; over: var bool): uint64 =
  if a != 0 and b > high(uint64) div a:
    over = true
    high(uint64)
  else:
    a * b

func parseTerm(s: string; start: int): Term =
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

const
  yes = Support(kind: supported)
  rescue = Support(kind: planned, rfc: rfc0005)
  streams = Support(kind: planned, rfc: rfc0006)
  never = Support(kind: outOfScope)

  # One row for every member: an array indexed by the enum is a compile error with
  # a member missing. A refused spelling is a refusal (no synopsis), whatever else
  # it is; a spelling no member names is a usage error.
  iflagSpec = FlagSpec[IFlag](noun: "invalid input flag", multi: true, rows: [
    ifSkipBytes: Row(doc: "skip= counts bytes", support: yes),
    ifCountBytes: Row(doc: "count= counts bytes", support: yes),
    ifDirect: Row(doc: "require unbuffered I/O on the source (fail rather than fall back)",
                  support: yes),
    ifFullblock: Row(doc: "accepted, no effect (reads are always full)", support: yes),
    ifNocache: Row(doc: "accepted, no effect", support: yes)])
  oflagSpec = FlagSpec[OFlag](noun: "invalid output flag", multi: true, rows: [
    ofSeekBytes: Row(doc: "seek= counts bytes", support: yes),
    ofSync: Row(doc: "open the target write-through", support: yes),
    ofDsync: Row(doc: "open the target write-through", support: yes),
    ofDirect: Row(doc: "require unbuffered I/O on the target (fail rather than fall back)",
                  support: yes),
    ofNocache: Row(doc: "accepted, no effect", support: yes),
    ofAppend: Row(support: never)])
  convSpec = FlagSpec[Conv](noun: "invalid conversion", multi: true, rows: [
    cvNotrunc: Row(doc: "do not shorten the target", support: yes),
    cvExcl: Row(doc: "fail if the target exists", support: yes),
    cvNocreat: Row(doc: "fail if the target does not exist", support: yes),
    cvFsync: Row(doc: "flush the target once, at the end", support: yes),
    cvFdatasync: Row(doc: "same as fsync", support: yes),
    cvNoerror: Row(support: rescue),
    cvSync: Row(support: rescue),
    cvSparse: Row(support: streams),
    cvAscii: Row(support: never),
    cvEbcdic: Row(support: never),
    cvIbm: Row(support: never),
    cvBlock: Row(support: never),
    cvUnblock: Row(support: never),
    cvLcase: Row(support: never),
    cvUcase: Row(support: never),
    cvSwab: Row(support: never)])
  statusSpec = FlagSpec[Status](noun: "invalid status level", multi: false, rows: [
    stProgress: Row(doc: "show progress on stderr", support: yes),
    stNoxfer: Row(doc: "omit the final transfer line", support: yes),
    stNone: Row(doc: "print nothing but errors", support: yes)])

type OperandRow* = object
  ## An operand's place in the synopsis and in help. `usage` is its token in the
  ## synopsis (empty: the last line names it); `name`, `example` and `text` are
  ## its help line, where `example` is one spelling that must parse (empty for
  ## `if=` and `of=`, which every copy carries). An operand whose values are
  ## flags has no `name`: help lists one line per flag spelling it accepts.
  usage*, name*, example*, text*: string

const operandRows*: array[Operand, OperandRow] = [
  opIf: OperandRow(usage: "if=<source>", name: "if=SOURCE",
                   text: "source: a file, or an endpoint spelling (below)"),
  opOf: OperandRow(usage: "of=<target>", name: "of=TARGET",
                   text: "target: a file, nul, or a disk (below)"),
  opBs: OperandRow(usage: "[bs=N]", name: "bs=N", example: "bs=512",
                   text: "block size for input and output (default 512)"),
  opIbs: OperandRow(usage: "[ibs=N]", name: "ibs=N", example: "ibs=512",
                    text: "input block size (bs= overrides)"),
  opObs: OperandRow(usage: "[obs=N]", name: "obs=N", example: "obs=512",
                    text: "output block size (bs= overrides)"),
  opCount: OperandRow(usage: "[count=N]", name: "count=N", example: "count=1",
                      text: "copy N input blocks"),
  opSkip: OperandRow(usage: "[skip=N]", name: "skip=N", example: "skip=0",
                     text: "skip N input blocks"),
  opSeek: OperandRow(usage: "[seek=N]", name: "seek=N", example: "seek=0",
                     text: "seek N output blocks into the target"),
  opIflag: OperandRow(usage: "[iflag=FLAGS]"),
  opOflag: OperandRow(usage: "[oflag=FLAGS]"),
  opConv: OperandRow(usage: "[conv=CONVS]"),
  opStatus: OperandRow(usage: "[status=LEVEL]")]

type SwitchRow* = object
  ## A switch's place in the synopsis and in help, as an operand's is. `valued` is
  ## whether it carries `=value` (`--transfer-size=N`) or stands alone (`--help`).
  usage*, name*, example*, text*: string
  valued*: bool

const switchRows*: array[Switch, SwitchRow] = [
  swTransferSize: SwitchRow(usage: "[--transfer-size=N]", name: "--transfer-size=N",
                            example: "--transfer-size=65536", valued: true,
                            text: "I/O transfer size in bytes (rounded up to the sector size)"),
  swQueueDepth: SwitchRow(usage: "[--queue-depth=N]", name: "--queue-depth=N",
                          example: "--queue-depth=4", valued: true,
                          text: "reads and writes in flight per side, 1 to 64 (default 8, 256 MiB of buffers)"),
  swAllowFixed: SwitchRow(usage: "[--allow-fixed]", name: "--allow-fixed", example: "--allow-fixed",
                          text: "device targets: allow a fixed (non-removable) disk"),
  swYes: SwitchRow(usage: "[--yes]", name: "--yes", example: "--yes",
                   text: "device targets: write without asking for the typed confirmation"),
  swNoElevate: SwitchRow(usage: "[--no-elevate]", name: "--no-elevate", example: "--no-elevate",
                         text: "never ask for elevation: an unelevated device run is denied with the command that works"),
  swHelp: SwitchRow(name: "--help", example: "--help", text: "show this text"),
  swVersion: SwitchRow(name: "--version", example: "--version", text: "show the version")]

const synopsisWidth = 80

func buildSynopsis(): string =
  ## The copy form's tokens in operand order, wrapped under the first at
  ## `synopsisWidth`, then the two commands.
  result = "usage: windd"
  var width = result.len
  var tokens = newSeq[string]()
  for op in Operand: tokens.add operandRows[op].usage
  for sw in Switch: tokens.add switchRows[sw].usage
  for token in tokens:
    if token.len == 0: continue
    if width + 1 + token.len > synopsisWidth:
      result.add "\n             " & token
      width = 13 + token.len
    else:
      result.add " " & token
      width += 1 + token.len
  result.add "\n       windd list\n       windd --help | --version"

const usageSynopsis* = buildSynopsis()

type FlagDoc* = tuple[name, example, text: string]

func flagDocs[T: enum](op: Operand; spec: FlagSpec[T]): seq[FlagDoc] =
  result = @[]
  for m in T:
    if spec.rows[m].support.kind == supported:
      let spelled = $op & "=" & $m
      result.add (spelled, spelled, spec.rows[m].doc)

func refused[T: enum](op: Operand; spec: FlagSpec[T]): seq[string] =
  result = @[]
  for m in T:
    if spec.rows[m].support.kind != supported: result.add $op & "=" & $m

func plannedOf[T: enum](op: Operand; spec: FlagSpec[T]):
    seq[tuple[spelling: string, rfc: PlannedRfc]] =
  result = @[]
  for m in T:
    let row = spec.rows[m]
    case row.support.kind
    of planned: result.add (spelling: $op & "=" & $m, rfc: row.support.rfc)
    of supported, outOfScope: discard

func plannedSpellings*(): seq[tuple[spelling: string, rfc: PlannedRfc]] =
  ## The flag spellings a table plans for an RFC, with that RFC: help's
  ## Not-supported paragraph parenthesises them.
  plannedOf(opIflag, iflagSpec) & plannedOf(opOflag, oflagSpec) &
    plannedOf(opConv, convSpec) & plannedOf(opStatus, statusSpec)

func refusedSpellings*(): seq[string] =
  ## Every flag spelling a table refuses, as typed (`conv=sync`): the ones help
  ## names in its Not-supported paragraph.
  refused(opIflag, iflagSpec) & refused(opOflag, oflagSpec) &
    refused(opConv, convSpec) & refused(opStatus, statusSpec)

func flagLines*(op: Operand): seq[FlagDoc] =
  ## The help lines of a flag operand: one per spelling it accepts, in the order
  ## of its enum. Empty for an operand with a line of its own.
  case op
  of opIflag: flagDocs(op, iflagSpec)
  of opOflag: flagDocs(op, oflagSpec)
  of opConv: flagDocs(op, convSpec)
  of opStatus: flagDocs(op, statusSpec)
  else: @[]

func usageErr(msg: string): UsageError = UsageError(msg: msg, showUsage: true)
func refusalErr(msg: string): UsageError = UsageError(msg: msg, showUsage: false)

func parseFlags[T: enum](spec: FlagSpec[T]; op: Operand;
                         value: string): Result[set[T], UsageError] =
  ## A comma list read against the enum's spellings, whole strings only. The
  ## first item that is refused or unknown reports, so the error is item by item.
  var got: set[T] = {}
  for f in value.split(','):
    var known = false
    for m in T:
      if $m != f: continue
      known = true
      let row = spec.rows[m]
      let spelled = $op & "=" & f
      case row.support.kind
      of supported:
        if spec.multi: got.incl m else: got = {m}
      of planned:
        let rfc = row.support.rfc
        return err(refusalErr(spelled & " is not supported yet (planned: " & $rfc &
                              ", " & plannedTopic[rfc] & ")"))
      of outOfScope:
        return err(refusalErr(spelled & " is out of scope for windd"))
      break
    if not known: return err(usageErr(spec.noun & ": " & f))
  ok(got)

func operandNamed(name: string): Option[Operand] =
  result = none(Operand)
  for op in Operand:
    if $op == name: return some(op)

func switchNamed(name: string): Option[Switch] =
  result = none(Switch)
  for sw in Switch:
    if $sw == name: return some(sw)

# ---- parse ----------------------------------------------------------------

func parseNumber(operand, value: string; minimum: int64): Result[int64, UsageError] =
  let n = parseGnuSize(value)
  if n.isErr:
    return err(usageErr(
      (if n.error == seOverflow: "number too large: " else: "invalid number: ") &
      operand & "=" & value))
  if n.get < minimum:
    return err(usageErr("invalid number: " & operand & "=" & value &
                        " (must be at least " & $minimum & ")"))
  ok(n.get)

func mulBytes(operand: string; n, unit: int64): Result[int64, UsageError] =
  ## A refusal, not a usage error: it is its own full answer, as it was when the
  ## plan request made it.
  if n != 0 and n > maxByteOffset div unit:
    return err(refusalErr(operand & " is too large: it overflows a byte offset"))
  ok(n * unit)

func parse*(args: openArray[string]): Result[Operands, UsageError] =
  if args.len == 0:
    return err(usageErr(""))

  if args[0] == "list":
    # A command, not an operand: only as the first argument, and alone.
    if args.len > 1:
      return err(usageErr("list takes no arguments"))
    return ok(Operands(action: aList))

  var src, dst = ""
  var bs, ibs, obs, transferSize, count = none(int64)
  var queueDepth = none(Depth)
  var haveSrc, haveDst = false
  var skipB, seekB, countB = false
  var skip, seek = 0'i64
  var iflag: set[IFlag] = {}
  var oflag: set[OFlag] = {}
  var conv: set[Conv] = {}
  var status = none(Status)
  var allowFixed, yes = false
  var elevate = epAsk

  for arg in args:
    let eq = arg.find('=')
    let name = if eq < 0: arg else: arg[0 ..< eq]
    let val = if eq < 0: "" else: arg[eq + 1 .. ^1]
    let known = operandNamed(name)
    let sw = switchNamed(name)
    # A switch stands alone or carries `=value` as its row says; every operand
    # carries `=value`. Any other shape is no operand, and one that opens with
    # `--` is called an option.
    let shaped = if sw.isSome: switchRows[sw.get].valued == (eq >= 0)
                 else: known.isSome and eq >= 0
    if not shaped:
      return err(usageErr(
        if arg.startsWith("--"): "unrecognized option '" & arg & "'"
        else: "unrecognized operand '" & arg & "'"))
    if sw.isSome:
      case sw.get
      of swHelp: return ok(Operands(action: aHelp))
      of swVersion: return ok(Operands(action: aVersion))
      of swAllowFixed: allowFixed = true
      of swYes: yes = true
      of swNoElevate: elevate = epDeny
      of swQueueDepth:
        let n = parseNumber(name, val, 1)
        if n.isErr: return err(n.error)
        if n.get > int64(high(Depth)):
          return err(usageErr("invalid number: " & name & "=" & val & " (must be at most " & $high(Depth) & ")"))
        queueDepth = some(Depth(n.get))
      of swTransferSize:
        let n = parseNumber(name, val, 1)
        if n.isErr: return err(n.error)
        if n.get > int64(maxTransferSize):
          return err(usageErr("number too large: " & name & "=" & val))
        transferSize = some(n.get)
      continue
    let op = known.get

    case op
    of opIf:
      if val.len == 0: return err(usageErr("if= needs a value"))
      src = val
      haveSrc = true
    of opOf:
      if val.len == 0: return err(usageErr("of= needs a value"))
      dst = val
      haveDst = true
    of opBs, opIbs, opObs:
      let n = parseNumber(name, val, 1)
      if n.isErr: return err(n.error)
      case op
      of opBs: bs = some(n.get)
      of opIbs: ibs = some(n.get)
      else: obs = some(n.get)
    of opSkip, opSeek, opCount:
      let n = parseNumber(name, val, 0)
      if n.isErr: return err(n.error)
      # GNU: a value containing 'B' (as in 1kB, 4MiB) counts bytes, not records.
      let bytes = 'B' in val
      case op
      of opSkip: (skip = n.get; skipB = bytes)
      of opSeek: (seek = n.get; seekB = bytes)
      else: (count = some(n.get); countB = bytes)
    of opIflag:
      let r = parseFlags(iflagSpec, op, val)
      if r.isErr: return err(r.error)
      iflag = iflag + r.get
    of opOflag:
      let r = parseFlags(oflagSpec, op, val)
      if r.isErr: return err(r.error)
      oflag = oflag + r.get
    of opConv:
      let r = parseFlags(convSpec, op, val)
      if r.isErr: return err(r.error)
      conv = conv + r.get
    of opStatus:
      let r = parseFlags(statusSpec, op, val)
      if r.isErr: return err(r.error)
      for s in r.get: status = some(s)

  if not haveSrc:
    return err(usageErr(missingOperand(fStdin, "if")))
  if not haveDst:
    return err(usageErr(missingOperand(fStdout, "of")))
  if cvExcl in conv and cvNocreat in conv:
    return err(usageErr("conv=excl and conv=nocreat cannot be combined"))
  if ifDirect in iflag and ifNocache in iflag or
     ofDirect in oflag and ofNocache in oflag:
    return err(usageErr("direct and nocache cannot be combined"))

  # bs overrides ibs and obs, wherever it appears.
  let inBlock = bs.get(ibs.get(defaultBlock))
  let outBlock = bs.get(obs.get(defaultBlock))
  # Counts resolve to bytes here, after every other refusal of the line, so the
  # overflow reports only when nothing else is wrong. skip and count read the
  # input unit, seek the output unit; a B in the value or the matching _bytes
  # flag makes that operand bytes.
  let srcUnit = if skipB or ifSkipBytes in iflag: 1'i64 else: inBlock
  let dstUnit = if seekB or ofSeekBytes in oflag: 1'i64 else: outBlock
  let cntUnit = if countB or ifCountBytes in iflag: 1'i64 else: inBlock
  let so = mulBytes("skip", skip, srcUnit)
  if so.isErr: return err(so.error)
  let dof = mulBytes("seek", seek, dstUnit)
  if dof.isErr: return err(dof.error)
  var bytes = none(int64)
  if count.isSome:
    # A count that parsed is clamped when its byte product passes the largest byte
    # offset: it reads to the end of any source. One past int64 never gets here:
    # parseNumber refuses it as "number too large", as GNU dd refuses a number its
    # integer type cannot hold.
    let c = mulBytes("count", count.get, cntUnit)
    bytes = some(if c.isOk: min(c.get, maxByteOffset) else: maxByteOffset)
  let ts = if transferSize.isSome: transferSize.get
           else: min(max(max(inBlock, outBlock), 1'i64 shl 20), int64(maxTransferSize))
  # The parse has refused conv=excl with conv=nocreat, so the order here decides nothing.
  let pol = CopyPolicy(disposition: if cvExcl in conv: tdCreateNew
                                    elif cvNocreat in conv: tdExisting
                                    else: tdAlways,
                       writeThrough: oflag * {ofSync, ofDsync} != {},
                       flush: conv * {cvFsync, cvFdatasync} != {},
                       srcDirect: ifDirect in iflag, dstDirect: ofDirect in oflag)
  ok(Operands(action: aCopy, copy: CopyOperands(
    src: src, dst: dst, ibs: inBlock, obs: outBlock, skipGiven: skip,
    srcOff: Pos[rSrc](so.get), dstOff: Pos[rDst](dof.get), count: bytes,
    eof: if cvNotrunc in conv: eofKeep else: eofTruncate, transferSize: TransferSize(ts),
    queueDepth: queueDepth,
    policy: pol, status: status, allowFixed: allowFixed, yes: yes,
    elevate: elevate)))

type PathOperand* = enum
  ## The operands that name a file the program opens by path: the one table
  ## the relaunch's pre-launch check reads (RFC-0009). A new path-bearing
  ## operand adds a member, and `spellingOf`'s exhaustive case then asks for its
  ## accessor.
  poIf = "if"
  poOf = "of"

func spellingOf*(c: CopyOperands; p: PathOperand): string =
  ## The spelling typed for the operand.
  case p
  of poIf: c.src
  of poOf: c.dst

func pathOperands*(c: CopyOperands): seq[string] =
  ## The spellings of every path-bearing operand, in table order.
  result = @[]
  for p in PathOperand: result.add spellingOf(c, p)

func toPlanRequest*(c: CopyOperands): PlanRequest =
  ## The plan's view of a resolved copy.
  PlanRequest(srcOff: c.srcOff, dstOff: c.dstOff, count: c.count, eof: c.eof,
              transferSize: c.transferSize)
