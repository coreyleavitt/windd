## WINDD_TRACE: one key=value line per event, appended to the named file.
## The keys and their order are a contract that tests parse (RFC-0001 Trace).
##
## The formatters are pure. A `Tracer` is the one place that writes: the CLI
## makes one per run and every event, the endpoints' `open` lines and the final
## flush included, goes through it.

import std/[options, os, strutils]
import endpoint, errors, probe, spelling

type
  Tracer* = ref object
    ## `path` is read once, from the environment, when the run starts; the file
    ## is opened on the first event and kept open, each line flushed so a run
    ## that ends abruptly keeps what it traced. No path means a silent tracer.
    path: string
    file: File
    isOpen: bool

proc traceTargetRefused*(path: string): bool =
  ## WINDD_TRACE names a file the user chose, and windd may run elevated: a
  ## spelling in the device namespace (`\\.\PhysicalDrive1`, `\\?\Volume{...}`)
  ## would make the append write text into a disk or volume. Refused from the
  ## spelling, by the same rule the copy's own operands use. A link at a file
  ## path is followed as for any file the user names; only the spelling is
  ## constrained. `/` is read as `\` by CreateFile, so the check runs on the
  ## text with every `/` turned into `\` (`//./PhysicalDrive1`, `/\.\...`).
  ## Pure text: no Win32 call decides it. faults.nim uses this same proc.
  if path.len == 0: return false
  isDeviceEndpoint(OpenSpec(spelling: path, path: path.replace('/', '\\'),
                            spec: EndpointSpec(spelling: path, kind: esPath)))

proc newTracer*(path: string): Tracer =
  ## A refused target (`traceTargetRefused`) gives a silent tracer, as no path does.
  Tracer(path: if traceTargetRefused(path): "" else: path)

proc tracerFromEnv*(): Tracer = newTracer(getEnv("WINDD_TRACE"))

proc emit*(t: Tracer; line: string) =
  if t.path.len == 0: return
  if not t.isOpen:
    if not open(t.file, t.path, fmAppend): return
    t.isOpen = true
  t.file.writeLine line
  t.file.flushFile()

proc close*(t: Tracer) =
  if t.isOpen:
    t.file.close()
    t.isOpen = false

proc hex8(v: uint32): string = "0x" & toHex(BiggestInt(v), 8)

proc roleName(role: Role): string = (if role == rSrc: "src" else: "dst")

proc probeLine*(role: Role; p: Probed): string =
  ## Always precedes the `open` line of the same role.
  let kind = case p.kind
    of okFile: "file"
    of okDirectory: "directory"
    of okStorageDevice: "device"
    of okNull: "null"
    of okPipe: "pipe"
    of okCharDevice: "char"
    of okAbsent: "absent"
  "probe role=" & roleName(role) & " kind=" & kind & " devtype=0x" &
    toHex(BiggestInt(p.deviceType), 2)

proc openLine*(i: OpenInfo): string =
  ## `buffered` is 1 for a handle opened without FILE_FLAG_NO_BUFFERING (s19).
  ## `id` names where the identity came from: fileid, index or none.
  ## `evidence` (device endpoints only) names the signal that decided the
  ## device kind; it is the last key, absent on file and nul lines.
  "open role=" & roleName(i.role) & " endpoint=" & i.spelling &
    " kind=" & $i.kind & " unit=" & $i.geo.unit & " maxxfer=" & $i.geo.maxTransfer &
    " mode=" & hex8(i.mode) & " attrs=" & hex8(i.attrs) &
    " buffered=" & (if i.buffered: "1" else: "0") & " id=" & sourceName(i.identity) &
    (if i.evidence.isSome: " evidence=" & $i.evidence.get else: "")

proc xferLine*(size: int): string = "xfer size=" & $size

proc flushLine*(role: Role): string = "flush role=" & roleName(role)

proc traceProbe*(t: Tracer; role: Role; p: Probed) = t.emit probeLine(role, p)
proc traceOpen*(t: Tracer; e: Endpoint) = t.emit openLine(e.facts)
proc traceXfer*(t: Tracer; size: int) = t.emit xferLine(size)
proc traceFlush*(t: Tracer; role: Role) = t.emit flushLine(role)
