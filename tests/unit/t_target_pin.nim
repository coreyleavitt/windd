## F54: a write open is pinned to what the probe saw. The hook runs between
## the probe and the CreateFileW, so each race is deterministic.

import std/[os, osproc, sequtils, strutils, unittest]
import vendor/results
import windd/[admit, endpoint, errors, identity, probe, probetypes, refusal, setback, spelling, stop, win32, win32error, win32file, win32handle]
import ../support/[hookcodes, scratch, teststop]

proc fresh(name: string): string =
  ## A scratch directory for one test, emptied first and removed at exit with
  ## any junction or link in it (never followed).
  scratchDir("windd-f54", name)

template raceStep(body: untyped) =
  ## A hook states `raises: []`, so a race step that fails (a file call raising)
  ## fails the test here, loudly, rather than propagating through the open.
  try: body
  except CatchableError as e: doAssert false, "race step failed: " & e.msg

proc raceHooks(onOpen: proc () {.raises: [CatchableError].}): OpenHooks =
  ## The real hooks, with `onOpen` run before the first data open only.
  var hooks = realHooks()
  var fired = false
  hooks.beforeOpen = proc (spelling: string; role: Role) =
    if role == rDst and not fired:
      fired = true
      raceStep: onOpen()
  hooks

proc words(s: Setback; spelling: string): string =
  ## What the CLI prints for a setback of an open of `spelling`.
  render(s, spelled(spelling, spelling))

proc pinOf(path: string): TargetPin =
  ## What admission hands the open for the target at `path`.
  let p = probe(path, rDst, noStop())
  doAssert p.isOk
  let route = admitTarget(p.get, esPath, tdAlways).get
  doAssert route.kind == dsStream
  let s = route.stream
  doAssert s.kind == skFile
  s.pin

proc openPinned(path: string; hooks: OpenHooks;
                disposition = tdAlways): Result[Win32File, Setback] =
  openTargetFile(path, path, pinOf(path), disposition = disposition, hooks = hooks,
                 stop = noStop())

proc isChanged(r: Result[Win32File, Setback]): bool =
  r.isErr and r.error.kind == sbRefused and words(r.error, "x").startsWith("target changed while opening, so nothing was written: ")

proc isRefusedLink(r: Result[Win32File, Setback]): bool =
  r.isErr and r.error.kind == sbRefused and classOf(r.error) == ecUsage

suite "an absent target is created, never adopted (F54)":
  test "absent at the probe, created before the open: target changed, the file untouched":
    let path = fresh("created") / "t.bin"
    let r = openPinned(path, raceHooks(proc () = writeFile(path, "KEEP")))
    check r.isChanged
    check readFile(path) == "KEEP"

  test "absent at the probe, a junction at the leaf before the open: nothing written through it":
    let dir = fresh("junction")
    let path = dir / "t.bin"
    let victim = dir / "victim"
    createDir(victim)
    let r = openPinned(path, raceHooks(proc () =
      let (o, c) = execCmdEx("cmd /c mklink /J \"" & path & "\" \"" & victim & "\"")
      doAssert c == 0, "mklink /J failed: " & o))
    check r.isChanged
    check toSeq(walkDir(victim)).len == 0

  test "absent at the probe, a symlink at the leaf before the open: nothing written through it":
    let dir = fresh("symlink")
    let path = dir / "t.bin"
    let victim = dir / "victim.bin"
    writeFile(victim, "VICTIM")
    let r = openPinned(path, raceHooks(proc () =
      let (o, c) = execCmdEx("cmd /c mklink \"" & path & "\" \"" & victim & "\"")
      doAssert c == 0, "mklink failed (privilege?): " & o))
    check r.isChanged
    check readFile(victim) == "VICTIM"

  test "a dangling symlink at the leaf (F79): refused as a link, not as a race; nothing created":
    let dir = fresh("dangling")
    let path = dir / "t.bin"
    let victim = dir / "victim.bin"
    let (o, c) = execCmdEx("cmd /c mklink \"" & path & "\" \"" & victim & "\"")
    doAssert c == 0, "mklink failed (privilege?): " & o
    let r = openPinned(path, realHooks())
    check r.isRefusedLink
    check words(r.error, path) == "opening target " & path & ": the target is a symbolic link or " &
      "junction whose target does not exist; windd does not create a file through a link"
    check not fileExists(victim)

  test "absent at the probe, a fresh target: created empty":
    let path = fresh("fresh") / "t.bin"
    let r = openPinned(path, realHooks())
    check r.isOk
    check getFileSize(path) == 0

