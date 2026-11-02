## The Trace contract (RFC-0001 Trace): the `open` line is formatted from an
## endpoint's description of itself, keys in a fixed order, evidence last and
## only on devices. Pure: no process, no files.

import std/[options, strutils, unittest]
import windd/[endpoint, errors, nullendpoint, probetypes, trace]

# The words the trace contract names, keyed by member: a typo in an enum's string
# is seen here, and an array keyed by the enum cannot omit a new member.
const
  kindWords: array[ObjectKind, string] = [
    obFile: "file", obDirectory: "directory", obStorageDevice: "device",
    obNull: "null", obPipe: "pipe", obCharDevice: "char", obAbsent: "absent"]
  roleWords: array[Role, string] = [rSrc: "src", rDst: "dst"]
  sourceWords: array[IdSource, string] = [idFileId: "fileid", idIndex: "index"]

suite "enum strings are the trace words":
  test "every ObjectKind prints its probe kind word":
    for k in ObjectKind:
      check $k == kindWords[k]
      check probeLine(rSrc, Probed(kind: k)) ==
        "probe role=src kind=" & kindWords[k] & " devtype=0x00"
  test "every Role prints its trace word and has a prose noun":
    for r in Role:
      check $r == roleWords[r]
      check flushLine(r) == "flush role=" & roleWords[r]
    check roleNoun == ["source", "target"]
  test "every IdSource prints the id word of the open line":
    for s in IdSource:
      check $s == sourceWords[s]
      let i = OpenInfo(role: rSrc, spelling: "a", kind: ekFile,
                       identity: known(FileIdentity(volume: 1, source: s)))
      check openLine(i).endsWith(" id=" & sourceWords[s])

proc fileId(source: IdSource): Identity =
  known(FileIdentity(volume: 1, source: source))

suite "open line from OpenInfo":
  test "a file line carries id, buffered and no evidence":
    let i = OpenInfo(role: rSrc, spelling: "a.bin", kind: ekFile,
                     geo: Geometry(unit: 512, maxTransfer: 4294966784'i64.int),
                     mode: 0x08, attrs: 0x20, identity: fileId(idFileId))
    check openLine(i) == "open role=src endpoint=a.bin kind=file unit=512 " &
      "maxxfer=4294966784 mode=0x00000008 attrs=0x00000020 buffered=0 id=fileid"
  test "a buffered index-sourced target":
    let i = OpenInfo(role: rDst, spelling: "b", kind: ekFile,
                     geo: Geometry(unit: 512, maxTransfer: 512),
                     buffered: true, identity: fileId(idIndex))
    check "role=dst" in openLine(i)
    check "buffered=1 id=index" in openLine(i)
  test "a device line ends with evidence":
    let i = OpenInfo(role: rSrc, spelling: "vol:C", kind: ekVolume,
                     geo: Geometry(unit: 4096, maxTransfer: 65536),
                     evidence: some(evExtents))
    check openLine(i).endsWith(" buffered=0 id=none evidence=extents")
    check " kind=volume " in openLine(i)

suite "endpoints describe themselves":
  test "nul reports kind=null, its spelling and no identity":
    let n = newNullEndpoint(4096, "nul")
    check openLine(n.facts) == "open role=dst endpoint=nul kind=null unit=4096 " &
      "maxxfer=" & $int.high & " mode=0x00000000 attrs=0x00000000 buffered=0 id=none"
