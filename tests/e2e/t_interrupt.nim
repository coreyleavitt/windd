## s18 gate: Ctrl+Break and Ctrl+C through the real exe.
##
## windd runs in a ConPTY pseudo console, created with CREATE_NEW_PROCESS_GROUP
## (so it is its own group leader and the group id is its pid). The test
## process detaches from any console it has, attaches to the child's pseudo
## console with AttachConsole(pid), sends the event with GenerateConsoleCtrlEvent
## and detaches again before the pseudo console is closed (a client attached to
## it would block the teardown).
##
## CTRL_BREAK goes to the child's group id. CTRL_C can only be sent with group
## id 0, to every process on the console; the test process ignores it for the
## duration (SetConsoleCtrlHandler(nil, TRUE)). The child was started in a new
## group, which sets "ignore Ctrl+C" on it, so CTRL_C reaches windd only because
## windd re-enables it with SetConsoleCtrlHandler(nil, FALSE).
##
## There is no separate "a console exists" test: a test that kills a mid-copy child
## destabilised the container volume (error 1167 on the next open), so the check
## lives in the vectors, where a missing console fails `o.ok` red with the
## AttachConsole error in the message.
##
## Every wait has a timeout and a clear message, and the child is killed in the
## `finally` of each vector, so a failing test cannot hang the suite.
##
## Trap: unittest's `check` inside a helper proc does not fail the test, so
## helpers return a value and the test body checks it.

import std/[os, re, strutils, unittest]
import ../support/[bigfile, scratch]
import conpty

let exe = getEnv("WINDD_EXE")

{.push stdcall, dynlib: "kernel32.dll".}
proc AttachConsole(pid: uint32): int32 {.importc.}
proc FreeConsole(): int32 {.importc.}
proc GenerateConsoleCtrlEvent(event, group: uint32): int32 {.importc.}
proc SetConsoleCtrlHandler(handler: pointer; add: int32): int32 {.importc.}
proc GetLastError(): uint32 {.importc.}
{.pop.}

const
  xfer = 4096
  patLen = 32 * 1024 * 1024              # the part of source and target that holds a pattern
  srcSize = 64 * 1024 * 1024 * 1024      # a sparse tail of zeros follows it (see below)
  oldSize = srcSize + 1024 * 1024        # the pre-existing target is longer than any copy
  tailWindow = 4 * 1024 * 1024           # how much of the target past the copy is read back
  dstOff = 2 * xfer                      # seek=2 at bs=4096
  ctrlC = 0'u32
  ctrlBreak = 1'u32
  waitMs = 60000

proc scratch(name: string): string = scratchPath("s18", name)

proc sourceByte(i: int): byte =
  if i < patLen: byte((i * 7 + i div 4093) mod 251) else: 0'u8
proc fillerByte(i: int): byte = (if i < patLen: 0xAA'u8 else: 0'u8)

proc writePattern(path: string; size: int; pattern: proc (i: int): byte)

proc makeFile(path: string; size: int64; pattern: proc (i: int): byte) =
  ## `pattern(i)` for every i in 0 ..< size, without writing size bytes: the
  ## first patLen bytes are written, the rest is a sparse zero extension, which
  ## is what `pattern` says there. The copy therefore outlasts the interrupt
  ## by construction: 64 GiB in 4 KiB transfers is hours of copying, and the
  ## event arrives milliseconds after the first progress line (F20; at 32 MiB
  ## a fast disk could finish first).
  writePattern(path, patLen, pattern)
  extendSparse(path, size)

proc writePattern(path: string; size: int; pattern: proc (i: int): byte) =
  let f = open(path, fmWrite)
  defer: f.close()
  var chunk = newSeq[byte](1024 * 1024)
  var at = 0
  while at < size:
    let n = min(chunk.len, size - at)
    for i in 0 ..< n: chunk[i] = pattern(at + i)
    discard f.writeBytes(chunk, 0, n)
    at += n

proc fileHas(path: string; off, size: int; pattern: proc (i: int): byte): bool =
  ## file[off + k] == pattern(k) for every k in 0 ..< size.
  let f = open(path, fmRead)
  defer: f.close()
  f.setFilePos(off)
  var buf = newSeq[byte](1024 * 1024)
  var k = 0
  while k < size:
    let n = min(buf.len, size - k)
    if f.readBytes(buf, 0, n) != n: return false
    for i in 0 ..< n:
      if buf[i] != pattern(k + i): return false
    k += n
  true