suite "a probed file is opened as it is, never recreated (F54)":
  test "deleted between the probe and the open: target changed, not recreated":
    let path = fresh("deleted") / "t.bin"
    writeFile(path, "DATA")
    let r = openPinned(path, raceHooks(proc () = removeFile(path)))
    check r.isChanged
    check not fileExists(path)

  test "swapped for a symlink to another file: target changed, both untouched":
    let dir = fresh("swaplink")
    let path = dir / "t.bin"
    writeFile(path, "OLD")
    writeFile(dir / "other.bin", "OTHER")
    let r = openPinned(path, raceHooks(proc () =
      moveFile(path, dir / "old.bin")
      let (o, c) = execCmdEx("cmd /c mklink \"" & path & "\" \"" & (dir / "other.bin") & "\"")
      doAssert c == 0, "mklink failed (privilege?): " & o))
    check r.isChanged
    check readFile(dir / "other.bin") == "OTHER"
    check readFile(dir / "old.bin") == "OLD"

  test "swapped for a junction (a directory): the file open itself refuses, nothing written":
    # A junction can only name a directory, which a file open cannot reach, so
    # the identity compare never sees it; the open's own refusal is the guard.
    let dir = fresh("swapjunction")
    let path = dir / "t.bin"
    let victim = dir / "victim"
    writeFile(path, "OLD")
    createDir(victim)
    let r = openPinned(path, raceHooks(proc () =
      moveFile(path, dir / "old.bin")
      let (o, c) = execCmdEx("cmd /c mklink /J \"" & path & "\" \"" & victim & "\"")
      doAssert c == 0, "mklink /J failed: " & o))
    check r.isErr
    check toSeq(walkDir(victim)).len == 0
    check readFile(dir / "old.bin") == "OLD"

  test "swapped for another file: target changed, both untouched":
    let dir = fresh("swapped")
    let path = dir / "t.bin"
    writeFile(path, "OLD")
    let r = openPinned(path, raceHooks(proc () =
      moveFile(path, dir / "old.bin")
      writeFile(path, "NEW")))
    check r.isChanged
    check readFile(path) == "NEW"
    check readFile(dir / "old.bin") == "OLD"

  test "a probed file with no identity is refused, and the message says why":
    let path = fresh("noid") / "t.bin"
    writeFile(path, "DATA")
    let r = openTargetFile(path, path, TargetPin(seen: pkUnidentified), stop = noStop())
    check r.isErr
    check r.error.kind == sbRefused     # nothing changed: the file's identity cannot be read
    check classOf(r.error) == ecUsage
    check not r.error.created
    check words(r.error, path) == "opening target " & path & ": the probe could not read the file's " &
      "identity, so it cannot be checked to be the file the probe saw"
    check "identity" in words(r.error, path)
    check "target changed" notin words(r.error, path)
    check path in words(r.error, path)                    # the endpoint spelling is carried
    check readFile(path) == "DATA"

  test "conv=excl needs no identity: an existing target with an unreadable one collides (exit 2)":
    let path = fresh("noidexcl") / "t.bin"
    writeFile(path, "DATA")
    let r = openTargetFile(path, path, TargetPin(seen: pkUnidentified), disposition = tdCreateNew,
                           stop = noStop())
    check r.isErr
    check r.error.kind == sbFailed
    check r.error.err.cause.code in [errFileExists, errAlreadyExists]
    check classOf(r.error) == ecOpen
    check readFile(path) == "DATA"

  test "conv=excl with a target absent at the probe that has appeared: target changed, as before":
    let path = fresh("exclappeared") / "t.bin"
    let r = openPinned(path, raceHooks(proc () = writeFile(path, "KEEP")), tdCreateNew)
    check r.isChanged
    check readFile(path) == "KEEP"

  test "an existing target opens, contents intact":
    let path = fresh("existing") / "t.bin"
    writeFile(path, "DATA")
    let r = openPinned(path, realHooks())
    check r.isOk
    check readFile(path) == "DATA"

