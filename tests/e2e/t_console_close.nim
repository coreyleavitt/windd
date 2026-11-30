## F9: a console close through the real exe, a real completion port and real handles.
##
## windd runs in a ConPTY pseudo console and the test closes the pseudo console
## mid-copy (ClosePseudoConsole, which makes the system send the attached
## process CTRL_CLOSE_EVENT). That event escalates the stop to the close kind:
## the pipeline cancels in-flight writes as well as reads, the engine ends the
## copy stopped, and the process exits 4 (D-stop-kind: a close is a stop, exit
## 4 like Ctrl+C). The handler returns once the main thread is done, inside the
## OS's grace period for a close handler.
##
## What survives the close is only what is outside the console: the exit code,
## the WINDD_TRACE file and the target. The summary's close notice goes to
## stderr, which is the closed console, so it is not observable and is not
## asserted (t_summary and the fixtures hold its text).
##
## Synchronised on the first progress line (the copy is under way, with reads
## and writes in flight at transfer-size 4096), no sleeps.

import std/[monotimes, os, strutils, times, unittest]
import ../support/[bigfile, scratch]
import conpty

let exe = getEnv("WINDD_EXE")

const
  xfer = 4096
  patLen = 32 * 1024 * 1024
  srcSize = 64 * 1024 * 1024 * 1024      # sparse tail: the copy outlasts the close by construction
  waitMs = 60000
  graceMs = 15000                        # the OS gives a close handler about 5 s
  closeRuns = 12                         # the exit code is a race (see the suite note), so the vector repeats

proc sourceByte(i: int): byte =
  if i < patLen: byte((i * 7 + i div 4093) mod 251) else: 0'u8

proc writeSource(path: string) =
  let f = open(path, fmWrite)
  var chunk = newSeq[byte](1024 * 1024)
  var at = 0
  while at < patLen:
    for i in 0 ..< chunk.len: chunk[i] = sourceByte(at + i)
    discard f.writeBytes(chunk, 0, chunk.len)
    at += chunk.len
  f.close()
  extendSparse(path, srcSize)

proc fileHas(path: string; size: int): bool =
  ## file[k] == sourceByte(k) for every k in 0 ..< size.
  let f = open(path, fmRead)
  defer: f.close()
  var buf = newSeq[byte](1024 * 1024)
  var k = 0
  while k < size:
    let n = min(buf.len, size - k)
    if f.readBytes(buf, 0, n) != n: return false
    for i in 0 ..< n:
      if buf[i] != sourceByte(k + i): return false
    k += n
  true

proc traceText(path: string): string =
  try: readFile(path)
  except IOError: ""

proc traceField(text, line, key: string): int64 =
  ## `key=N` on the first line of `text` that starts with `line`; -1 when absent.
  for l in text.splitLines:
    if l.startsWith(line & " "):
      for w in l.splitWhitespace:
        if w.startsWith(key & "="): return parseBiggestInt(w[key.len + 1 .. ^1])
  -1

suite "console close":
  for run in 1 .. closeRuns:
   test "run " & $run & ": closing the pseudo console mid-copy: exit 4, a done line, the target is the confirmed prefix":
    let sp = scratchPath("cc", "src.bin")
    let dp = scratchPath("cc", "dst.bin")
    let tp = scratchPath("cc", "trace.txt")
    writeSource(sp)
    removeFile(dp)
    removeFile(tp)
    putEnv("WINDD_TRACE", tp)
    putEnv("WINDD_PROGRESS_INTERVAL_MS", "1")
    var s = ptyStart("\"" & exe & "\" if=" & sp & " of=" & dp & " bs=" & $xfer &
                     " --transfer-size=" & $xfer & " status=progress", 80, 25,
                     createNewProcessGroup)
    delEnv("WINDD_TRACE")
    delEnv("WINDD_PROGRESS_INTERVAL_MS")
    check s.ok
    var why = ""
    var exited = false
    var code = -1
    var elapsedMs = -1'i64
    try:
      var waited = 0
      while not ptyOutput().contains("bytes ("):
        if ptyWait(s, 10):
          why = "windd exited before the first progress line"
          break
        waited += 10
        if waited > waitMs:
          why = "no progress line within 60 s"
          break
      if why.len == 0:
        let t0 = getMonoTime()
        let r = ptyCloseConsole(s, graceMs)
        elapsedMs = (getMonoTime() - t0).inMilliseconds
        exited = r.exited
        code = r.code
        if not exited: why = "windd still running " & $graceMs & " ms after the console close (killed)"
    finally:
      let r = ptyFinish(s)
      if why.len == 0 and not r.ok: why = r.why
    let trace = traceText(tp)
    echo "console close: exited=", exited, " code=", code, " after ", elapsedMs, " ms"
    echo trace
    if why.len > 0: echo "vector failed: ", why
    check why.len == 0
    check code == 4
    check trace.contains("\ndone ") or trace.startsWith("done ")
    let bytesIn = traceField(trace, "done", "bytesIn")
    let bytesOut = traceField(trace, "done", "bytesOut")
    check bytesOut > 0
    check bytesOut mod xfer == 0
    check bytesIn >= bytesOut
    check bytesOut < srcSize
    if bytesOut > 0 and fileExists(dp):
      # Final-length rule: the copy was stopped, so the target is cut to the
      # confirmed prefix, holding exactly the source's bytes up to bytesOut.
      check getFileSize(dp) == bytesOut
      check fileHas(dp, int(min(bytesOut, int64(getFileSize(dp)))))
    removeFile(sp)
    removeFile(dp)
    removeFile(tp)

