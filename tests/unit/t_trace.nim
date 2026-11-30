## The Trace contract (RFC-0001 Trace): the `open` line is formatted from an
## endpoint's description of itself, keys in a fixed order, evidence last and
## only on devices. `render` is pure; the one file read is the RFC-0001 kind list.

import std/[options, os, sequtils, strutils, unittest]
import windd/[devdesc, endpoint, errors, inventory, nullendpoint, openinfo, plan, probetypes, stopkind, sysfacts, trace, uac, win32types]
import ../support/trace_parse

# The words the trace contract names, keyed by member: a typo in an enum's string
# is seen here, and an array keyed by the enum cannot omit a new member.
const
  kindWords: array[ObjectKind, string] = [
    obFile: "file", obDirectory: "directory", obStorageDevice: "device",
    obNull: "null", obPipe: "pipe", obCharDevice: "char", obAbsent: "absent"]
  roleWords: array[Role, string] = [rSrc: "src", rDst: "dst"]
  sourceWords: array[IdSource, string] = [idFileId: "fileid", idIndex: "index"]

func probeEv(role: Role; p: Probed): TraceEvent =
  TraceEvent(kind: teProbe, probeRole: role, probed: p)
func openEv(i: OpenInfo): TraceEvent = TraceEvent(kind: teOpen, info: i)

suite "the probe line's device number":
  func devEv(dn: Option[DeviceNumber]): TraceEvent =
    probeEv(rDst, Probed(kind: obStorageDevice, deviceType: 7, deviceNumber: dn))
  test "a device probe carries devnum= after devtype=, the disk number the guard joins on":
    check render(devEv(some(DeviceNumber(deviceType: 7, deviceNumber: 3)))) ==
      "probe role=dst kind=device devtype=0x07 devnum=3"
  test "a device number that was not read, or is not a disk's, is devnum=none":
    check render(devEv(none(DeviceNumber))).endsWith(" devnum=none")
    check render(devEv(some(DeviceNumber(deviceType: 2, deviceNumber: 3)))).endsWith(" devnum=none")
  test "only a device probe has the key":
    for k in ObjectKind:
      if k != obStorageDevice:
        check "devnum" notin render(probeEv(rSrc, Probed(kind: k)))
  test "the pin is not on the line":
    let p = Probed(kind: obStorageDevice, deviceType: 7,
                   pin: some(DiskPin(identity: DiskIdentity(kind: dikRaw), serial: "S", size: 1)))
    check "pin" notin render(probeEv(rDst, p)) and "raw" notin render(probeEv(rDst, p))

suite "enum strings are the trace words":
  test "every ObjectKind prints its probe kind word":
    for k in ObjectKind:
      check $k == kindWords[k]
      check render(probeEv(rSrc, Probed(kind: k))).startsWith(
        "probe role=src kind=" & kindWords[k] & " devtype=0x00")
  test "every Role prints its trace word and has a prose noun":
    for r in Role:
      check $r == roleWords[r]
      check render(TraceEvent(kind: teFlush, flushRole: r)) == "flush role=" & roleWords[r] & " ns=0"
    check roleNoun == ["source", "target"]
  test "every IdSource prints the id word of the open line":
    for s in IdSource:
      check $s == sourceWords[s]
      let i = OpenInfo(role: rSrc, spelling: "a", kind: ekFile,
                       identity: known(FileIdentity(volume: 1, source: s)))
      check (" id=" & sourceWords[s] & " ") in render(openEv(i)) & " "

proc fileId(source: IdSource): Identity =
  known(FileIdentity(volume: 1, source: source))

