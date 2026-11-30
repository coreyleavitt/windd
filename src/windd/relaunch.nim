## The parent's half of the relaunch (RFC-0009 s3c-parent): read what the
## elevated child will be told (the std handles and where each comes from, the
## parent's identity, the cwd and the trace path), start the child through the
## `Launcher`, wait for it and report what the launch came to. Windows I/O only:
## the wire's text (`header`), the exit decision (`parentEnd`) and the pre-launch
## check (`launchable`) are relaunchwire.nim's, so what is decided is pure.
##
## `relaunch` does not re-check the line's length: `launchable` denied a line
## over `maxLineUnits` before this call (fact m), and 1223 from a line at or
## under it is a declined prompt.

include "warnings.inc"

import std/options
import vendor/results
import ambient, elevation, errors, interrupt, output, relaunchwire, role, wide, win32, win32error, win32own

{.push raises: [].}

type
  Launcher* = proc (exe, params: string; hwnd: pointer
                   ): Result[Owned[OpenedProcess], uint32] {.nimcall, raises: [].}
    ## Starts the elevated copy of this program: the program, its parameters
    ## (the text after the quoted program in the child's command line) and the
    ## owner window, giving the process, or the Win32 code of the failure. The
    ## child's working directory is not a parameter: it arrives through the
    ## wire, never by inheritance. An empty owner is a launch that made no
    ## process handle (`relaunch` treats it as a setup failure).

  Capture* = object
    ## The parent's facts at the call, as the wire carries them.
    wire*: Relaunch       ## stop the yielded event (`relaunch` checks it is the one it is given), the parent's own SID string (advisory)
    exe*: string          ## the running image: what the launcher starts
    parentCwd*: string    ## the cwd as the parent has it
    crossedCwd*: string   ## the cwd as the elevated run is told

const
  rpcEChangedMode = 0x80010106'u32   # CoInitializeEx: the thread's apartment is already set
  dosBuf = 2048
  globalPrefix = "\\\\?\\GLOBALROOT\\GLOBAL??\\"

proc setupFailure(words: string): WinddError =
  ## A failure of the parent's own preparation or wait: exit 2 (opOpen is a
  ## setup op). The role is a placeholder the caller restamps with the side
  ## the run needed administrator rights for, as `launchError` takes it.
  WinddError(op: opOpen, role: rSrc, cause: ownCause(words))

proc setupFailure(words: string; cause: Cause): WinddError =
  WinddError(op: opOpen, role: rSrc, cause: cause.withText(words & ": " & cause.text))

template readUnits(call: untyped): Option[string] =
  ## The text a call that fills `wbuf` gives, grown while it did not fit. The
  ## call returns the count; 0 is a failure, a count below the buffer's length
  ## is the text, anything else (the size needed, or a truncation) grows it.
  block:
    var wbuf {.inject.} = newSeq[uint16](260)
    var found = none(string)
    for _ in 0 ..< 5:
      let n = int(call)
      if n == 0: break
      if n < wbuf.len:
        found = some(fromWide(wbuf.toOpenArray(0, n - 1)))
        break
      wbuf = newSeq[uint16](wbuf.len * 2)
    found

proc imagePath*(): Option[string] =
  ## The running image: the file the child starts.
  readUnits(getModuleFileNameW(nil, addr wbuf[0], DWORD(wbuf.len)))

proc currentDirectory(): Option[string] =
  readUnits(getCurrentDirectoryW(DWORD(wbuf.len), addr wbuf[0]))

proc dosTarget(letter: char): Option[string] =
  ## What QueryDosDeviceW says `X:` is, in the caller's view: the first string
  ## of the reply, which is the current mapping.
  let name = toWide($letter & ":")
  var buf = newSeq[uint16](dosBuf)
  let n = int(queryDosDeviceW(addr name[0], addr buf[0], DWORD(buf.len)))
  if n == 0: return none(string)
  var e = 0
  while e < n and buf[e] != 0: inc e
  some(fromWide(buf.toOpenArray(0, e - 1)))

proc globallyDefined(letter: char): bool =
  ## Fact k: the letter opens through the global namespace, which every logon
  ## session sees. A letter made in one logon session (a mapped network drive or
  ## a subst of the unelevated shell) does not.
  let w = toWide(globalPrefix & $letter & ":\\")
  var opened = adopt(createFile(addr w[0], FILE_READ_ATTRIBUTES,
                                FILE_SHARE_READ or FILE_SHARE_WRITE or FILE_SHARE_DELETE,
                                OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS))
  opened.isOk

