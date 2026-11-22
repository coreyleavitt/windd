## s16 gate: errors and exit codes through the real exe.
##
## Exit 3 is produced by a byte-range lock the test holds on the source
## (LockFileEx through a second handle), so windd's read fails with
## ERROR_LOCK_VIOLATION at a known offset. The engine is synchronous: it reads,
## writes and confirms one transfer at a time, so the prefix before the lock is
## exactly the transfers that finished.
##
## Exit 2 is produced by holding the source or the target open with share mode
## 0, so windd's open fails with ERROR_SHARING_VIOLATION.
##
## "Source shorter than planned" cannot come from a count past the end (that is
## clamped to the source, as GNU does; see the s5 handoff note), so the test
## shrinks the source while windd is copying it. See the last suite for how that
## is synchronised.

import std/[os, osproc, sequtils, strutils, unittest]
import ../support/[scratch, spawn]

const
  K = 1024
  GENERIC_READ = 0x80000000'u32
  GENERIC_WRITE = 0x40000000'u32
  FILE_SHARE_READ = 1'u32
  FILE_SHARE_WRITE = 2'u32
  OPEN_EXISTING = 3'u32
  CREATE_ALWAYS = 2'u32
  FILE_ATTRIBUTE_NORMAL = 0x80'u32
  LOCKFILE_FAIL_IMMEDIATELY = 1'u32
  LOCKFILE_EXCLUSIVE_LOCK = 2'u32
  ERROR_SHARING_VIOLATION = 32
  ERROR_LOCK_VIOLATION = 33
  lockText = "The process cannot access the file because another process has " &
             "locked a portion of the file"
  sharingText = "The process cannot access the file because it is being used " &
                "by another process"

type
  Overlapped {.pure.} = object
    internal, internalHigh: uint
    offset, offsetHigh: uint32
    hEvent: pointer

{.push stdcall, dynlib: "kernel32".}
proc CreateFileW(name: pointer; access, share: uint32; sa: pointer; disp, flags: uint32;
                 tmpl: pointer): pointer {.importc.}
proc CloseHandle(h: pointer): int32 {.importc.}
proc LockFileEx(h: pointer; flags, reserved, lenLow, lenHigh: uint32;
                ov: ptr Overlapped): int32 {.importc.}
proc SetFilePointerEx(h: pointer; dist: int64; newPos: ptr int64; whence: uint32): int32 {.importc.}
proc SetEndOfFile(h: pointer): int32 {.importc.}
proc WriteFile(h: pointer; buf: pointer; n: uint32; written: ptr uint32; ov: pointer): int32 {.importc.}
proc GetLastError(): uint32 {.importc.}
{.pop.}

let exe = getEnv("WINDD_EXE")
let invalidHandle = cast[pointer](-1)