suite "open line from OpenInfo":
  test "a file line carries id, buffered and no evidence":
    let i = OpenInfo(role: rSrc, spelling: "a.bin", kind: ekFile,
                     geo: Geometry(unit: Unit(512), maxTransfer: boundedBytes(4294966784'i64.int)),
                     mode: 0x08, attrs: 0x20, identity: fileId(idFileId))
    let r = parseTraceLine(render(openEv(i)))
    check r.keys == @["role", "endpoint", "kind", "unit", "maxxfer", "mode", "attrs",
                      "buffered", "id", "place", "bus"]
    check r.get("endpoint") == "a.bin"
    check r.get("unit") == "512"
    check r.get("maxxfer") == "4294966784"
    check r.get("mode") == "0x00000008"
    check r.get("attrs") == "0x00000020"
    check r.get("buffered") == "0"
    check r.get("id") == "fileid"
    check r.get("place") == "unread"
    check r.get("bus") == "unknown"
  test "a buffered index-sourced target":
    let i = OpenInfo(role: rDst, spelling: "b", kind: ekFile,
                     geo: Geometry(unit: Unit(512), maxTransfer: boundedBytes(512)),
                     buffered: true, identity: fileId(idIndex))
    check "role=dst" in render(openEv(i))
    check "buffered=1 id=index" in render(openEv(i))
  test "a device line ends with evidence":
    let i = OpenInfo(role: rSrc, spelling: "vol:C", kind: ekVolume,
                     geo: Geometry(unit: Unit(4096), maxTransfer: boundedBytes(65536)),
                     evidence: some(evExtents))
    check render(openEv(i)).endsWith(" buffered=0 id=none place=unread bus=unknown evidence=extents")
    check " kind=volume " in render(openEv(i))

suite "the source's place":
  proc srcLine(p: Place): string =
    render(openEv(OpenInfo(role: rSrc, spelling: "a", kind: ekFile, place: p)))
  test "the source line carries place before evidence, in the words of Place":
    check srcLine(Place(kind: spDisk, disk: 3)).endsWith(" id=none place=disk:3 bus=unknown")
    check srcLine(Place(kind: spNone)).endsWith(" place=none bus=unknown")
    check srcLine(Place(kind: spFile, device: "dev")).endsWith(" place=dev bus=unknown")
    check srcLine(Place()).endsWith(" place=unread bus=unknown")
    let d = render(openEv(OpenInfo(role: rSrc, spelling: "v", kind: ekDisk,
                                    place: Place(kind: spDisk, disk: 1), evidence: some(evHint))))
    check d.endsWith(" place=disk:1 bus=unknown evidence=hint")
  test "the target line has no place":
    check "place=" notin render(openEv(OpenInfo(role: rDst, spelling: "b", kind: ekFile)))

suite "endpoints describe themselves":
  test "nul reports kind=null, its spelling and no identity":
    let n = newNullEndpoint(Unit(4096), "nul")
    let r = parseTraceLine(render(openEv(n.facts)))
    check r.get("role") == "dst"
    check r.get("endpoint") == "nul"
    check r.get("kind") == "null"
    check r.get("unit") == "4096"
    check r.get("maxxfer") == "9223372036854775807"
    check r.get("id") == "none"
    check r.get("bus") == "unknown"
    check not r.has("evidence")

suite "values with whitespace are quoted (amends RFC-0001 Trace)":
  proc openOf(spelling: string): string =
    render(openEv(OpenInfo(role: rDst, spelling: spelling, kind: ekFile,
                           geo: Geometry(unit: Unit(512), maxTransfer: boundedBytes(512)))))
  test "a spelling with a space is wrapped in quotes":
    check openOf("my file.bin").startsWith("open role=dst endpoint=\"my file.bin\" kind=file ")
  test "a spelling with a tab or a quote is wrapped, the quote doubled":
    check openOf("a\tb").startsWith("open role=dst endpoint=\"a\tb\" ")
    check openOf("a\"b").startsWith("open role=dst endpoint=\"a\"\"b\" ")
  test "a spelling without whitespace is as it was, backslashes included":
    check openOf("C:\\dir\\f.bin").startsWith("open role=dst endpoint=C:\\dir\\f.bin kind=file ")
  test "what is rendered reads back to the spelling":
    for sp in ["my file.bin", "C:\\my dir\\a \"b\" c.bin", "x=y z", "plain"]:
      let r = parseTraceLine(openOf(sp))
      check r.get("endpoint") == sp
      check r.get("kind") == "file"

suite "the other events":
  test "xfer, flush and fault lines":
    let x = parseTraceLine(render(pipelineXfer(65536, 1, 1, 3, prExtend)))
    check x.event == "xfer"
    check x.keys == @["size", "rdepth", "wdepth", "asked", "slots", "exec", "prep"]
    check x.get("size") == "65536"
    check x.get("rdepth") == "1"
    check x.get("wdepth") == "1"
    check x.get("asked") == "none"
    check x.get("slots") == "3"
    check x.get("exec") == "pipeline"
    check x.get("prep") == "extend"
    check render(TraceEvent(kind: teFlush, flushRole: rDst)) == "flush role=dst ns=0"
    check render(TraceEvent(kind: teFault, fault: "hang", state: "pending")) ==
      "fault hang pending"
    check render(TraceEvent(kind: teFault, fault: "overflowdefect",
                            state: "wrapped to -5")) == "fault overflowdefect wrapped to -5"
  test "prep has four words and asked renders a number when the user gave one":
    for (p, w) in [(prExtend, "extend"), (prRewrite, "rewrite"), (prDevice, "device"),
                   (prNull, "null")]:
      check parseTraceLine(render(pipelineXfer(1, 1, 1, 3, p))).get("prep") == w
    var ev = pipelineXfer(1, 1, 1, 3, prNull)
    ev.asked = some(4)
    check parseTraceLine(render(ev)).get("asked") == "4"
  test "prep follows the target, the eof policy and the planned final length":
    check prepFor(ekNull, eofTruncate, false, 5, 0) == prNull
    check prepFor(ekDisk, eofTruncate, false, 5, 9) == prDevice
    check prepFor(ekVolume, eofKeep, false, 5, 9) == prDevice
    check prepFor(ekFile, eofTruncate, true, 0, 0) == prExtend   # a new file, even an empty one
    check prepFor(ekFile, eofKeep, false, 9, 9) == prRewrite
    check prepFor(ekFile, eofKeep, false, 4, 9) == prRewrite
    check prepFor(ekFile, eofKeep, false, 10, 9) == prExtend
  test "a truncating overwrite is extended whatever the old length: the engine cuts the target first":
    check prepFor(ekFile, eofTruncate, false, 4, 9) == prExtend
    check prepFor(ekFile, eofTruncate, false, 9, 9) == prExtend
    check prepFor(ekFile, eofTruncate, false, 10, 9) == prExtend
  test "the done line closes the loop: bytes, nanoseconds and each side's mode":
    let d = parseTraceLine(render(TraceEvent(kind: teDone, doneIn: 7, doneOut: 5, doneNs: 123)))
    check d.event == "done"
    check d.keys == @["bytesIn", "bytesOut", "ns", "srcmode", "dstmode"]
    check d.get("bytesIn") == "7"
    check d.get("bytesOut") == "5"
    check d.get("ns") == "123"
    check d.get("srcmode") == "none"
    check d.get("dstmode") == "none"
  test "the lock-sequence lines: key=value, the volume GUID path bare":
    const v = r"\\?\Volume{8f3a1c2e-0000-4000-8000-000000000001}\"
    check render(TraceEvent(kind: teLock, lockVol: v, lockDisk: 3, attempt: 2)) ==
      "lock vol=" & v & " disk=3 attempt=2"
    check render(TraceEvent(kind: teDismount, dismountVol: v)) == "dismount vol=" & v
    check render(TraceEvent(kind: teVerify)) == "verify"
    check render(TraceEvent(kind: teUpdate, updateDisk: 3)) == "update disk=3"
    check render(TraceEvent(kind: teUnlock, unlockVol: v)) == "unlock vol=" & v
    let r = parseTraceLine(render(TraceEvent(kind: teLock, lockVol: v, lockDisk: 3, attempt: 2)))
    check r.event == "lock"
    check r.keys == @["vol", "disk", "attempt"]
    check r.get("vol") == v
  test "the holders line (s14): the busy volume and the walk's six counts, in order":
    const v = r"\\?\Volume{8f3a1c2e-0000-4000-8000-000000000001}\"
    let ev = TraceEvent(kind: teHolders, holdersVol: v, found: 2, uninspectable: 168, stalled: 1,
                        visited: 21000, named: 6500, outOfTime: true)
    check render(ev) == "holders vol=" & v & " found=2 uninspectable=168 stalled=1 visited=21000 named=6500 outoftime=1"
    let r = parseTraceLine(render(ev))
    check r.event == "holders"
    check r.keys == @["vol", "found", "uninspectable", "stalled", "visited", "named", "outoftime"]
    check r.get("found") == "2"
  test "the drained line (s18): an error that arrived after the ending was decided":
    let e = WinddError(op: opWrite, role: rDst, at: 131072,
                       cause: win32Cause(Win32Code(87), "The parameter is incorrect."))
    let line = render(TraceEvent(kind: teDrained, drainedErr: e))
    check line == "drained op=write role=dst at=131072 why=" & traceValue($e.cause)
    let r = parseTraceLine(line)
    check r.event == "drained"
    check r.keys == @["op", "role", "at", "why"]
    check r.get("op") == "write"
    check r.get("at") == "131072"
    check r.get("why") == $e.cause
  test "the awake line (s26): ok, or the first failed step and its Win32 code":
    check render(TraceEvent(kind: teAwake, awakeOk: true)) == "awake ok"
    let line = render(TraceEvent(kind: teAwake, awakeOk: false, awakeStep: awSystem,
                                 awakeCode: 5))
    check line == "awake err=5 step=system"
    let r = parseTraceLine(line)
    check r.event == "awake"
    check r.keys == @["err", "step"]
    check render(TraceEvent(kind: teAwake, awakeStep: awCreate, awakeCode: 87)) ==
          "awake err=87 step=create"
  test "the elevate line (RFC-0009 B8): the verdict and the reason, one word per Denied":
    const words: array[Denied, string] = [
      dnySwitch: "switch", dnyNoConsole: "no-console",
      dnyNoDesktop: "no-desktop", dnyRelaunched: "relaunched"]
    for why in Denied:
      let line = render(TraceEvent(kind: teElevate, deniedWhy: why))
      check line == "elevate verdict=denied why=" & words[why]
      let r = parseTraceLine(line)
      check r.event == "elevate"
      check r.keys == @["verdict", "why"]
      check r.get("verdict") == "denied"
      check r.get("why") == words[why]
  test "the stop line (RFC-0009 B4): the source of the child's stop, one word each":
    for (via, word) in [(svConsole, "console"), (svParentEvent, "parent-event"),
                        (svParentDeath, "parent-death")]:
      let line = render(TraceEvent(kind: teStop, stopVia: via))
      check line == "stop via=" & word
      let r = parseTraceLine(line)
      check r.event == "stop"
      check r.keys == @["via"]
      check r.get("via") == word
  test "the system line: the facts in a fixed key order, parsed by the one reader":
    let f = SystemFacts(system: some("\\Device\\HarddiskVolume3"), boot: some("\\Device\\HarddiskVolume1"),
                        pagefiles: some(@["\\Device\\HarddiskVolume3"]), dump: some(none(string)))
    let line = render(TraceEvent(kind: teSystem, facts: f))
    check line == "system system=\\Device\\HarddiskVolume3 boot=\\Device\\HarddiskVolume1 " &
      "pagefiles=\\Device\\HarddiskVolume3 dump=none host=unread"
    let r = parseTraceLine(line)
    check r.event == "system"
    check r.keys == @["system", "boot", "pagefiles", "dump", "host"]
    check r.get("host") == "unread"

suite "the trace parser":
  test "an open line reads into ordered keys":
    let r = parseTraceLine("open role=src endpoint=a.bin kind=file unit=512")
    check r.event == "open"
    check r.keys == @["role", "endpoint", "kind", "unit"]
    check r.get("endpoint") == "a.bin"
    check r.get("unit") == "512"
    check r.has("kind")
  test "an absent key is empty and not present":
    let r = parseTraceLine("xfer size=4096")
    check r.get("evidence") == ""
    check not r.has("evidence")
  test "a value holding = keeps everything after the first":
    let r = parseTraceLine("open role=dst endpoint=a=b.bin kind=file")
    check r.get("endpoint") == "a=b.bin"
    check r.get("kind") == "file"
  test "a quoted value holding a space reads as one value":
    let r = parseTraceLine("open role=dst endpoint=\"my file.bin\" kind=file")
    check r.get("endpoint") == "my file.bin"
    check r.keys == @["role", "endpoint", "kind"]
    check r.get("kind") == "file"
  test "inside quotes a doubled quote is one quote, and a backslash is itself":
    let r = parseTraceLine("open role=dst endpoint=\"C:\\a \"\"b\"\".bin\" kind=file")
    check r.get("endpoint") == "C:\\a \"b\".bin"
    check r.get("kind") == "file"
  test "an unquoted value still ends at whitespace":
    let r = parseTraceLine("open role=dst endpoint=C:\\dir\\f.bin kind=file")
    check r.get("endpoint") == "C:\\dir\\f.bin"
  test "a rendered line reads back to the fields it was built from":
    let line = render(TraceEvent(kind: teOpen, info: OpenInfo(
      role: rDst, spelling: "x=y", kind: ekFile, geo: Geometry(unit: Unit(512), maxTransfer: boundedBytes(512)),
      evidence: some(evHint))))
    let r = parseTraceLine(line)
    check r.get("endpoint") == "x=y"
    check r.keys[^1] == "evidence"
    check r.get("evidence") == "hint"

proc rfcTraceKinds(): seq[string] =
  ## The kind words of the `probe` line in RFC-0001's Trace contract.
  let dir = currentSourcePath().parentDir.parentDir.parentDir / "docs" / "rfc"
  for f in walkFiles(dir / "0001-*.md"):
    if f.endsWith(".handoff.md"): continue
    for line in readFile(f).splitLines:
      if line.startsWith("probe role="):
        return parseTraceLine(line).get("kind").split('|')

proc rfcOpenWords(key: string): seq[string] =
  ## The `|` words after `key=` across the `open` lines of RFC-0001's Trace contract.
  let dir = currentSourcePath().parentDir.parentDir.parentDir / "docs" / "rfc"
  for f in walkFiles(dir / "0001-*.md"):
    if f.endsWith(".handoff.md"): continue
    for line in readFile(f).splitLines:
      if line.startsWith("open role="):
        let r = parseTraceLine(line)
        if key in r.keys:
          for w in r.get(key).split('|'):
            if w notin result: result.add w

suite "RFC-0001 open line word lists":
  test "kind names exactly the members of EndpointKind":
    let doc = rfcOpenWords("kind")
    check doc.len > 0
    for k in EndpointKind:
      check $k in doc
    for w in doc:
      check w in EndpointKind.mapIt($it)
  test "evidence names exactly the members of Evidence":
    let doc = rfcOpenWords("evidence")
    check doc.len > 0
    for e in Evidence:
      check $e in doc
    for w in doc:
      check w in Evidence.mapIt($it)

suite "RFC-0001 Trace kind list":
  test "it names exactly the members of ObjectKind":
    let doc = rfcTraceKinds()
    check doc.len > 0
    for k in ObjectKind:
      check $k in doc
    for w in doc:
      check w in ObjectKind.mapIt($it)