proc sendEvent(pid: uint32; event: uint32): string =
  ## "" on success, else what failed. Detaches again before returning.
  discard FreeConsole()
  if AttachConsole(pid) == 0:
    return "AttachConsole(" & $pid & ") failed, error " & $GetLastError() &
           " (no console to send a ctrl event through)"
  # The test process must not be killed by the CTRL_C it sends to group 0.
  discard SetConsoleCtrlHandler(nil, 1)
  let group = if event == ctrlC: 0'u32 else: pid
  let sent = GenerateConsoleCtrlEvent(event, group)
  let err = GetLastError()
  discard FreeConsole()
  # Ctrl+C stays ignored for the life of the test process: delivery to group 0 is
  # asynchronous and re-enabling it here raced the event (the test died with
  # STATUS_CONTROL_C_EXIT in about one run in four).
  if sent == 0:
    "GenerateConsoleCtrlEvent(" & $event & ", " & $group & ") failed, error " & $err
  else: ""

type Interrupted = object
  ok: bool                # the vector ran to a clean teardown
  why: string
  code: int
  n: int                  # N from the summary, -1 when absent
  text: string            # the console text with escape sequences removed

let progressSeen = re"[0-9]+ bytes \("
let csi = re"\x1B\[[0-9;?]*[A-Za-z]"
let osc = re"\x1B\][^\x07]*\x07"
let summaryRe = re"([0-9]+)\+0 records in\r\n([0-9]+)\+0 records out\r\n([0-9]+) bytes \("

proc waitProgress(s: PtySession): string =
  ## Synchronise: the first progress line proves the copy is under way (and the
  ## child is attached to its console). "" when seen, else what went wrong.
  var waited = 0
  while not ptyOutput().contains(progressSeen):
    if ptyWait(s, 10): return "windd exited before the first progress line"
    waited += 10
    if waited > waitMs: return "no progress line within 60 s"

proc interrupt(event: uint32; extra: string; sp, dp: string): Interrupted =
  result.n = -1
  putEnv("WINDD_PROGRESS_INTERVAL_MS", "1")
  var s = ptyStart("\"" & exe & "\" if=" & sp & " of=" & dp & " bs=" & $xfer &
                   " seek=2 --transfer-size=" & $xfer & " status=progress" & extra,
                   80, 25, createNewProcessGroup)
  delEnv("WINDD_PROGRESS_INTERVAL_MS")
  if not s.ok:
    result.why = s.why
    return
  try:
    let started = waitProgress(s)
    if started.len > 0:
      result.why = started
      return
    let sent = sendEvent(s.pid, event)
    if sent.len > 0:
      result.why = sent
      return
    if not ptyWait(s, uint32(waitMs)):
      result.why = "windd still running 60 s after the event (killed)"
      return
    result.code = ptyExitCode(s)
  finally:
    let r = ptyFinish(s)
    if result.why.len == 0:
      result.ok = r.ok
      result.why = r.why
    result.text = r.raw.replace(osc, "").replace(csi, "")
    var m: array[3, string]
    if result.text.find(summaryRe, m) >= 0 and m[0] == m[1]:
      result.n = parseInt(m[0]) * xfer

