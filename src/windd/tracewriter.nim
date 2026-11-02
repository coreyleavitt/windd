## WINDD_TRACE's writer: the one place the CLI's trace lines are written. The
## renderer (trace.nim) is pure; a `Tracer` appends its lines to the named file. The
## CLI makes one per run and every event, the endpoints' `open` lines and the
## final flush included, goes through it. A trace that cannot be written is
## dropped, never an error of the copy it describes.

include "warnings.inc"

import std/[os, strutils]
import spelling, trace

{.push raises: [].}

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

type TraceSink* = proc (line: string) {.raises: [], gcsafe.}
  ## Where a rendered line goes.

proc emit*(sink: TraceSink; ev: TraceEvent) =
  sink(render(ev))

proc write(t: Tracer; line: string) =
  ## A write that fails (full disk, vanished file) drops that line: the tracer
  ## does not raise into the copy.
  try:
    if not t.isOpen:
      if not open(t.file, t.path, fmAppend): return
      t.isOpen = true
    t.file.writeLine line
    t.file.flushFile()
  except IOError:
    discard

proc close*(t: Tracer) =
  if t.isOpen:
    t.isOpen = false
    try: t.file.close()
    except IOError: discard

proc emit*(t: Tracer; ev: TraceEvent) =
  ## A silent tracer renders nothing: the event is built, never formatted.
  if t.path.len == 0: return
  emit(proc (line: string) {.raises: [], gcsafe.} = t.write(line), ev)
