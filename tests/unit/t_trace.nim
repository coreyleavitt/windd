## The Trace contract (RFC-0001 Trace): the `open` line is formatted from an
## endpoint's description of itself, keys in a fixed order, evidence last and
## only on devices. Pure: no process, no files except the tracer's own.

import std/[options, os, strutils, unittest]
import windd/[endpoint, nullendpoint, trace]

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

suite "tracer":
  test "no path is silent; a path is opened once and appended to":
    emit(newTracer(""), "ignored")
    let p = getTempDir() / ("windd_trace_unit_" & $getCurrentProcessId() & ".txt")
    removeFile(p)
    let t = newTracer(p)
    t.traceFlush(rDst)
    t.traceXfer(512)
    t.close()
    check readFile(p).splitLines == @["flush role=dst", "xfer size=512", ""]
    removeFile(p)

  test "a target in the device namespace is refused, not appended to (L4, F38)":
    # `\\.\C:\...` names the same file as `C:\...` but through the device
    # namespace, the spelling that reaches `\\.\PhysicalDrive1` too. Elevated,
    # an append there would write into the disk; the tracer stays silent.
    let p = getTempDir() / ("windd_trace_dev_" & $getCurrentProcessId() & ".txt")
    removeFile(p)
    let dev = r"\\.\" & p
    check traceTargetRefused(dev)
    check traceTargetRefused(r"\\.\PhysicalDrive1")
    check traceTargetRefused(r"\\?\Volume{00000000-0000-0000-0000-000000000000}\x")
    check not traceTargetRefused(p)
    check not traceTargetRefused(r"\\?\C:\x\trace.txt")   # a file through the long-path prefix
    check not traceTargetRefused("")
    # CreateFile reads `/` as `\`: every mixed spelling of the device namespace
    # is the same device (F110).
    check traceTargetRefused("//./PhysicalDrive1")
    check traceTargetRefused("//?/Volume{00000000-0000-0000-0000-000000000000}/x")
    check traceTargetRefused(r"/\.\PhysicalDrive1")
    check traceTargetRefused(r"\/./PhysicalDrive1")
    check traceTargetRefused("//./" & p)
    check not traceTargetRefused("//?/C:/x/trace.txt")    # still a file
    check not traceTargetRefused(r"\/?\C:\x\trace.txt")
    check not traceTargetRefused("x/y/trace.txt")
    let t = newTracer(dev)
    t.traceFlush(rDst)
    t.close()
    check not fileExists(p)
