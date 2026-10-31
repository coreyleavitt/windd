## F54: a write open is pinned to what the probe saw. The hook runs between
## the probe and the CreateFileW, so each race is deterministic.

import std/[os, osproc, sequtils, strutils, unittest]
import vendor/results
import windd/[endpoint, errors, identity, probe, stop, win32, win32error, win32file, win32handle]
import ../support/[scratch, teststop]

proc fresh(name: string): string =
  ## A scratch directory for one test, emptied first and removed at exit with
  ## any junction or link in it (never followed).
  scratchDir("windd-f54", name)

proc raceHooks(onOpen: proc ()): OpenHooks =
  ## The real hooks, with `onOpen` run before the first data open only.
  var hooks = realHooks()
  var fired = false
  hooks.beforeOpen = proc (spelling: string; role: Role) =
    if role == rDst and not fired:
      fired = true
      onOpen()
  hooks

proc openPinned(path: string; hooks: OpenHooks;
                disposition = tdAlways): Result[Win32File, WinddError] =
  let p = probe(path, rDst, noStop())
  doAssert p.isOk
  let r = openTargetFile(path, path, targetPin(p.get), disposition = disposition, hooks = hooks,
                         stop = noStop())
  if r.isOk: ok(r.get) else: err(r.error.err)

proc isChanged(r: Result[Win32File, WinddError]): bool =
  r.isErr and r.error.kind == ekTargetChanged

proc isRefusedLink(r: Result[Win32File, WinddError]): bool =
  r.isErr and r.error.kind == ekTargetRefused and failureClass(r.error) == ecUsage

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
    check "symbolic link or junction whose target does not exist" in $r.error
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
    let r = openTargetFile(path, path, targetPin(Probed(kind: okFile)), stop = noStop())
    check r.isErr
    check r.error.err.kind == ekTargetRefused     # nothing changed: the file's identity cannot be read
    check failureClass(r.error.err) == ecUsage
    check not r.error.created
    check "identity" in $r.error.err
    check "target changed" notin $r.error.err
    check path in $r.error.err                    # the endpoint spelling is carried
    check readFile(path) == "DATA"

  test "conv=excl needs no identity: an existing target with an unreadable one collides (exit 2)":
    let path = fresh("noidexcl") / "t.bin"
    writeFile(path, "DATA")
    let r = openTargetFile(path, path, targetPin(Probed(kind: okFile)), disposition = tdCreateNew,
                           stop = noStop())
    check r.isErr
    check r.error.err.kind == ekIo
    check r.error.err.code in [ERROR_FILE_EXISTS, ERROR_ALREADY_EXISTS]
    check failureClass(r.error.err) == ecOpen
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
    hooks.refuseProbe = proc (spelling: string): uint32 = 87'u32
    let r = openPinned(path, hooks)
    check r.isOk
    check r.get.facts.buffered
    check fileExists(path)

  test "a swap between the two opens is still target changed":
    let dir = fresh("fallbackswap")
    let path = dir / "t.bin"
    var hooks = realHooks()
    hooks.refuseProbe = proc (spelling: string): uint32 = 87'u32
    var opens = 0
    hooks.beforeOpen = proc (spelling: string; role: Role) =
      inc opens
      if opens == 2:
        moveFile(path, dir / "mine.bin")
        writeFile(path, "THEIRS")
    let r = openPinned(path, hooks)
    check opens == 2
    check r.isChanged
    check readFile(path) == "THEIRS"