suite "interrupt":
  let sp = scratch("src.bin")
  makeFile(sp, srcSize, sourceByte)

  for (name, event) in [("CTRL_BREAK", ctrlBreak), ("CTRL_C", ctrlC)]:
    test name & " finishes the in-flight transfer and exits 4 with the confirmed prefix":
      let dp = scratch("dst.bin")
      makeFile(dp, oldSize, fillerByte)
      let o = interrupt(event, "", sp, dp)
      if not o.ok: echo name, " vector failed: ", o.why, "\n", o.text
      check o.ok
      check o.code == 4
      check o.n > 0
      check o.n mod xfer == 0
      check o.n < srcSize
      if o.n > 0 and o.n < srcSize:
        check getFileSize(dp) == dstOff + o.n
        check fileHas(dp, 0, dstOff, fillerByte)
        check fileHas(dp, dstOff, o.n, sourceByte)
      removeFile(dp)

  test "conv=notrunc keeps the longer target and the bytes past the copy":
    let dp = scratch("dst.bin")
    makeFile(dp, oldSize, fillerByte)
    let o = interrupt(ctrlBreak, " conv=notrunc", sp, dp)
    if not o.ok: echo "notrunc vector failed: ", o.why, "\n", o.text
    check o.ok
    check o.code == 4
    check o.n > 0
    check o.n < srcSize
    if o.n > 0 and o.n < srcSize:
      check getFileSize(dp) == oldSize
      check fileHas(dp, 0, dstOff, fillerByte)
      check fileHas(dp, dstOff, o.n, sourceByte)
      # The bytes just past the copy (a window; the rest is 64 GiB of sparse zeros).
      check fileHas(dp, dstOff + o.n, min(oldSize - dstOff - o.n, tailWindow), fillerByte)
    removeFile(dp)

  removeFile(sp)

proc traceHas(path, needle: string): bool =
  try: needle in readFile(path)
  except IOError: false

suite "interrupt reaches a blocked read":
  ## R2b (F56): the source's read never completes (".hang." in its spelling,
  ## seam exe), so only the stop event can end the copy: the loop-top flag
  ## check never runs while the engine waits. Red if cli stops handing the
  ## process's stop signal to the engine, or the handler stops setting its
  ## event. Synchronised on the trace line the hung read itself writes when it
  ## is pending (R3c, F77): the loop-top check has been passed by then, so the
  ## press can only end the copy through the event.
  let seamExe = getEnv("WINDD_SEAM_EXE")

  test "the seam exe exists":
    check seamExe.len > 0 and fileExists(seamExe)

  for (name, event) in [("CTRL_BREAK", ctrlBreak), ("CTRL_C", ctrlC)]:
    test name & " ends a copy blocked in a source read: exit 4 within the bound":
      let sp = scratch("src.hang.bin")
      let dp = scratch("dst.bin")
      let tp = scratch("trace.txt")
      writeFile(sp, newString(1024 * 1024))
      putEnv("WINDD_TRACE", tp)
      var s = ptyStart("\"" & seamExe & "\" if=" & sp & " of=" & dp & " bs=4096", 80, 25,
                       createNewProcessGroup)
      delEnv("WINDD_TRACE")
      check s.ok
      var why = ""
      var code = -1
      try:
        var waited = 0
        while not traceHas(tp, "fault hang pending"):
          if ptyWait(s, 20):
            why = "windd exited before the read was pending"
            break
          waited += 20
          if waited > waitMs:
            why = "no pending-read trace line within 60 s"
            break
        if why.len == 0:
          why = sendEvent(s.pid, event)
        if why.len == 0:
          if ptyWait(s, 15000): code = ptyExitCode(s)
          else: why = "windd still blocked 15 s after the event (killed)"
      finally:
        discard ptyFinish(s)
      if why.len > 0: echo name, " vector failed: ", why
      check why.len == 0
      check code == 4
      removeFile(sp)
      removeFile(dp)
      removeFile(tp)

suite "interrupt reaches a blocked source probe":
  ## R4b (F90): the source's open-time read probe never completes (".hangprobe."
  ## in its spelling, seam exe: a read on a pipe nobody writes to), so only the
  ## stop can end it. Synchronised on the trace line the fault writes when the
  ## probe is about to read. Red if the probe waits in GetOverlappedResult
  ## alone: the process then stays blocked and the vector is killed at its bound.
  let seamExe = getEnv("WINDD_SEAM_EXE")

  for (name, event) in [("CTRL_BREAK", ctrlBreak), ("CTRL_C", ctrlC)]:
    test name & " ends an open blocked in the source's read probe: exit 4, interrupted":
      let sp = scratch("src.hangprobe.bin")
      let dp = scratch("dst.bin")
      let tp = scratch("trace.txt")
      writeFile(sp, newString(1024 * 1024))
      putEnv("WINDD_TRACE", tp)
      var s = ptyStart("\"" & seamExe & "\" if=" & sp & " of=" & dp & " bs=4096", 80, 25,
                       createNewProcessGroup)
      delEnv("WINDD_TRACE")
      check s.ok
      var why = ""
      var code = -1
      var text = ""
      try:
        var waited = 0
        while not traceHas(tp, "fault hangprobe pending"):
          if ptyWait(s, 20):
            why = "windd exited before the probe read was pending"
            break
          waited += 20
          if waited > waitMs:
            why = "no pending-probe trace line within 60 s"
            break
        if why.len == 0:
          why = sendEvent(s.pid, event)
        if why.len == 0:
          if ptyWait(s, 15000): code = ptyExitCode(s)
          else: why = "windd still blocked 15 s after the event (killed)"
      finally:
        text = ptyFinish(s).raw.replace(osc, "").replace(csi, "")
      if why.len > 0: echo name, " vector failed: ", why
      check why.len == 0
      check code == 4
      check "interrupted" in text
      check not fileExists(dp)          # a stop in the source's open never reaches the target
      removeFile(sp)
      removeFile(dp)
      removeFile(tp)

