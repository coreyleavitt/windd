## The Trace sink (RFC-0001 Trace, WINDD_TRACE): a tracer appends the lines the
## pure formatters make (t_trace.nim) to the file it was given, and never to a
## target spelled in the device namespace.

import std/[os, strutils, unittest]
import windd/[endpoint, trace, tracewriter]

suite "tracer":
  test "no path is silent; a path is opened once and appended to":
    emit(newTracer(""), TraceEvent(kind: teXfer, size: 1))
    let p = getTempDir() / ("windd_trace_unit_" & $getCurrentProcessId() & ".txt")
    removeFile(p)
    let t = newTracer(p)
    t.emit TraceEvent(kind: teFlush, flushRole: rDst)
    t.emit TraceEvent(kind: teXfer, size: 512)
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
    t.emit TraceEvent(kind: teFlush, flushRole: rDst)
    t.close()
    check not fileExists(p)

var sunk {.threadvar.}: seq[string]

proc collect(line: string) {.raises: [], gcsafe.} = sunk.add line

suite "sink":
  test "emit renders the event for any sink":
    sunk = @[]
    emit(collect, TraceEvent(kind: teXfer, size: 7))
    check sunk == @["xfer size=7"]
