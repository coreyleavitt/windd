## WINDD_TRACE's writer: the one place the CLI's trace lines are written. The
## renderer (trace.nim) is pure; a `Tracer` appends its lines to the named file. The
## CLI makes one per run and every event, the endpoints' `open` lines and the
## final flush included, goes through it. A trace that cannot be written is
## dropped, never an error of the copy it describes.

include "warnings.inc"

import std/strutils
import vendor/results
import errors, openinfo, probe, spelling, stop, trace, wide, win32, win32file, win32own, wincodes

{.push raises: [].}

type
  Tracer* = ref object
    ## `path` is read once, from the environment, when the run starts; the file
    ## is opened on the first event and kept open, each line written as it is
    ## made so a run that ends abruptly keeps what it traced. No path means a
    ## silent tracer, and so does a path that opened nothing a trace may be
    ## appended to: that is decided once, on the first event, and holds for the
    ## run (RFC-0001 Trace: the file is opened once; a later line does not retry).
    path: string
    file: Owned[WinFileHandle]

proc traceTargetRefused*(path: string): bool =
  ## The spelling half of the guard: a path in the device namespace
  ## (`\\.\PhysicalDrive1`, `\\?\Volume{...}`, `\??\PhysicalDrive1`) is not
  ## opened at all, so no device is touched for a write-access open. It is not
  ## the guard: a bare `NUL`, a link to a device, or a spelling this rule does
  ## not know reaches CreateFileW, and `openTrace` classifies the handle it
  ## got. A link at a file path is followed as for any file the user names.
  ## `/` is read as `\` by CreateFile, so the check runs on the text with every
  ## `/` turned into `\` (`//./PhysicalDrive1`, `/??/...`). Pure text.
  if path.len == 0: return false
  isDeviceEndpoint(OpenSpec(spelling: path, path: path.replace('/', '\\'),
                            spec: EndpointSpec(spelling: path, kind: esPath)))

proc openTrace*(path: string): Owned[WinFileHandle] =
  ## WINDD_TRACE names a file the user chose, and windd may run elevated: what
  ## the path opens is classified before any data access is asked for, as the
  ## copy's target is (probe.reclassify). An existing path is first opened with
  ## FILE_READ_ATTRIBUTES alone (OPEN_EXISTING), so a link to a device is
  ## classified without a write-access open of it, and anything but a regular
  ## file is left unwritten. Only a path that is a regular file or does not
  ## exist is then opened to append (FILE_APPEND_DATA, OPEN_ALWAYS, which creates
  ## the missing file), sharing read and write as the C runtime's append did, so
  ## a reader or a second appender of the same file is not refused; that handle
  ## is classified again, since the path may have changed between the two opens.
  ## Empty when the path is empty, refused by spelling, cannot be opened, or is
  ## not a file; check `held`.
  if path.len == 0 or traceTargetRefused(path): return
  let w = toWide(path)
  let share = FILE_SHARE_READ or FILE_SHARE_WRITE
  var look = adopt(createFile(addr w[0], FILE_READ_ATTRIBUTES, share,
                              OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL))
  if look.isOk:
    let seen = reclassify(borrow(look.get), rDst, noStop())
    if seen.isErr or seen.get.isErr or seen.get.get.kind != obFile: return
  elif not (look.error.isWin32(errFileNotFound) or look.error.isWin32(errPathNotFound)):
    return
  var made = adopt(createFile(addr w[0], FILE_APPEND_DATA or FILE_READ_ATTRIBUTES,
                              share, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL))
  if made.isErr: return
  let kind = reclassify(borrow(made.get), rDst, noStop())
  if kind.isErr or kind.get.isErr or kind.get.get.kind != obFile: return
  result = move(made.get)

proc appendLine*(h: WinFileHandle; line: string): bool =
  ## One line and its newline, written at the end of the file. False when the
  ## write failed (full disk, vanished file): the line is dropped.
  let data = line & "\n"
  var at = 0
  while at < data.len:
    let chunk = min(data.len - at, 65536)    # in DWORD range
    var written: DWORD
    if writeFile(h, unsafeAddr data[at], DWORD(chunk), addr written, nil) == 0 or
       written == 0:
      return false
    at += int(written)
  true

proc newTracer*(path: string): Tracer =
  ## A refused target (`traceTargetRefused`) gives a silent tracer, as no path does.
  Tracer(path: if traceTargetRefused(path): "" else: path)

type TraceSink* = proc (line: string) {.raises: [], gcsafe.}
  ## Where a rendered line goes.

proc fileSink*(path: string): TraceSink =
  ## The sink of a path: each line opens the file through `openTrace`, appends
  ## and closes, so it holds no handle between lines and nothing of it outlives
  ## a call. An empty path, or one `openTrace` refuses, writes nowhere. For the
  ## fault hooks of the seam build, which run before any Tracer exists and
  ## announce themselves to a trace a test is waiting on (the product build
  ## passes one and nothing writes through it). A TraceSink value is the
  ## existing closure type, `raises: []` and `gcsafe`, so no second sink type
  ## exists; the closure captures only the path, an immutable string.
  proc (line: string) {.raises: [], gcsafe.} =
    let f = openTrace(path)
    if f.held: discard appendLine(borrow(f), line)


proc emit*(sink: TraceSink; ev: TraceEvent) =
  sink(render(ev))

proc opened(t: Tracer): bool =
  ## Whether the trace file is held, opening it on the first ask. A path that
  ## opened nothing silences the tracer for the run.
  if t.file.held: return true
  if t.path.len == 0: return false
  t.file = openTrace(t.path)
  if not t.file.held:
    t.path = ""
  t.file.held

proc write(t: Tracer; line: string) =
  ## A write that fails drops that line: the tracer does not raise into the
  ## copy. A path that opened nothing a trace may be appended to makes the
  ## tracer silent from then on, so the object is opened once, not once a line.
  if not t.opened: return
  discard appendLine(borrow(t.file), line)

proc close*(t: Tracer) =
  t.file = Owned[WinFileHandle]()

proc emit*(t: Tracer; ev: TraceEvent) =
  ## A silent tracer renders nothing: the event is built, never formatted.
  if t.path.len == 0: return
  emit(proc (line: string) {.raises: [], gcsafe.} = t.write(line), ev)

proc place*(t: Tracer): Place =
  ## Where the trace file lives, for the source-on-target check: the held handle's
  ## volume device. A tracer with nothing to write has no place (`spNone`); one
  ## whose handle cannot be placed is unread.
  if not t.opened: return Place(kind: spNone)
  placeOfHandle(borrow(t.file))
