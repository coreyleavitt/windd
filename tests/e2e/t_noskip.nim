## RFC-0003 s7: the always-dequeue completion mode through the real entry point.
## No handle in the container refuses FILE_SKIP_COMPLETION_PORT_ON_SUCCESS, so the
## producer is the seam exe (WINDD_SEAM_EXE): ".noskip." in a file's spelling
## associates that handle in always-dequeue mode, so every issue-time success also
## posts a packet the reaper must take. The copy must still be exact, and the done
## line must name the mode each side took.

import std/[os, sequtils, strutils, unittest]
import ../support/[scratch, spawn]

const K = 1024
let seamExe = getEnv("WINDD_SEAM_EXE")

proc pattern(n: int): string =
  result = newString(n)
  for i in 0 ..< n: result[i] = char(((uint64(i) + 1) * 2654435761'u64 shr 7) and 0xFF)

suite "always-dequeue forced by the seam":
  test "the seam exe exists":
    check seamExe.len > 0 and fileExists(seamExe)

  for (name, srcName, dstName, srcMode, dstMode) in [
      ("source", "src.noskip.bin", "dst.bin", "dequeue", "skip"),
      ("target", "src.bin", "dst.noskip.bin", "skip", "dequeue"),
      ("both", "src.noskip.bin", "dst.noskip.bin", "dequeue", "dequeue")]:
    for depth in [1, 8]:
      test "copies byte-exact with the " & name & " forced, depth " & $depth:
        let sp = scratchPath("noskip", srcName)
        let dp = scratchPath("noskip", dstName)
        let traceFile = scratchPath("noskip", "trace.txt")
        let data = pattern(5 * 64 * K + 123)
        writeFile(sp, data)
        removeFile(dp)
        let r = runWindd(seamExe, @["if=" & sp, "of=" & dp, "--transfer-size=64K",
                                    "--queue-depth=" & $depth],
                         env = {"WINDD_TRACE": traceFile}, merge = true)
        let trace = readTrace(traceFile)
        check r.code == 0
        check readFile(dp) == data
        let d = trace.filterIt(it.startsWith("done "))
        check d.len == 1
        if d.len == 1:
          # The forced side is the seam's doing everywhere. The unforced side takes
          # skip only where the volume allows it (the container's; a developer's
          # ReFS or exFAT scratch volume may not), so outside it reports (R2-19).
          for (side, got, want) in [("src", field(d[0], "srcmode"), srcMode),
                                    ("dst", field(d[0], "dstmode"), dstMode)]:
            if want == "skip" and not inContainer():
              if got != want: echo "note: unforced ", side, " mode is ", got, ", not skip (outside the container)"
            else:
              check got == want
        removeFile(sp)
        removeFile(dp)