suite "the buffered reopen keeps the pin (F54)":
  test "a fresh target whose unbuffered probe is refused falls back and is created":
    let path = fresh("fallback") / "t.bin"
    var hooks = realHooks()
    hooks.refuseProbe = proc (spelling: string): Result[void, Cause] = refusal(87)
    let r = openPinned(path, hooks)
    check r.isOk
    check r.get.facts.buffered
    check fileExists(path)

  test "a swap between the two opens is still target changed":
    let dir = fresh("fallbackswap")
    let path = dir / "t.bin"
    var hooks = realHooks()
    hooks.refuseProbe = proc (spelling: string): Result[void, Cause] = refusal(87)
    var opens = 0
    hooks.beforeOpen = proc (spelling: string; role: Role) =
      inc opens
      if opens == 2: raceStep:
        moveFile(path, dir / "mine.bin")
        writeFile(path, "THEIRS")
    let r = openPinned(path, hooks)
    check opens == 2
    check r.isChanged
    check readFile(path) == "THEIRS"

suite "an open that created the target says so (R4a, F91)":
  ## `Setback.created`: the file exists, empty, because a handle of this open
  ## made it, however the open then failed.

  proc openRaw(path: string; hooks: OpenHooks; stop: StopSignal): Result[Win32File, Setback] =
    openTargetFile(path, path, pinOf(path), hooks = hooks, stop = stop)

  test "a stop that aborts the open after CREATE_NEW is a stop, and created":
    let path = fresh("stopcreated") / "t.bin"
    let ts = newTestStop()
    var hooks = realHooks()
    hooks.storage = proc (spelling: string; h: WinFileHandle; storage: var FileStorageInfo): Result[void, Cause] =
      ts.trigger()
      Result[void, Cause].err(win32Cause(errOperationAborted))   # the cancelled call
    let r = openRaw(path, hooks, ts.sig)
    check r.isErr
    check r.error.kind == sbStopped
    check r.error.created
    check fileExists(path) and getFileSize(path) == 0

  test "the fact survives the buffered reopen":
    let dir = fresh("reopencreated")
    let path = dir / "t.bin"
    var hooks = realHooks()
    hooks.refuseProbe = proc (spelling: string): Result[void, Cause] = refusal(87)
    var opens = 0
    hooks.beforeOpen = proc (spelling: string; role: Role) =
      inc opens
      if opens == 2: raceStep:
        moveFile(path, dir / "mine.bin")
        writeFile(path, "THEIRS")
    let r = openRaw(path, hooks, noStop())
    check r.isErr
    check r.isChanged
    check r.error.created

  test "a stop after the buffered reopen created the file reports it, the first open having made nothing":
    let path = fresh("reopenstop") / "t.bin"
    let ts = newTestStop()
    var hooks = realHooks()
    hooks.refuseOpen = proc (spelling: string): Result[void, Cause] = refusal(87)      # the first open is refused
    var opens = 0
    hooks.beforeOpen = proc (spelling: string; role: Role) = inc opens
    hooks.readback = proc (spelling: string; info: var HandleInfo): Result[void, Cause] =
      ts.trigger()                         # read once, of the reopen's handle
      refusal(995)                              # the cancelled call
    let r = openRaw(path, hooks, ts.sig)
    check opens == 2
    check r.isErr
    check r.error.kind == sbStopped
    check r.error.created
    check fileExists(path) and getFileSize(path) == 0

  test "an open of an existing target created nothing":
    let path = fresh("existing") / "t.bin"
    writeFile(path, "OLD")
    let ts = newTestStop()
    var hooks = realHooks()
    hooks.storage = proc (spelling: string; h: WinFileHandle; storage: var FileStorageInfo): Result[void, Cause] =
      ts.trigger()
      Result[void, Cause].err(win32Cause(errOperationAborted))
    let r = openRaw(path, hooks, ts.sig)
    check r.isErr
    check r.error.kind == sbStopped
    check not r.error.created

