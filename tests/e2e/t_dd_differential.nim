## RFC-0002 s0c gate: the GNU dd differential, replayed. tests/host/dd_differential.ps1
## ran the same operands through GNU dd (Git for Windows, coreutils 8.32) on
## temporary files and wrote each case with GNU's outcome to
## tests/fuzz/dd_differential.corpus. Here each case's source and target are
## regenerated from their (size, seed) and windd runs the operands; the success
## class and the target afterwards (present, length, SHA-1) must match GNU's.
##
## A case the deviation table below claims is held to what the table says
## instead: a refused spelling exits 1 and leaves the target alone; a parse
## that GNU 8.32 reads differently, or a target GNU 8.32 handles differently,
## must match the GNU-documented model windd implements (the pure oracle below,
## over windd's operand resolution, except that the refused spellings are a
## literal list and a B-suffixed skip, seek or count is read from a hand-written
## table, so neither deviation takes its oracle from windd's own parse). Every table entry cites where the
## docs state the behaviour, and every entry must be hit by the corpus, so a
## stale entry fails. A difference no entry claims is a failure: a windd bug,
## or a deviation nobody wrote down.
##
## Regenerate the corpus (host, unelevated, GNU dd on PATH through Git for
## Windows): pwsh -NoProfile -File tests/host/dd_differential.ps1 -Write
##
## Trap: unittest's `check` inside a helper does not fail the test; the helpers
## return values and the test body checks them.

import std/[algorithm, options, os, sequtils, strutils, tables, unittest]
import std/sha1
import vendor/results
import windd/[operands, plan, probetypes]
import ../support/[scratch, spawn]

const corpusPath = currentSourcePath().parentDir.parentDir / "fuzz" / "dd_differential.corpus"

let exe = getEnv("WINDD_EXE")

# ---- xorshift32: the one generator both halves implement -------------------

proc bytes(size: int; seed: uint32): string =
  ## The same stream as Get-Bytes in dd_differential.ps1: xorshift32 seeded with
  ## `seed xor 2654435769` (1 when that is 0), four little-endian bytes a step.
  var s = seed xor 2654435769'u32
  if s == 0: s = 1
  result = newString(size)
  var i = 0
  while i < size:
    s = s xor (s shl 13)
    s = s xor (s shr 17)
    s = s xor (s shl 5)
    let n = min(4, size - i)
    for k in 0 ..< n:
      result[i + k] = char((s shr (8 * k)) and 0xFF)
    i += n

proc sha1Hex(s: string): string = ($secureHash(s)).toLowerAscii

# ---- the corpus ---------------------------------------------------------------

type
  Spec = object
    ## A file: absent, or `size` bytes of `bytes(size, seed)`.
    present: bool
    size: int
    seed: uint32
  Outcome = object
    ## A target after a run: absent, or its length and SHA-1.
    present: bool
    len: int
    sha1: string
  Case = object
    id: int
    src, dst: Spec
    args: seq[string]
    gnuOk: bool
    gnuExit: int
    gnuOut: Outcome
  Corpus = object
    prngCheck: tuple[size: int; seed: uint32; sha1: string]
    cases: seq[Case]

proc parseSpec(s: string): Spec =
  if s == "-": return Spec(present: false)
  let parts = s.split(':')
  Spec(present: true, size: parseInt(parts[0]), seed: uint32(parseBiggestUInt(parts[1])))

proc parseOutcome(s: string): Outcome =
  if s == "-": return Outcome(present: false)
  let parts = s.split(':')
  Outcome(present: true, len: parseInt(parts[0]), sha1: parts[1])

proc `$`(o: Outcome): string =
  if o.present: $o.len & ":" & o.sha1 else: "-"

