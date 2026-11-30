## The Trace sink (RFC-0001 Trace, WINDD_TRACE): a tracer appends the lines the
## pure formatters make (t_trace.nim) to the file it was given, and never to a
## target spelled in the device namespace.

import std/[os, sequtils, strutils, unittest]
import windd/[endpoint, openinfo, trace, tracewriter, win32file, win32own]
import ../support/trace_parse

suite "tracer":
  test "no path is silent; a path is opened once and appended to":
    emit(newTracer(""), pipelineXfer(1, 1, 1, 3, prNull))
    let p = getTempDir() / ("windd_trace_unit_" & $getCurrentProcessId() & ".txt")
    removeFile(p)
    let t = newTracer(p)
    t.emit TraceEvent(kind: teFlush, flushRole: rDst)
    t.emit pipelineXfer(512, 1, 1, 3, prNull)
    t.close()
    let lines = readFile(p).splitLines
    check lines.len == 3 and lines[2] == ""
    check lines[0] == "flush role=dst ns=0"
    check parseTraceLine(lines[1]).event == "xfer"
    check parseTraceLine(lines[1]).get("size") == "512"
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

  test "the NT-namespace spelling of a device is refused (M1)":
    check traceTargetRefused(r"\??\PhysicalDrive0")
    check traceTargetRefused("/??/PhysicalDrive0")
    check traceTargetRefused(r"\??\C:")
    check not traceTargetRefused(r"\??\C:\x\trace.txt")
    check not openTrace(r"\??\PhysicalDrive0").held

  test "a spelling no rule knows is judged by what its handle is (M1)":
    # `NUL` is a bare name the spelling rule passes; CreateFileW opens the NUL
    # device. The handle classifies as a null device, so it is closed unwritten.
    check not traceTargetRefused("NUL")
    check not openTrace("NUL").held
    # The tracer for it is silent: it writes nothing and creates no file named
    # NUL in the working directory.
    let before = toSeq(walkDir(getCurrentDir())).len
    let t = newTracer("NUL")
    t.emit TraceEvent(kind: teFlush, flushRole: rDst)
    t.emit pipelineXfer(1, 1, 1, 3, prNull)
    t.close()
    check toSeq(walkDir(getCurrentDir())).len == before

  test "a missing file is created, an existing plain file is appended to (R2-L2)":
    let p = getTempDir() / ("windd_trace_new_" & $getCurrentProcessId() & ".txt")
    removeFile(p)
    block:
      let h = openTrace(p)
      check h.held
      check appendLine(borrow(h), "made")
    check readFile(p) == "made\n"
    removeFile(p)

  test "a directory is not opened for a trace (R2-L2)":
    check not openTrace(getTempDir()).held

  test "an open that failed silences the tracer for the run (R2-L3)":
    # RFC-0001 Trace: the file is opened once. The parent directory appearing
    # after the first event does not start the trace.
    let d = getTempDir() / ("windd_trace_later_" & $getCurrentProcessId())
    removeDir(d)
    let p = d / "trace.txt"
    let t = newTracer(p)
    t.emit TraceEvent(kind: teFlush, flushRole: rDst)
    createDir(d)
    t.emit pipelineXfer(1, 1, 1, 3, prNull)
    t.close()
    check not fileExists(p)
    removeDir(d)

  test "a regular file opened through the handle receives the trace":
    let p = getTempDir() / ("windd_trace_handle_" & $getCurrentProcessId() & ".txt")
    writeFile(p, "kept\n")
    block:
      let h = openTrace(p)
      check h.held
      check appendLine(borrow(h), "one")
      check appendLine(borrow(h), "two")
    check readFile(p) == "kept\none\ntwo\n"
    removeFile(p)

var sunk {.threadvar.}: seq[string]

proc collect(line: string) {.raises: [], gcsafe.} = sunk.add line

suite "sink":
  test "emit renders the event for any sink":
    sunk = @[]
    emit(collect, pipelineXfer(7, 1, 1, 3, prNull))
    check sunk.len == 1
    check parseTraceLine(sunk[0]).event == "xfer"
    check parseTraceLine(sunk[0]).get("size") == "7"

suite "the tracer's place (RFC-0002 s3b)":
  test "a tracer with no file has no place, one with a file lives where the file does":
    check newTracer("").place == Place(kind: spNone)
    let p = getTempDir() / ("windd_trace_place_" & $getCurrentProcessId() & ".txt")
    removeFile(p)
    let t = newTracer(p)
    t.emit pipelineXfer(1, 1, 1, 3, prNull)
    check t.place.kind == spFile
    check t.place.device.startsWith("\\Device\\")
    check t.place == placeOfPath(getTempDir())
    t.close()
    removeFile(p)
  test "a path that opened nothing is silent and has no place":
    let dev = "\\\\.\\PhysicalDrive1"
    check newTracer(dev).place == Place(kind: spNone)

suite "the file sink (s3b-sink)":
  test "a path's sink opens, appends and closes per line; no path writes nowhere":
    let none = fileSink("")
    none("dropped")                       # no path: nothing opens, nothing raises
    let p = getTempDir() / ("windd_trace_sink_" & $getCurrentProcessId() & ".txt")
    removeFile(p)
    let s = fileSink(p)
    s("one")
    check readFile(p) == "one\n"          # closed after the line: readable now
    s("two")
    check readFile(p) == "one\ntwo\n"
    removeFile(p)
  test "a sink for a path in the device namespace writes nothing":
    let plain = getTempDir() / ("windd_trace_sinkdev_" & $getCurrentProcessId() & ".txt")
    removeFile(plain)
    fileSink(r"\.\" & plain)("refused")
    check not fileExists(plain)