suite "interrupt before the copy":
  ## R3a (F75): a press during the pre-copy phase that lands between blocked
  ## calls cancels nothing; it is seen where the cancellable region closes, so
  ## the target is not truncated and the first byte does not move. The seam
  ## exe's ".stall." operand waits 3 s before its open, with no call to cancel.
  ## Synchronised on the stall's own trace line. A press during the SOURCE's
  ## stall is R4a (F89): the stop is checked before the target open, which then
  ## never runs, so an absent target is not even created.
  let seamExe = getEnv("WINDD_SEAM_EXE")
  const oldLen = 1024 * 1024
  const srcLen = 16 * 1024

  proc pressDuringStall(dp: string; event: uint32;
                        srcName = "early.src.bin"): tuple[why: string, code: int, text: string] =
    let sp = scratch(srcName)
    let tp = scratch("early.trace.txt")
    writeFile(sp, newString(srcLen))
    putEnv("WINDD_TRACE", tp)
    var s = ptyStart("\"" & seamExe & "\" if=" & sp & " of=" & dp & " bs=4096", 80, 25,
                     createNewProcessGroup)
    delEnv("WINDD_TRACE")
    result.code = -1
    if not s.ok:
      result.why = s.why
      return
    try:
      var waited = 0
      while not traceHas(tp, "fault stall pending"):
        if ptyWait(s, 20):
          result.why = "windd exited before the open stalled"
          return
        waited += 20
        if waited > waitMs:
          result.why = "no stall trace line within 60 s"
          return
      result.why = sendEvent(s.pid, event)
      if result.why.len == 0:
        if ptyWait(s, 15000): result.code = ptyExitCode(s)
        else: result.why = "windd still running 15 s after the event (killed)"
    finally:
      let r = ptyFinish(s)
      result.text = r.raw.replace(osc, "").replace(csi, "")
      removeFile(sp)
      removeFile(tp)

  test "a press before the region closes leaves an existing target untouched and exits 4":
    let dp = scratch("early.stall.dst.bin")
    writeFile(dp, 'A'.repeat(oldLen))
    let o = pressDuringStall(dp, ctrlC)
    if o.why.len > 0: echo "vector failed: ", o.why, "\n", o.text
    check o.why.len == 0
    check o.code == 4
    check getFileSize(dp) == oldLen
    let unchanged = readFile(dp) == 'A'.repeat(oldLen)   # a bool: a failure must not echo 1 MiB
    check unchanged
    check "interrupted before the copy started" in o.text
    removeFile(dp)

  test "a press before the region closes on an absent target says it was created, empty":
    let dp = scratch("early.stall.new.bin")
    removeFile(dp)
    let o = pressDuringStall(dp, ctrlC)
    if o.why.len > 0: echo "vector failed: ", o.why, "\n", o.text
    check o.why.len == 0
    check o.code == 4
    check fileExists(dp) and getFileSize(dp) == 0
    check "was created" in o.text
    removeFile(dp)

  test "a press during the source's open: the target open never runs, so an absent target is not created":
    let dp = scratch("early.new.bin")
    removeFile(dp)
    let o = pressDuringStall(dp, ctrlC, "early.stall.src.bin")
    let made = fileExists(dp)
    removeFile(dp)
    if o.why.len > 0: echo "vector failed: ", o.why, "\n", o.text
    check o.why.len == 0
    check o.code == 4
    check not made
    check "interrupted before the copy started; nothing was copied" in o.text
    check "was created" notin o.text

  test "a press during the source's open leaves an existing target untouched":
    let dp = scratch("early.old.bin")
    writeFile(dp, 'A'.repeat(oldLen))
    let o = pressDuringStall(dp, ctrlC, "early.stall.src.bin")
    if o.why.len > 0: echo "vector failed: ", o.why, "\n", o.text
    check o.why.len == 0
    check o.code == 4
    check getFileSize(dp) == oldLen
    removeFile(dp)