suite "the dangling-link re-probe returns its own error (R4b, F92)":
  ## The re-probe that tells a dangling link from a leaf that appeared used to
  ## swallow its error, so a stop or a real failure in it was "target changed".

  proc danglingLink(name: string): string =
    let dir = fresh(name)
    let path = dir / "t.bin"
    let (o, c) = execCmdEx("cmd /c mklink \"" & path & "\" \"" & (dir / "victim.bin") & "\"")
    doAssert c == 0, "mklink failed (privilege?): " & o
    path

  test "a stop during the re-probe is a stop, not a changed target":
    let path = danglingLink("reprobestop")
    var hooks = realHooks()
    hooks.reprobe = proc (path: string; role: Role; stop: StopSignal): Asked[Probed] =
      err(Stopped())
    let r = openTargetFile(path, path, pinOf(path), hooks = hooks, stop = noStop())
    check r.isErr
    check r.error.kind == sbStopped
    check classOf(r.error) == ecStopped
    check "target changed" notin words(r.error, path)

  test "any other error of the re-probe is reported as itself":
    let path = danglingLink("reprobefail")
    var hooks = realHooks()
    hooks.reprobe = proc (path: string; role: Role; stop: StopSignal): Asked[Probed] =
      failed(inContext(errAccessDenied, opOpen, role, 0))
    let r = openPinned(path, hooks)
    check r.isErr
    check r.error.kind == sbFailed
    check r.error.err.cause.code == errAccessDenied
    check "target changed" notin words(r.error, path)

suite "the buffered reopen of a file whose identity was never read (F105)":
  test "refused as unreadable, not as a changed target; the file this run created is reported":
    # Only an open that creates (an absent target) reaches the probe with no
    # pin to hold it to, so only there can the identity be unread when the
    # unbuffered probe is refused. No container filesystem answers without an
    # identity: the readback hook takes it away.
    let path = fresh("noidreopen") / "t.bin"
    var hooks = realHooks()
    hooks.refuseProbe = proc (spelling: string): Result[void, Cause] = refusal(87)
    hooks.readback = proc (spelling: string; info: var HandleInfo): Result[void, Cause] =
      info.identity = Identity(kind: idUnverifiable)
      proceed()
    let r = openTargetFile(path, path, pinOf(path), hooks = hooks, stop = noStop())
    check r.isErr
    check r.error.kind == sbRefused
    check classOf(r.error) == ecUsage
    check words(r.error, path) == "opening target " & path & ": the file's identity could not be read, " &
      "so it cannot be checked on the buffered reopen"
    check path in words(r.error, path)
    check r.error.created
    check fileExists(path) and getFileSize(path) == 0

suite "a refusal ends the open":
  test "the line names what the user typed, and the exit is 1":
    let path = fresh("refusedline") / "t.bin"
    let r = openTargetFile(path, "out.bin", pinOf(path), stop = noStop(),
                           hooks = raceHooks(proc () = writeFile(path, "KEEP")))
    check r.isErr
    check r.error.kind == sbRefused
    check words(r.error, "out.bin") == "target changed while opening, so nothing was written: out.bin"
    check exitCode(classOf(r.error)) == 1

  test "a filesystem's refusal of unbuffered I/O reopens; a refusal of the target does not":
    let path = fresh("refusednoreopen") / "t.bin"
    var opens = 0
    var hooks = realHooks()
    hooks.beforeOpen = proc (spelling: string; role: Role) =
      inc opens
      if opens == 1: raceStep: writeFile(path, "KEEP")
    let r = openPinned(path, hooks)
    check r.isChanged
    check opens == 1

  test "a set stop does not make a refusal a stop":
    let path = fresh("refusedstop") / "t.bin"
    let ts = newTestStop()
    ts.trigger()
    let r = openTargetFile(path, path, pinOf(path), stop = ts.sig,
                           hooks = raceHooks(proc () = writeFile(path, "KEEP")))
    check r.isChanged
    check classOf(r.error) == ecUsage

suite "the write probe never writes over a file that grew (F69)":
  test "a target seen empty that grows before the probe keeps its length":
    let path = fresh("grown") / "t.bin"
    writeFile(path, "")
    var hooks = realHooks()
    hooks.beforeProbe = proc (spelling: string; h: WinFileHandle) =
      var eof = FileEndOfFileInfo(endOfFile: 8192)
      doAssert setFileInformationByHandle(h, FileEndOfFileInfoClass, addr eof,
                                          DWORD(sizeof eof)) != 0
    let r = openPinned(path, hooks)
    check r.isOk
    check getFileSize(path) == 8192            # the probe read, not wrote and cut

  test "a target still empty at the probe is probed by a write and left empty":
    let path = fresh("stillempty") / "t.bin"
    writeFile(path, "")
    var probed = 0
    var hooks = realHooks()
    hooks.beforeProbe = proc (spelling: string; h: WinFileHandle) = inc probed
    let r = openPinned(path, hooks)
    check r.isOk
    check probed == 1
    check getFileSize(path) == 0

