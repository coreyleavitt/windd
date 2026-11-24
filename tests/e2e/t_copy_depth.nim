## RFC-0003 s19 gate: depth above 1 through the real entry point. Every trace
## vector (the ones t_golden_trace compares to its goldens) runs at --queue-depth
## 1, 2 and 8: the target bytes, the exit code and the summary are the depth-1
## run's, and the xfer line reports the shape tune and fit give. A compressed
## file target is one deep (KB156932), reported by the notice and the trace.

import std/[options, os, osproc, sequtils, strutils, unittest]
import windd/shape
import ../support/[scratch, spawn, trace_vectors]

let exe = getEnv("WINDD_EXE")
const K = 1024

proc fill(n: int): string =
  result = newString(n)
  for i in 0 ..< n: result[i] = char(((uint64(i) + 1) * 2654435761'u64 shr 7) and 0xFF)

type Seen = object
  run: ChildRun
  target: string          ## the target's bytes after the run; "" for nul

proc runAt(v: TraceVector; depth: int): Seen =
  ## trace_vectors.runVector, keeping the target's bytes and adding the depth.
  let src = scratchPath("s19", "src.bin")
  let dst = if v.toNul: "nul" else: scratchPath("s19", "dst.bin")
  let traceFile = scratchPath("s19", "trace.txt")
  writeFile(src, fill(v.srcSize))
  if v.dstSize >= 0: writeFile(dst, fill(v.dstSize))
  result.run = runWindd(exe, @["if=" & src, "of=" & dst, "--queue-depth=" & $depth] & v.args,
                        env = {"WINDD_TRACE": traceFile}, merge = true)
  result.run.trace = readTrace(traceFile)
  if not v.toNul:
    result.target = readFile(dst)
    removeFile(dst)
  removeFile(src)

proc summaryOf(r: ChildRun): seq[string] =
  ## The records lines and the byte count; the timing words are the machine's.
  for l in r.outp.splitLines:
    if l.len == 0: continue
    result.add(if " copied, " in l: l[0 ..< l.find(" copied, ")] else: l)

suite "the golden vectors at depth":
  for v in vectors():
    test v.name:
      let base = runAt(v, 1)
      check base.run.code == 0
      for depth in [2, 8]:
        let at = runAt(v, depth)
        check at.run.code == base.run.code
        check at.target == base.target
        check summaryOf(at.run) == summaryOf(base.run)
        let x = at.run.linesOf("xfer ")
        check x.len == 1
        # No endpoint here is bounded (nul included) and nothing nears the
        # budget: tune and fit leave the full ring.
        let want = tune(some(Depth(depth)), none(Depth), none(Depth)).shape
        check field(x[0], "rdepth") == $int(want.readDepth)
        check field(x[0], "wdepth") == $int(want.writeDepth)
        check field(x[0], "asked") == $depth
        check field(x[0], "slots") == $(int(want.readDepth) + int(want.writeDepth) + 1)
        echo "  ", v.name, " depth ", depth, ": ", x[0]
        # The same plan and bytes at depth 1 are the depth-1 trace's.
        check at.run.linesOf("done ").len == 1
        check field(at.run.linesOf("done ")[0], "bytesOut") ==
              field(base.run.linesOf("done ")[0], "bytesOut")

suite "the default depth":
  # D-provisional-default as amended in s20: nothing asked is depth 8 on both
  # sides, with its 17-slot ring, and `asked` says none. The gate of the mutation
  # row "default depth 1".
  for v in vectors():
    test v.name:
      let src = scratchPath("s20", "src.bin")
      let dst = if v.toNul: "nul" else: scratchPath("s20", "dst.bin")
      let traceFile = scratchPath("s20", "trace.txt")
      writeFile(src, fill(v.srcSize))
      if v.dstSize >= 0: writeFile(dst, fill(v.dstSize))
      let r = runWindd(exe, @["if=" & src, "of=" & dst] & v.args,
                       env = {"WINDD_TRACE": traceFile}, merge = true)
      let tr = readTrace(traceFile)
      check r.code == 0
      let x = tr.filterIt(it.startsWith("xfer "))
      check x.len == 1
      check field(x[0], "rdepth") == "8"
      check field(x[0], "wdepth") == "8"
      check field(x[0], "asked") == "none"
      check field(x[0], "slots") == "17"
      if not v.toNul: removeFile(dst)
      removeFile(src)

  test "a compressed file target defaults to 8 reads and one write, with no notice":
    let src = scratchPath("s20", "csrc.bin")
    let dst = scratchPath("s20", "cdst.bin")
    let traceFile = scratchPath("s20", "ctrace.txt")
    writeFile(src, fill(1024 * K))
    writeFile(dst, fill(1024 * K))
    let (_, rc) = execCmdEx("compact /c \"" & dst & "\"")
    if rc != 0 and not inContainer():
      skip()      # outside the container the scratch volume may not compress
    else:
      check rc == 0
      let r = runWindd(exe, @["if=" & src, "of=" & dst, "conv=notrunc"],
                       env = {"WINDD_TRACE": traceFile})
      let x = readTrace(traceFile).filterIt(it.startsWith("xfer "))
      check r.code == 0
      check x.len == 1
      check field(x[0], "rdepth") == "8"
      check field(x[0], "wdepth") == "1"
      check field(x[0], "asked") == "none"
      check field(x[0], "slots") == "10"
      check "queue depth reduced" notin r.err

suite "a compressed target":
  test "a compressed file takes one write in flight and says so":
    let src = scratchPath("s19", "csrc.bin")
    let dst = scratchPath("s19", "cdst.bin")
    let traceFile = scratchPath("s19", "ctrace.txt")
    writeFile(src, fill(1024 * K))
    writeFile(dst, fill(1024 * K))
    let (_, rc) = execCmdEx("compact /c \"" & dst & "\"")
    if rc != 0 and not inContainer():
      skip()      # outside the container the scratch volume may not compress
    else:
      check rc == 0
      let r = runWindd(exe, @["if=" & src, "of=" & dst, "conv=notrunc", "--queue-depth=8"],
                       env = {"WINDD_TRACE": traceFile})
      let tr = readTrace(traceFile)
      check r.code == 0
      check readFile(dst) == fill(1024 * K)
      let x = tr.filterIt(it.startsWith("xfer "))
      check x.len == 1
      check field(x[0], "rdepth") == "8"
      check field(x[0], "wdepth") == "1"
      check field(x[0], "asked") == "8"
      check field(x[0], "slots") == "10"
      check "windd: queue depth reduced from 8 to 1 on the target: " &
            "it cannot run more than 1 in flight" in r.err