proc sessionDrives*(): set[char] =
  ## The upper-case letters defined in this logon session and not globally
  ## (what `launchable` takes). A letter with no mapping at all is not one.
  for l in 'A' .. 'Z':
    if dosTarget(l).isSome and not globallyDefined(l):
      result.incl l

proc crossed(path: string; drives: set[char]): Option[string] =
  ## The path as the elevated run is told it: unchanged off the per-session
  ## drives, the target-substituted spelling on one, none when that has no
  ## rewrite (`launchable` has denied the operands; this is the defence).
  if path.len < 2 or path[1] != ':' or path[0] notin {'A' .. 'Z', 'a' .. 'z'}:
    return some(path)
  let drive = if path[0] in {'a' .. 'z'}: char(ord(path[0]) - 32) else: path[0]
  if drive notin drives: return some(path)
  let target = dosTarget(drive)
  if target.isNone: return none(string)
  crossedPath(path, target.get)

proc stdSourceOf(which: DWORD): StdSource =
  ## sdConsole is GetConsoleMode succeeding, never GetFileType (it calls NUL a
  ## character device); a null or invalid handle is absent; any other is the
  ## handle's value for the child to duplicate from this process.
  let h = getStdHandle(which)
  let v = cast[int](pointer(h))
  if v == 0 or v == -1: return StdSource(kind: sdAbsent)
  var mode: DWORD
  if getConsoleMode(h, addr mode) != 0: return StdSource(kind: sdConsole)
  sdParentOf(cast[uint](v))

proc capture*(a: Ambient; drives: set[char]; stop: Waitable): Result[Capture, WinddError] =
  ## Reads the parent's side of the wire. Every read that fails is a setup
  ## failure: a child told a guess would attach to the wrong thing. `stop` is the
  ## process's stop event (`stopSignal().waitable`), the value the wire will
  ## carry: known here so the line `launchable` measures is the line launched.
  let exe = imagePath()
  if exe.isNone:
    return err(setupFailure("could not read the path of this program",
                            lastCause()))
  let cwd = currentDirectory()
  if cwd.isNone:
    return err(setupFailure("could not read the working directory",
                            lastCause()))
  var created, ignored: FileTime
  if getProcessTimes(getCurrentProcess(), addr created, addr ignored,
                     addr ignored, addr ignored) == 0:
    return err(setupFailure("could not read this process's start time",
                            lastCause()))
  let crossedCwd = crossed(cwd.get, drives)
  if crossedCwd.isNone:
    return err(setupFailure(
      "the working directory is on a drive the elevated run cannot see"))
  var crossedTrace = ""
  if a.tracePath.len > 0:
    let t = crossed(a.tracePath, drives)
    if t.isNone:
      return err(setupFailure(
        "the trace file is on a drive the elevated run cannot see"))
    crossedTrace = t.get
  let wire = Relaunch(
    parent: ParentId(pid: currentProcessId(),
                     created: (uint64(created.high) shl 32) or uint64(created.low)),
    std: [stdSourceOf(STD_INPUT_HANDLE), stdSourceOf(STD_OUTPUT_HANDLE),
          stdSourceOf(STD_ERROR_HANDLE)],
    stop: sdParentOf(cast[uint](pointer(stop))),
    cwd: crossedCwd.get, tracePath: crossedTrace,
    progressInterval: a.progressInterval,
    parentSid: ownUserSid())   # advisory: none when the token cannot be read
  ok(Capture(wire: wire, exe: exe.get, parentCwd: cwd.get, crossedCwd: crossedCwd.get))

proc lineUnits*(c: Capture; tail: string): int =
  ## The whole line the child's GetCommandLineW holds, in UTF-16 units: the
  ## quoted program, a space and the parameters (fact m counts it so).
  (toWide("\"" & c.exe & "\" " & header(c.wire) & " " & tail)).len - 1