proc patternAt(i: int; seed: int): char =
  ## Non-repeating bytes, never zero, so a zero in a result is always padding.
  char(((uint64(i + seed) + 1) * 2654435761'u64 shr 7) mod 255 + 1)

proc pattern(n: int; seed = 0; first = 0): string =
  result = newString(n)
  for i in 0 ..< n: result[i] = patternAt(first + i, seed)

proc scratch(name: string): string = scratchPath("s16", name)

proc wide(s: string): seq[uint16] =
  for c in s: result.add uint16(ord(c))       # the scratch names are ASCII
  result.add 0

proc openHandle(path: string; access, share, disp: uint32): pointer =
  var w = wide(path)
  CreateFileW(addr w[0], access, share, nil, disp, FILE_ATTRIBUTE_NORMAL, nil)

proc run(args: openArray[string]): ChildRun = runWindd(exe, args)

proc errLines(s: string): seq[string] =
  s.strip(leading = false, trailing = true, chars = {'\n', '\r'}).splitLines

proc writeBytes(path, data: string) = writeFile(path, data)

proc lockRange(h: pointer; off, len: int64): bool =
  var ov = Overlapped(offset: uint32(off and 0xFFFFFFFF'i64), offsetHigh: uint32(off shr 32))
  LockFileEx(h, LOCKFILE_EXCLUSIVE_LOCK or LOCKFILE_FAIL_IMMEDIATELY, 0,
             uint32(len and 0xFFFFFFFF'i64), uint32(len shr 32), addr ov) != 0

suite "WINDD_EXE":
  test "names a built exe":
    check exe.len > 0
    check fileExists(exe)

suite "exit 3: a locked source range":
  ## T is the transfer size. The source is 5T long and [2T, 3T) is locked, so
  ## the reads of [0, T) and [T, 2T) succeed and the read at 2T fails.
  const T = 64 * K
  let tArg = "--transfer-size=" & $T
  let src = pattern(5 * T)

  proc withLockedSource(body: proc (sp: string) {.closure.}) =
    let sp = scratch("src.bin")
    writeBytes(sp, src)
    let h = openHandle(sp, GENERIC_READ, FILE_SHARE_READ or FILE_SHARE_WRITE, OPEN_EXISTING)
    doAssert h != invalidHandle, "could not open the source for locking"
    doAssert lockRange(h, 2 * T, T), "LockFileEx failed"
    try: body(sp)
    finally:
      discard CloseHandle(h)
      removeFile(sp)

  proc messageOk(r: ChildRun;sp: string; copied: int): bool =
    ## The message line, then GNU's three summary lines with the confirmed bytes.
    let l = r.err.errLines
    result = l.len == 4 and
      l[0] == "windd: reading source " & sp & " at offset " & $(2 * T) & ": " &
              lockText & " (error " & $ERROR_LOCK_VIOLATION & ")" and
      l[1] == $(copied div 512) & "+0 records in" and
      l[2] == $(copied div 512) & "+0 records out" and
      l[3].startsWith($copied & " bytes (")
    if not result: echo "    stderr was:\n", r.err

  test "onto an absent target: exit 3, the message, 2T copied, a target of exactly 2T":
    withLockedSource proc (sp: string) =
      let dp = scratch("dst.bin")
      let r = run(@["if=" & sp, "of=" & dp, tArg])
      check r.code == 3
      check messageOk(r, sp, 2 * T)
      check fileExists(dp)
      check getFileSize(dp) == 2 * T
      check readFile(dp) == src[0 ..< 2 * T]
      removeFile(dp)

  test "seek onto a longer target, truncate mode: dstOff + 2T bytes, bytes below dstOff kept":
    # RFC-0001 "Length of the target": in truncate mode setEof(dstOff) runs
    # before the first write, bytes below dstOff are kept, and on every exit
    # path the length is dstOff + the confirmed prefix.
    withLockedSource proc (sp: string) =
      let dp = scratch("dst.bin")
      const dstOff = 4096
      let old = pattern(6 * T, seed = 7)
      writeBytes(dp, old)
      let r = run(@["if=" & sp, "of=" & dp, "seek=" & $dstOff, "oflag=seek_bytes", tArg])
      check r.code == 3
      check messageOk(r, sp, 2 * T)
      check getFileSize(dp) == dstOff + 2 * T
      let got = readFile(dp)
      check got[0 ..< dstOff] == old[0 ..< dstOff]
      check got[dstOff ..< dstOff + 2 * T] == src[0 ..< 2 * T]
      removeFile(dp)

  test "seek onto a longer target, conv=notrunc: the old length stays, bytes past the copy kept":
    # RFC-0001 "Length of the target": under notrunc the final length is
    # max(oldLen, dstOff + confirmed). GNU keeps the bytes past the copy, so the
    # target is NOT cut to dstOff + 2T. The brief's "exactly dstOff + 2T" holds
    # for the absent and truncate cases above; here the RFC's rule decides.
    withLockedSource proc (sp: string) =
      let dp = scratch("dst.bin")
      const dstOff = 4096
      let old = pattern(6 * T, seed = 7)
      writeBytes(dp, old)
      let r = run(@["if=" & sp, "of=" & dp, "seek=" & $dstOff, "oflag=seek_bytes",
                    "conv=notrunc", tArg])
      check r.code == 3
      check messageOk(r, sp, 2 * T)
      check getFileSize(dp) == old.len
      var want = old
      for i in 0 ..< 2 * T: want[dstOff + i] = src[i]
      check readFile(dp) == want
      removeFile(dp)

  test "the lock is on the source only: the same copy without it succeeds":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeBytes(sp, src)
    let r = run(@["if=" & sp, "of=" & dp, tArg])
    check r.code == 0
    check readFile(dp) == src
    removeFile(sp)
    removeFile(dp)

suite "exit 2: a source whose open-time probe fails":
  test "a source locked at offset 0: exit 2 opening the source, nothing written":
    # The unbuffered probe reads the first unit; the lock refuses it, which is
    # a failure to open, not a copy that began and failed at offset 0.
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeBytes(sp, pattern(4 * K))
    let h = openHandle(sp, GENERIC_READ, FILE_SHARE_READ or FILE_SHARE_WRITE, OPEN_EXISTING)
    doAssert h != invalidHandle, "could not open the source for locking"
    doAssert lockRange(h, 0, 4 * K), "LockFileEx failed"
    let r = run(@["if=" & sp, "of=" & dp])
    discard CloseHandle(h)
    check r.code == 2
    check "windd: opening source " & sp & ": " in r.err
    check "(error " & $ERROR_LOCK_VIOLATION & ")" in r.err
    check "reading source" notin r.err
    check not fileExists(dp) or getFileSize(dp) == 0
    removeFile(sp)
    if fileExists(dp): removeFile(dp)

suite "exit 2: a sharing violation on open":
  test "a source held with share mode 0: exit 2, names the source, creates nothing":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeBytes(sp, pattern(4 * K))
    let h = openHandle(sp, GENERIC_READ, 0, OPEN_EXISTING)
    check h != invalidHandle
    let r = run(@["if=" & sp, "of=" & dp])
    discard CloseHandle(h)
    check r.code == 2
    check r.err.errLines == @["windd: opening source " & sp & ": " & sharingText &
                              " (error " & $ERROR_SHARING_VIOLATION & ")"]
    check not fileExists(dp)
    removeFile(sp)

  test "a target held with share mode 0: exit 2, names the target, leaves it untouched":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeBytes(sp, pattern(4 * K))
    let held = pattern(3 * K, seed = 3)
    writeBytes(dp, held)
    let h = openHandle(dp, GENERIC_READ or GENERIC_WRITE, 0, OPEN_EXISTING)
    check h != invalidHandle
    let r = run(@["if=" & sp, "of=" & dp])
    discard CloseHandle(h)
    check r.code == 2
    check r.err.errLines == @["windd: opening target " & dp & ": " & sharingText &
                              " (error " & $ERROR_SHARING_VIOLATION & ")"]
    check readFile(dp) == held            # not truncated, not written
    removeFile(sp)
    removeFile(dp)

suite "trace on a failed open (s25)":
  test "a target open failure keeps the source open line in the trace":
    let sp = scratch("src.bin")
    let dp = scratch("nodir") / "dst.bin"      # the directory does not exist
    writeBytes(sp, pattern(4 * K))
    let traceFile = scratch("trace.txt")
    let code = runWindd(exe, ["if=" & sp, "of=" & dp], env = {"WINDD_TRACE": traceFile}).code
    check code == 2
    let lines = readFile(traceFile).splitLines
    removeFile(traceFile)
    var srcOpens: seq[string]
    for l in lines:
      if l.startsWith("open role=src"): srcOpens.add l
      check not l.startsWith("open role=dst")
    check srcOpens.len == 1
    if srcOpens.len == 1:
      var mode = -1
      for part in srcOpens[0].splitWhitespace:
        if part.startsWith("mode="): mode = parseHexInt(part[5 .. ^1])
      check mode >= 0 and (mode and 0x8) != 0
    removeFile(sp)

suite "elevation hint (s17): the container is elevated, so none appears":
  ## ContainerAdministrator is elevated; the hint exists only for a
  ## non-elevated token, which tests/host/unelevated_errors.ps1 covers.
  ##
  ## What these vectors do and do not prove. Every `hintText notin err` check
  ## here is satisfied by ANY implementation, because under an elevated token
  ## the hint is withheld whatever the endpoint kind or spelling: a
  ## decision that hints on every device, or on every file, still passes them.
  ## They are NOT mutation killers for the hint. They prove only the other
  ## facts asserted beside it: the exit code (2), `(error 5)`, the message
  ## names the failing step (`opening source`), and, for the probe vector, that
  ## the denial came from the zero-access probe (no `probe role=src` line) and
  ## no target was created. The hint's true and false sides are killed by the
  ## demoted vectors in tests/host/unelevated_errors.ps1 (and the truth table in
  ## t_elevation_hint.nim), per the RFC-0001 mutation table.
  const hintText = "run from an elevated prompt"

  test "an access-denied file open: exit 2, error 5, no hint":
    let sp = scratch("denied.bin")
    let dp = scratch("dst.bin")
    writeBytes(sp, pattern(4 * K))
    let (_, rc) = execCmdEx("icacls \"" & sp & "\" /deny *S-1-1-0:(RD)")
    require rc == 0
    var r: ChildRun
    try:
      r = run(@["if=" & sp, "of=" & dp])
    finally:
      discard execCmdEx("icacls \"" & sp & "\" /remove:d *S-1-1-0")
    check r.code == 2
    check r.err.contains("(error 5)")
    check r.err.contains("opening source")
    check hintText notin r.err

  test "a file-path source whose zero-access probe is denied: exit 2, error 5, no hint (s27)":
    # Denying read-attributes alone does not stop the probe (the container
    # token passes it); denying SYNCHRONIZE does, because CreateFile adds that
    # right to even a zero-access synchronous open. The probe line is absent
    # from the trace, which proves the denial came from the probe and not from
    # the later open.
    # Limit (by construction: the token here is elevated, so
    # the hint is withheld whatever isDeviceEndpoint says): passing
    # `true` for it at cli.nim's source complainProbe leaves this vector green.
    # It proves the probe-stage denial (exit 2, error 5, no probe line) and the
    # message, and NOT the absence of the hint, which is killable only under a
    # non-elevated token (tests/host/unelevated_errors.ps1, S-denied vector).
    let sp = scratch("probedenied.bin")
    let dp = scratch("dst.bin")
    writeBytes(sp, pattern(4 * K))
    let (_, rc) = execCmdEx("icacls \"" & sp & "\" /deny *S-1-1-0:(S)")
    require rc == 0
    let traceFile = scratch("trace.txt")
    var denied: ChildRun
    try:
      denied = runWindd(exe, ["if=" & sp, "of=" & dp], env = {"WINDD_TRACE": traceFile})
    finally:
      discard execCmdEx("icacls \"" & sp & "\" /remove:d *S-1-1-0")
    let err = denied.err
    let code = denied.code
    check code == 2
    check err.contains("(error 5)")
    check err.contains("opening source")
    check hintText notin err
    let traced = if fileExists(traceFile): readFile(traceFile) else: ""
    check "probe role=src" notin traced
    check not fileExists(dp)
    removeFile(traceFile)
    removeFile(sp)

  test "a device endpoint that fails to open under the elevated token carries no hint":
    # Whatever the container does with a physical drive (it may open, or fail
    # with some code), an elevated process never gets the hint.
    for spell in ["if=vol:C", "if=disk:0", "if=\\\\.\\C:", "if=\\\\.\\PhysicalDrive0"]:
      let r = run(@[spell, "of=nul", "count=1"])
      echo spell, " in the container: exit ", r.code, " stderr: ", r.err.strip
      check hintText notin r.err

suite "share modes (F26)":
  ## RFC-0001 Opening: a file source opens with FILE_SHARE_READ | WRITE |
  ## DELETE, a file target with FILE_SHARE_READ only, so no other writer can
  ## interleave with the copy.
  ##
  ## The copy is held mid-flight the way the shrinking-source test holds it:
  ## the stderr drain parks after the first progress line, windd blocks in its
  ## own progress write, and both of its handles are open for as long as the
  ## test needs. No sleep, no race.
  const T = 4096
  const total = 8 * 1024 * K

  proc fillSource(path: string) =
    let f = open(path, fmWrite)
    var at = 0
    while at < total:
      f.write pattern(1024 * K, first = at)
      at += 1024 * K
    f.close()

  test "while windd holds the target, a second writer is refused and a reader is not":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    fillSource(sp)
    let c = spawn(exe, ["if=" & sp, "of=" & dp, "--transfer-size=" & $T, "status=progress"],
                  env = {"WINDD_PROGRESS_INTERVAL_MS": "1"}, holdErrLines = 1)
    let parked = c.waitParked(60000)
    check parked
    if parked:
      check c.errText.contains(" copied, ")   # a confirmed transfer: both files are open
      # A second writer, whatever it shares, conflicts with windd's share mode.
      for share in [FILE_SHARE_READ, FILE_SHARE_READ or FILE_SHARE_WRITE]:
        let w = openHandle(dp, GENERIC_WRITE, share, OPEN_EXISTING)
        let code = GetLastError()
        check w == invalidHandle
        check code == uint32(ERROR_SHARING_VIOLATION)
        if w != invalidHandle: discard CloseHandle(w)
      # A reader is allowed: the target is share-read.
      let rd = openHandle(dp, GENERIC_READ, FILE_SHARE_READ or FILE_SHARE_WRITE, OPEN_EXISTING)
      check rd != invalidHandle
      if rd != invalidHandle: discard CloseHandle(rd)
      # The source is not exclusive: a writer may open it (dd never blocks others).
      let sw = openHandle(sp, GENERIC_WRITE, FILE_SHARE_READ or FILE_SHARE_WRITE, OPEN_EXISTING)
      check sw != invalidHandle
      if sw != invalidHandle: discard CloseHandle(sw)
    c.kill()
    c.release()
    discard c.finishOk()
    removeFile(sp)
    removeFile(dp)

  test "a target already open for writing by another process: exit 2, untouched":
    # The other direction: windd asks for write access with share-read only, so
    # an existing writer (even one that shares write) is a sharing violation.
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeBytes(sp, pattern(4 * K))
    let held = pattern(3 * K, seed = 3)
    writeBytes(dp, held)
    let h = openHandle(dp, GENERIC_WRITE, FILE_SHARE_READ or FILE_SHARE_WRITE, OPEN_EXISTING)
    check h != invalidHandle
    let r = run(@["if=" & sp, "of=" & dp])
    discard CloseHandle(h)
    check r.code == 2
    check r.err.errLines == @["windd: opening target " & dp & ": " & sharingText &
                              " (error " & $ERROR_SHARING_VIOLATION & ")"]
    check readFile(dp) == held
    removeFile(sp)
    removeFile(dp)

suite "a source shorter than planned":
  ## The planner clamps a count past the end to the source (GNU), so the only
  ## way a source is shorter than planned is that it shrinks after the plan.
  ##
  ## Synchronisation, which needs no sleep and no race: windd runs with
  ## status=progress and a 1 ms interval, so it writes a progress line to its
  ## stderr about every millisecond. The test reads exactly one line and stops
  ## reading. A pipe holds a few KiB, so windd soon blocks in its own progress
  ## write; the 64 MiB copy at 4 KiB per transfer is tens of thousands of
  ## transfers, far more than can finish before that. A progress line is only
  ## written after a transfer is confirmed, so receiving the first line proves
  ## the copy loop is running, and the stalled windd cannot reach the end. The
  ## test then truncates the source through its own handle and drains stderr
  ## to release windd. Where windd was when it blocked varies; the assertions
  ## hold for any such position.
  const
    T = 4096
    total = 64 * 1024 * K
    shrunkTo = 1024 * K + 100

  test "the source shrinks mid-copy: exit 3, in words, with the confirmed prefix":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    block:
      let f = open(sp, fmWrite)
      var at = 0
      while at < total:
        let n = min(1024 * K, total - at)
        f.write pattern(n, first = at)
        at += n
      f.close()
    # The stderr drain parks after the first line (holdErrLines), so windd soon
    # blocks in its own progress write: `waitParked` is the synchronisation.
    let c = spawn(exe, ["if=" & sp, "of=" & dp, "--transfer-size=" & $T, "status=progress"],
                  env = {"WINDD_PROGRESS_INTERVAL_MS": "1"}, holdErrLines = 1)
    let parked = c.waitParked(60000)
    check parked
    if parked:
      check c.errText.contains(" copied, ")  # a confirmed transfer, so the loop runs
      let h = openHandle(sp, GENERIC_WRITE, FILE_SHARE_READ or FILE_SHARE_WRITE, OPEN_EXISTING)
      check h != invalidHandle
      var newPos: int64
      check SetFilePointerEx(h, shrunkTo, addr newPos, 0) != 0
      check SetEndOfFile(h) != 0
      discard CloseHandle(h)
    else:
      c.kill()
    c.release()
    let fin = c.finishOk()
    let rest = fin.err
    let code = fin.code

    check code == 3
    # Lines after the progress ones: the message, the ending notices of a copy
    # at depth (RFC-0003 s18: reads still in flight when the source shrank may
    # fail too, and are drained and counted), then the three summary lines.
    let l = rest.errLines
    var at = -1
    for i, s in l:
      if s.startsWith("windd: reading source "): at = i
    check at >= 0 and at + 4 <= l.len
    for i in at + 1 ..< l.len - 3:
      check l[i].startsWith("windd: ") and " after the copy's ending was decided; the first: " in l[i]
    let sum = l.len - 3          # records in, records out, bytes
    let prefix = "windd: reading source " & sp & " at offset "
    if at >= 0 and l[at].startsWith(prefix):
      check l[at].endsWith(": source shorter than planned (changed during the copy?)")
      check "(error " notin l[at]            # windd's own condition, code 0
      let tail = l[at][prefix.len .. ^1]
      let offset = parseInt(tail.split(':')[0])
      check offset mod T == 0
      check offset >= T
      check offset <= total
      check l[sum + 2].startsWith($offset & " bytes (")
      # D-error-key: bytesIn >= bytesOut, since windows read past the failed
      # one are dropped unwritten; the records out are the confirmed prefix.
      check l[sum + 1] == $(offset div 512) & "+0 records out"
      check l[sum].endsWith("+0 records in")
      if l[sum].endsWith("+0 records in"):
        check parseInt(l[sum].split('+')[0]) >= offset div 512
      check getFileSize(dp) == offset
      # Byte-equal to the source's prefix, which the pattern defines.
      let f = open(dp, fmRead)
      var pos = 0
      var same = true
      var buf = newString(1024 * K)
      while pos < offset and same:
        let n = min(buf.len, offset - pos)
        buf.setLen(n)
        same = f.readBuffer(addr buf[0], n) == n and buf == pattern(n, first = pos)
        pos += n
      f.close()
      check same
    removeFile(sp)
    removeFile(dp)

suite "exit 2: the transfer buffers cannot be allocated (F1)":
  ## ".allocfail." in the target spelling (seam build) makes the window
  ## allocation fail with ERROR_NOT_ENOUGH_MEMORY (8), as VirtualAlloc does for
  ## bs=4G on a commit-limited machine. It happens after the open and before
  ## any byte moves: an open-class failure, exit 2, an existing target intact.
  let seamExe = getEnv("WINDD_SEAM_EXE")

  proc runSeam(args: openArray[string]): ChildRun = runWindd(seamExe, args)

  test "is a windd error with exit 2, not a Nim trace, and writes nothing":
    check seamExe.len > 0 and fileExists(seamExe)
    let sp = scratch("src.bin")
    let dp = scratch("dst.allocfail.bin")
    writeBytes(sp, pattern(256 * K))
    writeBytes(dp, pattern(300 * K, seed = 7))
    let r = runSeam(@["if=" & sp, "of=" & dp, "conv=notrunc"])
    check r.code == 2
    check "windd: allocating the transfer buffers: " in r.err
    check "bytes requested" in r.err
    check "(error 8)" in r.err
    check "smaller bs=" in r.err
    check "Traceback" notin r.err and "SIGSEGV" notin r.err and "Error: unhandled" notin r.err
    check readFile(dp) == pattern(300 * K, seed = 7)
    removeFile(sp)
    removeFile(dp)

  test "without the marker the same build copies":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeBytes(sp, pattern(256 * K))
    check runSeam(@["if=" & sp, "of=" & dp]).code == 0
    check readFile(dp) == pattern(256 * K)
    removeFile(sp)
    removeFile(dp)

suite "a target that is not what the probe saw (F66, F46)":
  ## ".swap." (seam exe) replaces the file at the target between the probe and
  ## the data open: an existing target is moved aside and a different file put
  ## in its place; an absent one appears. Either way the run is refused as a
  ## changed target (exit 1, a usage-class refusal: nothing was written), names
  ## the target, and neither the new file nor the old one is touched.
  let seamExe = getEnv("WINDD_SEAM_EXE")

  proc runSeam(args: openArray[string]): ChildRun = runWindd(seamExe, args)

  test "an existing target swapped for another file: identity mismatch, both files intact":
    let sp = scratch("src.bin")
    let dp = scratch("dst.swap.bin")
    discard track(dp & ".swapped")
    writeBytes(sp, pattern(64 * K))
    writeBytes(dp, pattern(64 * K, seed = 5))
    let r = runSeam(@["if=" & sp, "of=" & dp])
    check r.code == 1
    check r.err.errLines[0] == "windd: target changed while opening, so nothing was written: " & dp
    check "records in" notin r.err           # no copy started
    check readFile(dp) == "THEIRS"
    check readFile(dp & ".swapped") == pattern(64 * K, seed = 5)

  test "an absent target that appears before the create: target changed, the new file intact":
    let sp = scratch("src.bin")
    let dp = scratch("dst2.swap.bin")
    discard track(dp & ".swapped")
    writeBytes(sp, pattern(64 * K))
    removeFile(dp)
    let r = runSeam(@["if=" & sp, "of=" & dp])
    check r.code == 1
    check r.err.errLines[0] == "windd: target changed while opening, so nothing was written: " & dp
    check readFile(dp) == "THEIRS"
    check not fileExists(dp & ".swapped")

suite "a dangling link at the target (F103)":
  ## The leaf is a symbolic link to nothing: not a race, and not something to
  ## create through (that would create the link's target). The container token
  ## is elevated, so mklink can make it.

  test "of=<dangling symlink>: exit 1, said to be a link, and nothing is created behind it":
    let sp = scratch("src.bin")
    let link = scratch("dangling.lnk")
    let victim = scratch("victim.bin")
    writeBytes(sp, pattern(64 * K))
    let (o, c) = execCmdEx("cmd /c mklink \"" & link & "\" \"" & victim & "\"")
    require c == 0
    let r = run(@["if=" & sp, "of=" & link])
    check r.code == 1
    check "symbolic link or junction whose target does not exist" in r.err
    check "target changed" notin r.err
    check not fileExists(victim)

  test "of=<link>:<new stream>: exit 1, said to be a stream on a link, and nothing is created":
    let sp = scratch("src.bin")
    let link = scratch("streamlink.lnk")
    let victim = scratch("streamvictim.bin")
    writeBytes(sp, pattern(64 * K))
    writeBytes(victim, pattern(K))
    let (o, c) = execCmdEx("cmd /c mklink \"" & link & "\" \"" & victim & "\"")
    require c == 0
    let dp = link & ":s"
    let r = run(@["if=" & sp, "of=" & dp])
    check r.code == 1
    check r.err.errLines[0] == "windd: opening target " & dp & ": the target names a new stream " &
      "of a symbolic link or junction; windd does not create a stream on a link"
    check not fileExists(victim & ":s")

suite "an identity that cannot be read, through the seam exe (F105)":
  ## ".noident." (seam build) takes the identity from the handle the open read,
  ## as a provider that answers no identity query would; no container
  ## filesystem does. The plan refuses a side whose identity it cannot check,
  ## and the buffered reopen of a file this run created has no identity to hold
  ## it to. Both are refusals (exit 1) after the open created the target.
  let seamExe = getEnv("WINDD_SEAM_EXE")

  proc runSeam(args: openArray[string]): ChildRun = runWindd(seamExe, args)

  test "a source with no identity: the plan refuses, exit 1, nothing is written":
    let sp = scratch("src.noident.bin")
    let dp = scratch("dst.bin")
    writeBytes(sp, pattern(64 * K))
    let r = runSeam(@["if=" & sp, "of=" & dp])
    check r.code == 1
    check "the source's identity could not be established" in r.err
    check getFileSize(dp) == 0      # the open created it; the plan refused before a byte moved
    removeFile(sp)
    removeFile(dp)

  test "a target with no identity: the plan refuses, exit 1, the created target is reported":
    let sp = scratch("src.bin")
    let dp = scratch("dst.noident.bin")
    writeBytes(sp, pattern(64 * K))
    let r = runSeam(@["if=" & sp, "of=" & dp])
    check r.code == 1
    check "the target's identity could not be established" in r.err
    check getFileSize(dp) == 0
    removeFile(sp)
    removeFile(dp)

  test "without the marker the same build copies":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeBytes(sp, pattern(64 * K))
    check runSeam(@["if=" & sp, "of=" & dp]).code == 0
    removeFile(sp)
    removeFile(dp)

  test "a target created with no identity whose unbuffered probe is refused is not reopened":
    let sp = scratch("src.bin")
    let dp = scratch("dst.noident.probefail.bin")
    writeBytes(sp, pattern(64 * K))
    let r = runSeam(@["if=" & sp, "of=" & dp])
    check r.code == 1
    check "so it cannot be checked on the buffered reopen" in r.err
    check "target changed" notin r.err
    check fileExists(dp) and getFileSize(dp) == 0
    removeFile(sp)
    removeFile(dp)

suite "trace values with whitespace are quoted (amends RFC-0001 Trace)":
  test "a spelling with a space reads back whole from the open line":
    let sp = scratch("a src with spaces.bin")
    let dp = scratch("a dst with spaces.bin")
    writeBytes(sp, pattern(4 * K))
    let traceFile = scratch("quoted.trace.txt")
    let r = runWindd(exe, ["if=" & sp, "of=" & dp], env = {"WINDD_TRACE": traceFile})
    check r.code == 0
    let opens = readTrace(traceFile).filterIt(it.startsWith("open role="))
    check opens.len == 2
    if opens.len == 2:
      check field(opens[0], "endpoint") == sp
      check field(opens[1], "endpoint") == dp
      check field(opens[0], "kind") == "file"
      check field(opens[1], "id") != ""
    removeFile(sp)
    removeFile(dp)

suite "exit 2: the session's completion port cannot be created (RFC-0003 s12)":
  ## ".portfail." in the target spelling (seam build) makes the port's creation
  ## fail as a handle or memory quota would. It is the first step of a copy
  ## command, before any probe or open: exit 2, nothing created or touched.
  let seamExe = getEnv("WINDD_SEAM_EXE")

  test "is a windd error with exit 2 and the golden text, and writes nothing":
    check seamExe.len > 0 and fileExists(seamExe)
    let sp = scratch("src.bin")
    let dp = scratch("dst.portfail.bin")
    writeBytes(sp, pattern(256 * K))
    removeFile(dp)
    let r = runWindd(seamExe, @["if=" & sp, "of=" & dp])
    let golden = currentSourcePath().parentDir.parentDir / "golden" / "error-port-failure.txt"
    check r.code == 2
    check r.err == readFile(golden)
    check not fileExists(dp)
    removeFile(sp)