suite "an open that created the target says so (R4a, F91)":
  ## `OpenError.created`: the file exists, empty, because a handle of this open
  ## made it, however the open then failed.

  proc openRaw(path: string; hooks: OpenHooks; stop: StopSignal): Result[Win32File, OpenError] =
    let p = probe(path, rDst, noStop())
    doAssert p.isOk
    openTargetFile(path, path, targetPin(p.get), hooks = hooks, stop = stop)

  test "a stop that aborts the open after CREATE_NEW is a stop, and created":
    let path = fresh("stopcreated") / "t.bin"
    let ts = newTestStop()
    var hooks = realHooks()
    hooks.storage = proc (spelling: string; h: Handle; storage: var FileStorageInfo): uint32 =
      ts.trigger()
      995'u32                       # the cancelled call
    let r = openRaw(path, hooks, ts.sig)
    check r.isErr
    check r.error.err.kind == ekStopped
    check r.error.created
    check fileExists(path) and getFileSize(path) == 0

  test "the fact survives the buffered reopen":
    let dir = fresh("reopencreated")
    let path = dir / "t.bin"
    var hooks = realHooks()
    hooks.refuseProbe = proc (spelling: string): uint32 = 87'u32
    var opens = 0
    hooks.beforeOpen = proc (spelling: string; role: Role) =
      inc opens
      if opens == 2:
        moveFile(path, dir / "mine.bin")
        writeFile(path, "THEIRS")
    let r = openRaw(path, hooks, noStop())
    check r.isErr
    check r.error.err.kind == ekTargetChanged
    check r.error.created

  test "an open of an existing target created nothing":
    let path = fresh("existing") / "t.bin"
    writeFile(path, "OLD")
    let ts = newTestStop()
    var hooks = realHooks()
    hooks.storage = proc (spelling: string; h: Handle; storage: var FileStorageInfo): uint32 =
      ts.trigger()
      995'u32
    let r = openRaw(path, hooks, ts.sig)
    check r.isErr
    check r.error.err.kind == ekStopped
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
    hooks.reprobe = proc (path: string; role: Role; stop: StopSignal
                         ): Result[Probed, WinddError] =
      err(stoppedAt(role))
    let r = openPinned(path, hooks)
    check r.isErr
    check r.error.kind == ekStopped
    check failureClass(r.error) == ecStopped
    check "target changed" notin $r.error

  test "any other error of the re-probe is reported as itself":
    let path = danglingLink("reprobefail")
    var hooks = realHooks()
    hooks.reprobe = proc (path: string; role: Role; stop: StopSignal
                         ): Result[Probed, WinddError] =
      err(win32Error(opOpen, role, 0, 5'u32))
    let r = openPinned(path, hooks)
    check r.isErr
    check r.error.kind == ekIo
    check r.error.code == 5'u32
    check "target changed" notin $r.error

suite "the buffered reopen of a file whose identity was never read (F105)":
  test "refused as unreadable, not as a changed target; the file this run created is reported":
    # Only an open that creates (an absent target) reaches the probe with no
    # pin to hold it to, so only there can the identity be unread when the
    # unbuffered probe is refused. No container filesystem answers without an
    # identity: the readback hook takes it away.
    let path = fresh("noidreopen") / "t.bin"
    var hooks = realHooks()
    hooks.refuseProbe = proc (spelling: string): uint32 = 87'u32
    hooks.readback = proc (spelling: string; info: var HandleInfo) =
      info.identity = Identity(kind: idUnverifiable)
    let p = probe(path, rDst, noStop())
    doAssert p.isOk
    let r = openTargetFile(path, path, targetPin(p.get), hooks = hooks, stop = noStop())
    check r.isErr
    check r.error.err.kind == ekTargetRefused
    check failureClass(r.error.err) == ecUsage
    check "identity could not be read" in $r.error.err
    check "target changed" notin $r.error.err
    check path in $r.error.err
    check r.error.created
    check fileExists(path) and getFileSize(path) == 0

suite "the write probe never writes over a file that grew (F69)":
  test "a target seen empty that grows before the probe keeps its length":
    let path = fresh("grown") / "t.bin"
    writeFile(path, "")
    var hooks = realHooks()
    hooks.beforeProbe = proc (spelling: string; h: Handle) =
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
    hooks.beforeProbe = proc (spelling: string; h: Handle) = inc probed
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
    hooks.refuseProbe = proc (spelling: string): uint32 = 87'u32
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
    check r.isErr and r.error.kind == ekTargetRefused
    check not fileExists(link & ":s")
    check not fileExists(victim & ":s")