type
  Relaunched* = object
    ## What the relaunch came to: what the launch did, and whether the stop was
    ## up when the parent stopped waiting (`parentEnd`'s two inputs).
    launched*: Launched
    stopped*: bool

  Gen = object
    ## The launch worker's block, in shared memory, never in a heap a thread owns:
    ## a Nim thread frees its own heap when it ends, and the abandoned worker (a
    ## stop while the dialog is up) outlives the call that made it, so this block
    ## is freed only on the path that joined the worker. The parent writes the
    ## first group before the thread starts; the worker writes the second before
    ## it sets `done`; the parent reads the second only after the wait on `done`
    ## returned it. Each group has one writer and is read only after the
    ## synchronisation that orders it: thread creation orders the first, the
    ## event (SetEvent then a satisfied wait) the second.
    launch: Launcher
    exe, params: cstring
    hwnd: pointer
    done: EventHandle           # manual-reset: set last, by the worker
    failed: bool                # the second group: the launcher's err ...
    code: uint32                # ... and its code
    process: pointer            # the launched process, or nil: owned by the reader
    thread: Thread[ptr Gen]

proc sharedCopy(s: string): cstring =
  result = cast[cstring](allocShared0(s.len + 1))
  if s.len > 0: copyMem(result, unsafeAddr s[0], s.len)

proc freeGen(g: ptr Gen) =
  deallocShared(g.exe)
  deallocShared(g.params)
  deallocShared(g)

proc launchWork(g: ptr Gen) {.thread.} =
  ## The worker: ShellExecuteExW blocks for as long as the consent dialog is up
  ## (fact v: without bound), so the launcher runs here and the parent's main
  ## thread waits on `done` and the stop together. It holds no lock and no
  ## handle the exit path needs, so ending the process with this thread inside
  ## the dialog is safe. A Defect on this thread is exit 6 as on main
  ## (windd.nim's guard covers main only).
  try:
    {.cast(gcsafe).}:
      var r = g.launch($g.exe, $g.params, g.hwnd)
      if r.isErr:
        g.failed = true
        g.code = r.error
      else:
        g.process = pointer(surrender(move(r.get)))
  except Exception as e:
    try:
      say(sErr, internalErrorMessage(e.msg, phNoCopy))
    except Exception:
      discard
    exitProcess(uint32(exitCode(ecInternal)))
  discard setEvent(g.done)

proc relaunch*(c: Capture; tail: string; launch: Launcher; y: sink Yielded
              ): Result[Relaunched, WinddError] =
  ## Starts the elevated run of the user's arguments (`tail`, the raw text
  ## after the program token) and waits for it, with the stop yielded to the
  ## child (`y`: the proof that the handler is in waiter mode, whose event the
  ## wire carries). `c` is the capture the caller checked with `launchable`, made
  ## with the same event, so the line it launches is the line it checked.
  ##
  ## The launch runs on a worker (`launchWork`); this thread waits on {worker
  ## done, stop event}. A stop first abandons the worker: no join, the block
  ## and the event it uses are leaked (the process is about to end, and a worker
  ## that later gets its dialog answered finds its parent gone: the child fails
  ## its parent check and exits with an attach code nobody reads) and the result
  ## is `stopped` with no launch. Otherwise the worker's answer is read, and the
  ## wait is on {child, stop event}: a stop with a live child changes nothing
  ## here but the flag (the child sees the same event and stops itself), so the
  ## wait goes on until the child ends and `stopped` is then read from the event.
  ## `stopped` is the event's state when the wait ends, which can trail the flag
  ## by the handler's last instruction: a stop that late is the next run's.
  ##
  ## `Launched` is lkNotStarted with the launcher's code, or lkEnded with the
  ## child's raw exit code; a launcher that says success with no process handle
  ## is a setup failure, with the words that say the elevation started nothing
  ## the parent can wait for.
  let stop = stopEvent(y)
  doAssert c.wire.stop == sdParentOf(cast[uint](pointer(stop))),
    "relaunch: the capture was not made with this stop event"
  let params = header(c.wire) & " " & tail
  var done = adopt(createEventW(nil, 1, 0, nil))
  if done.isErr:
    return err(setupFailure("could not make the launch's event", done.error))
  let g = createShared(Gen)
  g.launch = launch
  g.exe = sharedCopy(c.exe)
  g.params = sharedCopy(params)
  g.hwnd = getConsoleWindow()
  g.done = borrow(done.get)
  try:
    createThread(g.thread, launchWork, g)
  except CatchableError:
    freeGen(g)
    return err(setupFailure("could not start the launch"))
  let stopWake = waitable(stop)
  var wakes = [waitable(g.done), stopWake]
  let first = waitForMultipleObjects(2, addr wakes[0], 0, INFINITE)
  if first == WAIT_OBJECT_0 + 1:
    # Abandoned: see above for why leaving the worker is safe.
    discard surrender(move(done.get))
    return ok(Relaunched(launched: Launched(kind: lkNotStarted, code: 0),
                         stopped: true))
  if first != WAIT_OBJECT_0:
    discard surrender(move(done.get))      # the worker may still use it
    return err(setupFailure("could not wait for the launch", lastCause()))
  # The wait returned `done`: the worker's writes happen-before this read.
  joinThread(g.thread)
  let failed = g.failed
  let code = g.code
  var made = adopt(OpenedProcess(g.process))
  freeGen(g)
  if failed:
    return ok(Relaunched(launched: Launched(kind: lkNotStarted, code: code),
                         stopped: waitForSingleObject(stopWake, 0) == WAIT_OBJECT_0))
  if made.isErr:
    return err(setupFailure(
      "the elevation reported success but gave no process to wait for"))
  let proc0 = borrow(made.get)
  var childWakes = [Waitable(pointer(proc0)), stopWake]
  var stopped = false
  let second = waitForMultipleObjects(2, addr childWakes[0], 0, INFINITE)
  if second == WAIT_OBJECT_0 + 1:
    stopped = true
    if waitForSingleObject(Waitable(pointer(proc0)), INFINITE) == WAIT_FAILED:
      return err(setupFailure("could not wait for the elevated run", lastCause()))
  elif second != WAIT_OBJECT_0:
    return err(setupFailure("could not wait for the elevated run", lastCause()))
  var exitStatus: DWORD
  if getExitCodeProcess(proc0, addr exitStatus) == 0:
    return err(setupFailure("could not read the elevated run's exit code",
                            lastCause()))
  ok(Relaunched(launched: Launched(kind: lkEnded, raw: exitStatus),
                stopped: stopped or waitForSingleObject(stopWake, 0) == WAIT_OBJECT_0))