suite "interrupt after the target was created (R4a, F91)":
  ## The target open created the file (CREATE_NEW) and a stop then aborts it:
  ## the file is left empty, and the message says so. ".blockunit." blocks the
  ## sector-size query, which runs after the handle exists.
  let seamExe = getEnv("WINDD_SEAM_EXE")

  # The buffered reopen takes no sector size from a failed query (a buffered
  # handle needs no alignment), so the cancelled query is absorbed there and
  # the stop is seen where the pre-copy region closes: the same exit and the
  # same empty target, said as "before the copy started".
  for (how, marker, said) in [
      ("the first open", "created.blockunit.dst.bin",
       "interrupted while opening; the empty target "),
      ("the buffered reopen after a refused unbuffered open",
       "created.nobuf.blockunit.dst.bin",
       "interrupted before the copy started; nothing was copied; the empty target ")]:
    test "CTRL_C during " & how & " (blocked sector-size query): exit 4, interrupted while opening, the empty target was created":
      let sp = scratch("created.src.bin")
      let dp = scratch(marker)
      let tp = scratch("created.trace.txt")
      writeFile(sp, newString(16 * 1024))
      removeFile(dp)
      putEnv("WINDD_TRACE", tp)
      var s = ptyStart("\"" & seamExe & "\" if=" & sp & " of=" & dp & " bs=4096", 300, 25,
                       createNewProcessGroup)
      delEnv("WINDD_TRACE")
      check s.ok
      var why = ""
      var code = -1
      var text = ""
      try:
        var waited = 0
        while not traceHas(tp, "fault blockunit pending"):
          if ptyWait(s, 20):
            why = "windd exited before the query blocked"
            break
          waited += 20
          if waited > waitMs:
            why = "the query never blocked (60 s)"
            break
        if why.len == 0:
          why = sendEvent(s.pid, ctrlC)
        if why.len == 0:
          if ptyWait(s, 15000): code = ptyExitCode(s)
          else: why = "windd still blocked 15 s after the event (killed)"
      finally:
        let r = ptyFinish(s)
        text = r.raw.replace(osc, "").replace(csi, "")
      let made = fileExists(dp) and getFileSize(dp) == 0
      if why.len > 0: echo "vector failed: ", why, "\n", text
      check why.len == 0
      check code == 4
      let flat = text.replace("\r\n", "").replace("\n", "")
      check said & dp & " was created" in flat
      check made
      removeFile(sp)
      removeFile(dp)
      removeFile(tp)