proc readCorpus(path: string): Corpus =
  for line in readFile(path).splitLines:
    if line.len == 0: continue
    if line.startsWith("# prng-check:"):
      var t: Table[string, string]
      for kv in line["# prng-check:".len .. ^1].strip.split(' '):
        let eq = kv.find('=')
        t[kv[0 ..< eq]] = kv[eq + 1 .. ^1]
      result.prngCheck = (parseInt(t["size"]), uint32(parseBiggestUInt(t["seed"])), t["sha1"])
      continue
    if line.startsWith("#"): continue
    var t: Table[string, string]
    for kv in line.split('\t'):
      let eq = kv.find('=')
      t[kv[0 ..< eq]] = kv[eq + 1 .. ^1]
    result.cases.add Case(id: parseInt(t["id"]), src: parseSpec(t["src"]), dst: parseSpec(t["dst"]),
                          args: t["args"].split(' ').filterIt(it.len > 0),
                          gnuOk: t["gnu"] == "ok", gnuExit: parseInt(t["exit"]),
                          gnuOut: parseOutcome(t["out"]))

# ---- the GNU-documented model windd implements --------------------------------

type ModelOps = object
  ## The operands the oracle reads, in bytes.
  srcOff, dstOff: int64
  count: Option[int64]
  eof: EofPolicy