# ---- the relaunched child (RFC-0009 s4a, fact r) ------------------------------

let seamExe = getEnv("WINDD_SEAM_EXE")

const relaunchRuns = 3

suite "console close with a relaunched child":
  ## The seam exe's parent relaunches the copy into a child that attaches to the
  ## parent's console; closing the pseudo console mid-copy sends CTRL_CLOSE to
  ## both. The parent (waiting) does not handle it and is ended by the default;
  ## the child holds its own close handler, and its watcher sees the parent die
  ## as well, which leaves `handling` alone, so the two stops race safely. The
  ## claim: the child stops with exit 4, its `done` line lands and the target is
  ## the confirmed prefix, and no process outlives the other.
  ##
  ## Oracle: the s1-probe-env unelevated smoke (fact r's control run) showed
  ## exactly this outcome for ClosePseudoConsole and for a WM_CLOSE to a conhost
  ## window: the child registered after the attach, got CTRL_CLOSE, its unlock
  ## landed within 0 ms, and parent and child were gone within about 0.4 s. This
  ## vector is the container's stand-in for the real runas case; the operator's
  ## run of fact r (`relaunch_spike.ps1 -Probe env -Fact r`) confirms that one.
  test "the seam exe exists":
    check seamExe.len > 0 and fileExists(seamExe)

  for run in 1 .. relaunchRuns:
   test "run " & $run & ": closing the pseudo console mid-copy: the child exits 4, its tail lands, nothing is left":
    let sp = scratchPath("cc", "src.limited.ctlaunch.needsrc.bin")
    let dp = scratchPath("cc", "dst.bin")
    let tp = scratchPath("cc", "trace.txt")
    writeSource(sp)
    removeFile(dp)
    removeFile(tp)
    putEnv("WINDD_TRACE", tp)
    putEnv("WINDD_PROGRESS_INTERVAL_MS", "1")
    var s = ptyStart("\"" & seamExe & "\" if=" & sp & " of=" & dp & " bs=" & $xfer &
                     " --transfer-size=" & $xfer & " status=progress", 80, 25)
    delEnv("WINDD_TRACE")
    delEnv("WINDD_PROGRESS_INTERVAL_MS")
    check s.ok
    var why = ""
    var parentExited = false
    var childEnded = false
    var childCode = -1
    var childHandle: pointer = nil
    try:
      var waited = 0
      while not ptyOutput().contains("bytes ("):
        if ptyWait(s, 10):
          why = "the run ended before the first progress line"
          break
        waited += 10
        if waited > waitMs:
          why = "no progress line within 60 s"
          break
      if why.len == 0:
        let kids = pidsWithParent(s.pid)
        if kids.len != 1: why = "expected one child of the parent, found " & $kids.len
        else:
          childHandle = openForWait(kids[0])
          if childHandle == nil: why = "could not open the child"
      if why.len == 0:
        parentExited = ptyCloseConsole(s, graceMs).exited
        childEnded = gone(childHandle, graceMs)
        childCode = if childEnded: exitOf(childHandle) else: -1
        if not parentExited: why = "the parent outlived the console close by " & $graceMs & " ms"
        elif not childEnded: why = "the child outlived the console close by " & $graceMs & " ms"
    finally:
      discard ptyFinish(s)
    let trace = traceText(tp)
    echo "relaunched console close: parent exited=", parentExited, " child code=", childCode
    echo trace
    if why.len > 0: echo "vector failed: ", why
    check why.len == 0
    check childCode == 4
    var stops: seq[string]
    for l in trace.splitLines:
      if l.startsWith("stop via="): stops.add l
    check stops.len == 1 and stops[0] in ["stop via=console", "stop via=parent-death"]
    let bytesOut = traceField(trace, "done", "bytesOut")
    check bytesOut > 0
    check bytesOut mod xfer == 0
    check bytesOut < srcSize
    if bytesOut > 0 and fileExists(dp):
      check getFileSize(dp) == bytesOut
      check fileHas(dp, int(min(bytesOut, int64(getFileSize(dp)))))
    removeFile(sp)
    removeFile(dp)
    removeFile(tp)