suite "the endpoint says whether its open created the file (F106, F87)":
  test "an absent target is created":
    let path = fresh("madeit") / "t.bin"
    let r = openPinned(path, realHooks())
    check r.isOk
    check r.get.facts.created

  test "an existing target is not":
    let path = fresh("found") / "t.bin"
    writeFile(path, "DATA")
    let r = openPinned(path, realHooks())
    check r.isOk
    check not r.get.facts.created

  test "conv=excl on a file the probe saw, deleted before the open: created":
    let path = fresh("exclgone") / "t.bin"
    writeFile(path, "DATA")
    let r = openPinned(path, raceHooks(proc () = removeFile(path)), tdCreateNew)
    check r.isOk
    check r.get.facts.created
    check getFileSize(path) == 0

  test "the buffered reopen of a file the first open created still says created":
    let path = fresh("reopenmade") / "t.bin"
    var hooks = realHooks()
    hooks.refuseProbe = proc (spelling: string): Result[void, Cause] = refusal(87)
    let r = openPinned(path, hooks)
    check r.isOk
    check r.get.facts.buffered
    check r.get.facts.created

suite "of=link:stream does not create a stream on the link object (F87)":
  test "an absent stream named through a symlink is refused, and nothing is created":
    let dir = fresh("linkstream")
    let victim = dir / "victim.bin"
    let link = dir / "ln"
    writeFile(victim, "V")
    let (o, c) = execCmdEx("cmd /c mklink \"" & link & "\" \"" & victim & "\"")
    doAssert c == 0, "mklink failed (privilege?): " & o
    let r = openPinned(link & ":s", realHooks())
    check r.isErr
    check r.isErr and r.error.kind == sbRefused
    check not fileExists(link & ":s")
    check not fileExists(victim & ":s")