let bSuffixBytes = {
  # Operand text (the part after `skip=`, `seek=` or `count=`) to the bytes it
  # names, written by hand from GNU coreutils parse_integer: a value with a B
  # counts bytes, and `kB` is 1000 where `K` is 1024. The B spellings the
  # generator in tests/host/dd_differential.ps1 produces ($offsets and $counts:
  # 512B and 1kB), plus the other forms the rule covers.
  "512B": 512'i64,
  "1B": 1'i64,
  "1kB": 1000'i64,
  "2kB": 2000'i64,
  "1KB": 1000'i64,
  "1KiB": 1024'i64,
  "2KiB": 2048'i64,
  "1MB": 1_000_000'i64,
  "1MiB": 1_048_576'i64}.toTable

proc modelOps(args: seq[string]; ops: CopyOperands): ModelOps =
  ## windd's resolution of everything but a B-suffixed skip, seek or count; those
  ## come from `bSuffixBytes` by operand text, so a wrong multiplier in windd's
  ## parser shows as a disagreement. The last occurrence of an operand wins.
  result = ModelOps(srcOff: int64(ops.srcOff), dstOff: int64(ops.dstOff),
                    count: ops.count, eof: ops.eof)
  for a in args:
    for name in ["skip=", "seek=", "count="]:
      if a.startsWith(name) and 'B' in a:
        let text = a[name.len .. ^1]
        doAssert text in bSuffixBytes, "no hand-written byte value for " & a
        let v = bSuffixBytes[text]
        case name
        of "skip=": result.srcOff = v
        of "seek=": result.dstOff = v
        else: result.count = some(v)

proc oracle(old: Option[string]; src: string; c: ModelOps): string =
  ## What the target holds after the copy, by the documented semantics
  ## (RFC-0001 "Length of the target"): a copy of `count` bytes (or to the
  ## source's end) from `skip` to `seek`; the default cuts the target at the seek
  ## offset before the write (bytes below it kept, a gap zero-filled), notrunc
  ## never shortens it. The same oracle as tests/e2e/t_copy_edges.nim, over
  ## windd's own operand resolution.
  let s = int(c.srcOff)
  let d = int(c.dstOff)
  let cnt = if c.count.isSome: int(min(c.count.get, int64(high(int32)))) else: high(int)
  let l = max(0, min(cnt, src.len - s))
  let o = old.get("")
  let payload = if l > 0: src[s ..< s + l] else: ""
  if c.eof == eofKeep:
    if l == 0: return o
    result = o
    if result.len < d + l: result.setLen(d + l)
    for i in 0 ..< l: result[d + i] = payload[i]
  else:
    result = o[0 ..< min(o.len, d)]
    if result.len < d: result.setLen(d)
    result.add payload

# ---- documented deviations ------------------------------------------------------

type
  DeviationKind = enum
    dvRefused   ## windd refuses the spelling with exit 1 and leaves the target alone
    dvModel     ## GNU 8.32 reads or handles the case differently; windd must match the model
  Deviation = object
    name: string
    kind: DeviationKind
    cite: string
    applies: proc(c: Case; ops: Option[CopyOperands]): bool

proc flagMembers(arg: string): seq[string] =
  ## `conv=a,b` -> @["conv=a", "conv=b"]; other operands unchanged.
  let eq = arg.find('=')
  if eq < 0: return @[arg]
  let name = arg[0 ..< eq]
  if name notin ["conv", "iflag", "oflag", "status"]: return @[arg]
  arg[eq + 1 .. ^1].split(',').mapIt(name & "=" & it)

const refusedFlags = [
  # The spellings the "refused spelling" deviation covers, written out here and
  # not read from windd: src/windd/help.nim notSupportedText (`windd --help`,
  # "Not supported (refused with exit 1)"), which names conv=noerror and
  # conv=sync (RFC-0005), conv=sparse (RFC-0006), the data conversions
  # ascii, ebcdic, ibm, block, unblock, lcase, ucase and swab, and oflag=append
  # (out of scope). A test below holds windd's table to this list.
  "conv=noerror", "conv=sync", "conv=sparse", "conv=ascii", "conv=ebcdic",
  "conv=ibm", "conv=block", "conv=unblock", "conv=lcase", "conv=ucase",
  "conv=swab", "oflag=append"]

let deviations = @[
  Deviation(name: "refused spelling", kind: dvRefused,
    cite: "src/windd/help.nim notSupportedText (`windd --help`, \"Not supported (refused with exit 1)\"): " &
          "conv=noerror, conv=sync (RFC-0005), conv=sparse (RFC-0006), conv=ascii, ebcdic, ibm, block, " &
          "unblock, lcase, ucase, swab and oflag=append (out of scope). GNU dd performs them.",
    applies: proc(c: Case; ops: Option[CopyOperands]): bool =
      c.args.mapIt(flagMembers(it)).concat.anyIt(it in refusedFlags)),
  Deviation(name: "B suffix on skip, seek or count", kind: dvModel,
    cite: "src/windd/help.nim Sizes paragraph (\"A skip, seek or count that carries a B suffix counts bytes\") " &
          "and src/windd/operands.nim (GNU coreutils parse_integer: a bare trailing B is accepted). " &
          "GNU dd 8.32 reads `skip=1kB` as 1000 blocks and refuses `512B` as an invalid number.",
    applies: proc(c: Case; ops: Option[CopyOperands]): bool =
      c.args.anyIt((it.startsWith("skip=") or it.startsWith("seek=") or it.startsWith("count=")) and
                   'B' in it)),
  Deviation(name: "byte seek below obs", kind: dvModel,
    cite: "docs/rfc/0001-copy-engine.md \"Length of the target\" (truncate mode cuts the target at the " &
          "seek offset before the first write, bytes below it kept, ftruncate(seek) even when count=0) " &
          "and its s5 row. GNU dd 8.32 opens the target O_TRUNC when the seek has no whole obs block " &
          "(src/dd.c: `seek_records || C_NOTRUNC ? 0 : O_TRUNC`) and ftruncates only for seek_records != 0, " &
          "so a byte seek below obs zero-fills the bytes below the offset and, when nothing is written, " &
          "leaves the target empty instead of ending at the offset.",
    applies: proc(c: Case; ops: Option[CopyOperands]): bool =
      ops.isSome and ops.get.eof == eofTruncate and
        int64(ops.get.dstOff) > 0 and int64(ops.get.dstOff) < ops.get.obs)]

# ---- running one case -----------------------------------------------------------

let dir = scratchDir("windd_s0c", "dddiff")
let srcPath = dir / "src.bin"
let dstPath = dir / "dst.bin"

proc place(path: string; spec: Spec) =
  if fileExists(path): removeFile(path)
  if spec.present: writeFile(path, bytes(spec.size, spec.seed))

proc outcomeOf(path: string): Outcome =
  if not fileExists(path): return Outcome(present: false)
  let data = readFile(path)
  Outcome(present: true, len: data.len, sha1: sha1Hex(data))

proc outcomeOfBytes(data: string): Outcome =
  Outcome(present: true, len: data.len, sha1: sha1Hex(data))

proc setupFails(c: Case; ops: CopyOperands): bool =
  ## A copy the model says cannot start: no source, conv=excl onto a present
  ## target, conv=nocreat onto an absent one.
  (not c.src.present) or
    (ops.policy.disposition == tdCreateNew and c.dst.present) or
    (ops.policy.disposition == tdExisting and not c.dst.present)

proc describe(c: Case): string =
  "id=" & $c.id & " src=" & (if c.src.present: $c.src.size & ":" & $c.src.seed else: "-") &
    " dst=" & (if c.dst.present: $c.dst.size & ":" & $c.dst.seed else: "-") &
    " args=[" & c.args.join(" ") & "] gnu exit=" & $c.gnuExit & " out=" & $c.gnuOut

proc replay(c: Case; hits: var CountTable[string]): string =
  ## "" when the case holds, else why not.
  place(srcPath, c.src)
  place(dstPath, c.dst)
  let before = outcomeOf(dstPath)
  let parsed = parse(@["if=" & srcPath, "of=" & dstPath] & c.args)
  let ops = if parsed.isOk and parsed.get.action == aCopy: some(parsed.get.copy)
            else: none(CopyOperands)
  let r = runWindd(exe, @["if=" & srcPath, "of=" & dstPath] & c.args, merge = true)
  let after = outcomeOf(dstPath)
  let said = r.output.splitLines.filterIt("windd:" in it).join(" | ")
  var claimed = none(Deviation)
  for d in deviations:
    if d.applies(c, ops):
      claimed = some(d)
      break
  if claimed.isNone:
    if (r.code == 0) != c.gnuOk:
      return describe(c) & ": windd exit " & $r.code & " (" & said & ") but GNU " &
        (if c.gnuOk: "succeeded" else: "failed")
    if after != c.gnuOut:
      return describe(c) & ": windd left " & $after & ", GNU left " & $c.gnuOut
    return ""
  let d = claimed.get
  hits.inc d.name
  case d.kind
  of dvRefused:
    if r.code != 1:
      return describe(c) & ": a refused spelling, but windd exited " & $r.code & " (" & said & ")"
    if after != before:
      return describe(c) & ": a refused spelling, but windd changed the target to " & $after
  of dvModel:
    if ops.isNone:
      return describe(c) & ": claimed by \"" & d.name & "\" but windd's parser refused the line"
    if setupFails(c, ops.get):
      if r.code == 0:
        return describe(c) & ": the model says the copy cannot start, but windd succeeded"
      if after != before:
        return describe(c) & ": the copy could not start, but windd changed the target to " & $after
    else:
      if r.code != 0:
        return describe(c) & ": claimed by \"" & d.name & "\" but windd exited " & $r.code & " (" & said & ")"
      let old = if c.dst.present: some(bytes(c.dst.size, c.dst.seed)) else: none(string)
      let want = outcomeOfBytes(oracle(old, bytes(c.src.size, c.src.seed), modelOps(c.args, ops.get)))
      if after != want:
        return describe(c) & ": claimed by \"" & d.name & "\" but windd left " & $after &
          ", the model says " & $want
  ""

# ---- the gate --------------------------------------------------------------------

suite "dd differential: the corpus replayed against windd":
  let corpus = readCorpus(corpusPath)

  test "WINDD_EXE names a built exe":
    check exe.len > 0 and fileExists(exe)

  test "the corpus is a few hundred cases with both outcomes":
    check corpus.cases.len >= 200
    check corpus.cases.anyIt(it.gnuOk) and corpus.cases.anyIt(not it.gnuOk)

  test "the refused-spelling model is windd's table, no more and no less":
    check sorted(@refusedFlags) == sorted(refusedSpellings())

  test "both halves generate the same bytes":
    check corpus.prngCheck.sha1.len == 40
    check sha1Hex(bytes(corpus.prngCheck.size, corpus.prngCheck.seed)) == corpus.prngCheck.sha1

  test "every case matches GNU or a documented deviation":
    var hits: CountTable[string]
    var failures: seq[string]
    for c in corpus.cases:
      let why = replay(c, hits)
      if why.len > 0: failures.add why
    for f in failures: echo "  ", f
    check failures.len == 0
    for d in deviations:
      checkpoint "deviation never hit: " & d.name & " (" & d.cite & ")"
      check hits[d.name] > 0
    echo "  cases: ", corpus.cases.len, "; deviations hit: ", hits