suite "interrupt in a blocked synchronous call":
  ## R3c (F77): the target's open blocks in a real synchronous Win32 call
  ## (".blockopen.", seam exe: ConnectNamedPipe on a private pipe nothing
  ## ever connects to) inside the pre-copy region. Nothing but the handler's
  ## CancelSynchronousIo can release it, so the run ends only if the wiring
  ## through windd.exe works: installInterrupt's duplicated thread handle, the
  ## region, and the cancel. The cancelled call's 995 becomes the open's stop
  ## (sbStopped), which cli reports as the interrupt and exits 4 on; had cli
  ## mapped it to the I/O error path the exit would be 2 and the text a
  ## failure. The open was refused before it reached the file, so an existing
  ## target is untouched. Bounded: a removed cancel leaves windd blocked, and
  ## the vector kills it after 15 s and fails.
  let seamExe = getEnv("WINDD_SEAM_EXE")
  const oldLen = 1024 * 1024

  for (name, event) in [("CTRL_C", ctrlC), ("CTRL_BREAK", ctrlBreak)]:
    test name & " releases a blocked open: exit 4, interrupted while opening, target untouched":
      let sp = scratch("blocked.src.bin")
      let dp = scratch("blocked.blockopen.dst.bin")
      let tp = scratch("blocked.trace.txt")
      writeFile(sp, newString(16 * 1024))
      writeFile(dp, 'A'.repeat(oldLen))
      putEnv("WINDD_TRACE", tp)
      var s = ptyStart("\"" & seamExe & "\" if=" & sp & " of=" & dp & " bs=4096", 80, 25,
                       createNewProcessGroup)
      delEnv("WINDD_TRACE")
      check s.ok
      var why = ""
      var code = -1
      var text = ""
      try:
        var waited = 0
        while not traceHas(tp, "fault blockopen pending"):
          if ptyWait(s, 20):
            why = "windd exited before the open blocked"
            break
          waited += 20
          if waited > waitMs:
            why = "the open never blocked (60 s)"
            break
        if why.len == 0:
          why = sendEvent(s.pid, event)
        if why.len == 0:
          if ptyWait(s, 15000): code = ptyExitCode(s)
          else: why = "windd still blocked 15 s after the event (killed)"
      finally:
        let r = ptyFinish(s)
        text = r.raw.replace(osc, "").replace(csi, "")
      if why.len > 0: echo name, " vector failed: ", why, "\n", text
      check why.len == 0
      check code == 4
      check "interrupted while opening" in text
      check getFileSize(dp) == oldLen
      let unchanged = readFile(dp) == 'A'.repeat(oldLen)
      check unchanged
      removeFile(sp)
      removeFile(dp)
      removeFile(tp)

suite "a stop and a failing flush meet (RFC-0001 exit table: 3 beats 4)":
  ## conv=fsync flushes after a stop too (the CLI's step, after the copy returns),
  ## so a stopped copy whose target flush fails ends with exit 3 and the flush
  ## message, not 4. The stop is a real press on a source read that never
  ## completes (".hang."); the flush failure is ".flushfail." on the target. The
  ## control has the same stop and a flush that works: exit 4.
  let seamExe = getEnv("WINDD_SEAM_EXE")

  proc stopAfterFlush(dstName: string): tuple[why: string, code: int, text: string] =
    let sp = scratch("flush.src.hang.bin")
    let dp = scratch(dstName)
    let tp = scratch("flush.trace.txt")
    writeFile(sp, newString(1024 * 1024))
    putEnv("WINDD_TRACE", tp)
    var s = ptyStart("\"" & seamExe & "\" if=" & sp & " of=" & dp & " bs=4096 conv=fsync", 80, 25,
                     createNewProcessGroup)
    delEnv("WINDD_TRACE")
    result.code = -1
    if not s.ok:
      result.why = s.why
      return
    try:
      var waited = 0
      while not traceHas(tp, "fault hang pending"):
        if ptyWait(s, 20):
          result.why = "windd exited before the read was pending"
          break
        waited += 20
        if waited > waitMs:
          result.why = "no pending-read trace line within 60 s"
          break
      if result.why.len == 0:
        result.why = sendEvent(s.pid, ctrlC)
      if result.why.len == 0:
        if ptyWait(s, 15000): result.code = ptyExitCode(s)
        else: result.why = "windd still blocked 15 s after the event (killed)"
    finally:
      let r = ptyFinish(s)
      result.text = r.raw.replace(osc, "").replace(csi, "")
      removeFile(sp)
      removeFile(dp)
      removeFile(tp)

  test "a stop and a failing flush: exit 3, the flush named":
    let o = stopAfterFlush("flush.dst.flushfail.bin")
    if o.why.len > 0: echo "vector failed: ", o.why, "\n", o.text
    check o.why.len == 0
    check o.code == 3
    check "flushing target" in o.text
    check "(error 1117)" in o.text

  test "a stop and a flush that works: exit 4":
    let o = stopAfterFlush("flush.dst.bin")
    if o.why.len > 0: echo "vector failed: ", o.why, "\n", o.text
    check o.why.len == 0
    check o.code == 4
    check "flushing target" notin o.text