suite "a refused open is not an open that ran (the open table's attempted)":
  ## A refuseOpen hook stands in for a filesystem's refusal of unbuffered I/O:
  ## CreateFileW never ran, so its code says nothing about the leaf. Only an
  ## access-denied code still asks whether the file is read-only.

  proc refusing(code: uint32; onFirstOpen: proc () {.raises: [CatchableError].} = nil): OpenHooks =
    result = realHooks()
    var opens = 0
    result.refuseOpen = proc (s: string): Result[void, Cause] = refusal(code)
    result.beforeOpen = proc (s: string; role: Role) =
      inc opens
      if opens == 1 and onFirstOpen != nil: raceStep: onFirstOpen()

  test "a leaf that appeared, the unbuffered open refused: the reopen is what reports the change":
    let path = fresh("refusedappeared") / "t.bin"
    var opens, refusals = 0
    var hooks = realHooks()
    hooks.refuseOpen = proc (s: string): Result[void, Cause] =
      inc refusals
      refusal(87)
    hooks.beforeOpen = proc (s: string; role: Role) =
      inc opens
      if opens == 1: raceStep: writeFile(path, "KEEP")
    let r = openPinned(path, hooks)
    check opens == 2                # an attempted open would have reported it at the first
    check refusals == 1             # a buffered open is never refused
    check r.isChanged
    check readFile(path) == "KEEP"

  test "the same under oflag=direct: the refusal is the answer, not a changed target":
    let path = fresh("refuseddirect") / "t.bin"
    let r = openTargetFile(path, path, pinOf(path), stop = noStop(),
                           opts = FileOptions(direct: true),
                           hooks = refusing(87'u32, proc () = writeFile(path, "KEEP")))
    check r.isErr
    check r.error.kind == sbFailed
    check r.error.err.cause.code == errInvalidParameter
    check "oflag=direct" in reason(r.error.err)
    check readFile(path) == "KEEP"

  test "a pinned file, a refusal that says not found: reported as it is, the file is there":
    let path = fresh("refusedgone") / "t.bin"
    writeFile(path, "DATA")
    let r = openPinned(path, refusing(uint32(errFileNotFound)))
    check r.isErr
    check r.error.kind == sbFailed
    check r.error.err.cause.code == errFileNotFound
    check readFile(path) == "DATA"

  test "a leaf that appeared read-only, the open refused with access denied: read-only, not changed":
    let path = fresh("refusedro") / "t.bin"
    let r = openPinned(path, refusing(uint32(errAccessDenied), proc () =
      writeFile(path, "KEEP")
      setFilePermissions(path, {fpUserRead})))
    setFilePermissions(path, {fpUserRead, fpUserWrite})
    check r.isErr
    check r.error.kind == sbFailed
    check r.error.err.cause.code == errAccessDenied
    check "the file is read-only" in words(r.error, path)

  test "a pinned file, access denied: read-only only if the file is":
    let path = fresh("refusedpinned") / "t.bin"
    writeFile(path, "DATA")
    let plain = openPinned(path, refusing(uint32(errAccessDenied)))
    check plain.isErr
    check plain.error.err.cause.code == errAccessDenied
    check "read-only" notin words(plain.error, path)
    setFilePermissions(path, {fpUserRead})
    let ro = openPinned(path, refusing(uint32(errAccessDenied)))
    setFilePermissions(path, {fpUserRead, fpUserWrite})
    check ro.isErr
    check ro.error.err.cause.code == errAccessDenied
    check "the file is read-only" in words(ro.error, path)

  test "conv=excl of a probed file, access denied: nothing expected, read-only still said":
    let path = fresh("refusedexcl") / "t.bin"
    writeFile(path, "DATA")
    setFilePermissions(path, {fpUserRead})
    let r = openPinned(path, refusing(uint32(errAccessDenied)), tdCreateNew)
    setFilePermissions(path, {fpUserRead, fpUserWrite})
    check r.isErr
    check "the file is read-only" in words(r.error, path)

  test "a source, access denied: never asks about the leaf, whatever the file is":
    let path = fresh("refusedsrc") / "t.bin"
    writeFile(path, "DATA")
    setFilePermissions(path, {fpUserRead})
    let r = openSourceFile(path, path, stop = noStop(), hooks = refusing(uint32(errAccessDenied)))
    setFilePermissions(path, {fpUserRead, fpUserWrite})
    check r.isErr
    check r.error.kind == sbFailed
    check r.error.err.cause.code == errAccessDenied
    check "read-only" notin words(r.error, path)

suite "the open table, for what no other test reaches (F96)":
  test "a source that is absent is a plain failure, not a changed target":
    let path = fresh("srcabsent") / "t.bin"
    let r = openSourceFile(path, path, stop = noStop(), hooks = realHooks())
    check r.isErr
    check r.error.kind == sbFailed
    check r.error.err.cause.code == errFileNotFound

  test "conv=nocreat, absent and still absent: the open's own failure, nothing created":
    let path = fresh("nocreatabsent") / "t.bin"
    let r = openTargetFile(path, path, pinOf(path), stop = noStop(), disposition = tdExisting)
    check r.isErr
    check r.error.kind == sbFailed
    check r.error.err.cause.code == errFileNotFound
    check not r.error.created
    check not fileExists(path)

  test "conv=nocreat, absent at the probe, a file there now: any handle is a leaf that appeared":
    let path = fresh("nocreatappeared") / "t.bin"
    let r = openTargetFile(path, path, pinOf(path), stop = noStop(), disposition = tdExisting,
                           hooks = raceHooks(proc () = writeFile(path, "KEEP")))
    check r.isErr
    check r.isChanged
    check not r.error.created
    check readFile(path) == "KEEP"

  test "conv=nocreat, absent at the probe, a read-only file there now: read-only, no handle to judge":
    let path = fresh("nocreatro") / "t.bin"
    let r = openTargetFile(path, path, pinOf(path), stop = noStop(), disposition = tdExisting,
                           hooks = raceHooks(proc () =
                             writeFile(path, "KEEP")
                             setFilePermissions(path, {fpUserRead})))
    setFilePermissions(path, {fpUserRead, fpUserWrite})
    check r.isErr
    check r.error.kind == sbFailed
    check r.error.err.cause.code == errAccessDenied
    check "the file is read-only" in words(r.error, path)

  test "conv=excl of a probed file that is still there collides, with no pin to report it changed":
    let path = fresh("exclcollides") / "t.bin"
    writeFile(path, "DATA")
    let r = openPinned(path, realHooks(), tdCreateNew)
    check r.isErr
    check r.error.kind == sbFailed
    check r.error.err.cause.code in [errFileExists, errAlreadyExists]
    check readFile(path) == "DATA"

  test "a pinned file whose directory went: path not found is a changed target too":
    let dir = fresh("pinnedparent")
    let sub = dir / "sub"
    createDir(sub)
    let path = sub / "t.bin"
    writeFile(path, "DATA")
    let r = openPinned(path, raceHooks(proc () = removeDir(sub)))
    check r.isChanged

  test "a pinned file whose handle has no identity cannot be that file":
    let path = fresh("pinnednoid") / "t.bin"
    writeFile(path, "DATA")
    var hooks = realHooks()
    hooks.readback = proc (s: string; info: var HandleInfo): Result[void, Cause] =
      info.identity = Identity(kind: idUnverifiable)
      proceed()
    let r = openPinned(path, hooks)
    check r.isChanged
    check readFile(path) == "DATA"

  test "absent at the probe, a directory there now: changed, whatever code the create gave":
    let path = fresh("createdir") / "t.bin"
    let r = openPinned(path, raceHooks(proc () = createDir(path)))
    check r.isChanged

  test "absent at the probe, a read-only directory there now: changed, not read-only":
    let path = fresh("createrodir") / "t.bin"
    let r = openPinned(path, raceHooks(proc () =
      createDir(path)
      doAssert execCmdEx("cmd /c attrib +r \"" & path & "\"").exitCode == 0))
    discard execCmdEx("cmd /c attrib -r \"" & path & "\"")
    check r.isChanged

  test "absent at the probe and its directory gone: the create's own failure, not a change":
    let dir = fresh("createparent")
    let sub = dir / "sub"
    createDir(sub)
    let path = sub / "t.bin"
    let r = openPinned(path, raceHooks(proc () = removeDir(sub)))
    check r.isErr
    check r.error.kind == sbFailed
    check r.error.err.cause.code == errPathNotFound

suite "a new stream asks about its file before anything else (F87, F96)":
  test "on a plain file it is created, and the file keeps its data":
    let path = fresh("streamplain") / "f"
    writeFile(path, "DATA")
    let r = openPinned(path & ":s", realHooks())
    check r.isOk
    check readFile(path) == "DATA"

  test "on a file that does not exist the create makes both":
    let path = fresh("streamabsent") / "f"
    let r = openPinned(path & ":s", realHooks())
    check r.isOk
    check fileExists(path)

  test "a link made in the window before the open is seen, and the open is never asked":
    let dir = fresh("streamwindow")
    let link = dir / "ln"
    let victim = dir / "victim.bin"
    writeFile(victim, "V")
    var refusals = 0
    var hooks = raceHooks(proc () =
      let (o, c) = execCmdEx("cmd /c mklink \"" & link & "\" \"" & victim & "\"")
      doAssert c == 0, "mklink failed (privilege?): " & o)
    hooks.refuseOpen = proc (s: string): Result[void, Cause] =
      inc refusals
      proceed()
    let r = openPinned(link & ":s", hooks)
    check r.isErr
    check r.error.kind == sbRefused
    check words(r.error, link & ":s") == "opening target " & link & ":s: the target names a new stream of a " &
      "symbolic link or junction; windd does not create a stream on a link"
    check refusals == 0
    check not fileExists(victim & ":s")

suite "oflag=sync reaches every open of a target (F96)":
  const fileWriteThrough = 0x02'u32       # FileModeInformation: the kernel's own evidence

  proc opened(path: string; writeThrough: bool; hooks: OpenHooks): Win32File =
    openTargetFile(path, path, pinOf(path), stop = noStop(),
                   writeThrough = writeThrough, hooks = hooks).get

  test "off by default":
    let f = opened(fresh("wtoff") / "t.bin", false, realHooks())
    check (f.facts.mode and fileWriteThrough) == 0

  test "the first open":
    let f = opened(fresh("wtfirst") / "t.bin", true, realHooks())
    check not f.facts.buffered
    check (f.facts.mode and fileWriteThrough) != 0

  test "the reopen after the open was refused, which repeats the plan":
    var hooks = realHooks()
    hooks.refuseOpen = proc (s: string): Result[void, Cause] = refusal(87)
    let f = opened(fresh("wtopen") / "t.bin", true, hooks)
    check f.facts.buffered
    check (f.facts.mode and fileWriteThrough) != 0

  test "the reopen after the probe was refused, which pins a new plan":
    var hooks = realHooks()
    hooks.refuseProbe = proc (s: string): Result[void, Cause] = refusal(87)
    let f = opened(fresh("wtprobe") / "t.bin", true, hooks)
    check f.facts.buffered
    check (f.facts.mode and fileWriteThrough) != 0