proc shellLauncher*(exe, params: string; hwnd: pointer
                   ): Result[Owned[OpenedProcess], uint32] =
  ## The product's launcher: ShellExecuteExW with the `runas` verb, hidden, and
  ## the process handle kept. COM is initialised first, as the shell's
  ## handlers want (S_FALSE and RPC_E_CHANGED_MODE mean the thread already is).
  ##
  ## SEE_MASK_NOZONECHECKS: the relaunch starts the very image the user is
  ## already running, so the attachment manager's zone check adds no protection
  ## and could only add a dialog (fact j measured the tagged copy launching;
  ## whether a dialog showed is unconfirmed).
  let hr = cast[uint32](coInitializeEx(nil, COINIT_APARTMENTTHREADED or
                                           COINIT_DISABLE_OLE1DDE))
  if (hr and 0x8000_0000'u32) != 0 and hr != rpcEChangedMode:
    return err(hr)
  let verb = toWide("runas")
  let file = toWide(exe)
  let parameters = toWide(params)
  var info = ShellExecuteInfo(
    cbSize: uint32(sizeof(ShellExecuteInfo)),
    fMask: SEE_MASK_NOCLOSEPROCESS or SEE_MASK_NOASYNC or SEE_MASK_FLAG_NO_UI or
           SEE_MASK_NOZONECHECKS,
    hwnd: hwnd, verb: unsafeAddr verb[0], file: unsafeAddr file[0],
    parameters: unsafeAddr parameters[0], nShow: SW_HIDE)
  if shellExecuteExW(addr info) == 0:
    return err(getLastErrorRaw())
  if info.hProcess == nil:
    return ok(default(Owned[OpenedProcess]))
  var made = adopt(OpenedProcess(info.hProcess))
  if made.isErr: return ok(default(Owned[OpenedProcess]))
  ok(move(made.get))

proc sayOnConsole*(text: string) =
  ## One line on the process's console (CONOUT$), whatever stderr is: the
  ## pre-launch notice when stderr is redirected, so it reaches the user and
  ## not the file. A process with no console has nowhere to say it.
  let name = toWide("CONOUT$")
  var opened = adopt(createFile(addr name[0], GENERIC_WRITE,
                                FILE_SHARE_READ or FILE_SHARE_WRITE,
                                OPEN_EXISTING, NO_FLAGS))
  if opened.isErr: return
  let line = toWide(text & "\n")
  var written: DWORD
  discard writeConsoleW(cast[StdHandle](borrow(opened.get)), unsafeAddr line[0],
                        DWORD(line.len - 1), addr written, nil)
