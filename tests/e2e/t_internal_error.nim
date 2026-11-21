## RFC-0007 s2b gate: a Defect is a reported internal error with exit 6, whose
## message says how far the run got, with no stack. The release exe has no
## trigger: its exit 6 rests on the build-flag lint (t_compile_rules) and this
## file's seam runs, and it is asked for its help line only. The markers are
## faults.nim's; each is one phase the message claims.

import std/[os, strutils, unittest]
import ../support/[scratch, spawn]

const
  # A run past this has hung: the during-the-copy vector hangs when the drain
  # does not cancel its other slot. Long enough for a loaded container.
  hangBoundMs = 60_000
  buildBoundMs = 240_000
  K = 1024

let
  exe = getEnv("WINDD_EXE")
  seamExe = getEnv("WINDD_SEAM_EXE")
  repo = currentSourcePath().parentDir.parentDir.parentDir

proc scratch(name: string): string = scratchPath("s2b", name)

proc run(program: string; args: openArray[string]): ChildRun =
  let traceFile = scratch("trace.txt")
  result = runWindd(program, args, env = {"WINDD_TRACE": traceFile}, timeoutMs = hangBoundMs)
  result.trace = readTrace(traceFile)

proc checkReported(r: ChildRun; phrase, what: string) =
  ## Exit 6, the phase's wording and the Defect's own text on stderr, no stack.
  ## Helper procs cannot `check` (spawn.nim); these raise.
  doAssert r.code == 6, "exit " & $r.code & ": " & r.err
  doAssert r.err.startsWith("windd: internal error"), r.err
  doAssert phrase in r.err, "no '" & phrase & "' in: " & r.err
  doAssert what in r.err, "no '" & what & "' in: " & r.err
  doAssert r.err.count('\n') == 1, "more than the one line: " & r.err
  doAssert "Traceback" notin r.err and "unhandled" notin r.err, r.err
  doAssert r.outp.len == 0, r.outp

proc overflowCase(program: string): tuple[r: ChildRun; dst: string] =
  let src = scratch("a.bin")
  result.dst = scratch("b.overflowdefect.bin")
  writeFile(src, newString(64 * K))
  result.r = run(program, ["if=" & src, "of=" & result.dst, "bs=4096", "conv=fsync"])

suite "the release exe":
  test "the help names exit 6":
    let r = runWindd(exe, ["--help"])
    check r.code == 0
    check "\n  6  internal error" in r.outp.replace("\r\n", "\n")

suite "a Defect in the seam exe exits 6 and says where the run was":
  test "during the copy: an IndexDefect from a target read, the source's read pending":
    # A write at a byte offset keeps the sector's head: the staged source read
    # goes out first and hangs, then the target read's finish raises.
    let src = scratch("a.hang.bin")
    let dst = scratch("b.indexdefect.bin")
    writeFile(src, newString(64 * K))
    writeFile(dst, newString(8 * K))
    let r = run(seamExe, ["if=" & src, "of=" & dst, "bs=100", "count=1", "seek=100",
                          "oflag=seek_bytes", "conv=notrunc"])
    r.checkReported("during the copy", "index")
    # Both slots completed: the Defect reached the shell through its backstop,
    # which cancelled the hung read and drained the queue. Without the cancel the
    # drain waits for ever and the run above goes past its bound; without the
    # trace line the cancel is unobserved.
    check r.linesOf("fault ") == @["fault hang pending", "fault indexdefect raising",
                                   "fault hang cancelled"]

  test "after the copy returned: an overflow in the final flush":
    let (r, dst) = overflowCase(seamExe)
    r.checkReported("the copy loop had finished", "over")
    check readFile(dst) == newString(64 * K)

  test "before the copy: a doAssert after CREATE_NEW, and the empty target exists":
    let src = scratch("a.bin")
    let dst = scratch("b.assertdefect.bin")
    writeFile(src, newString(4 * K))
    removeFile(dst)
    let r = run(seamExe, ["if=" & src, "of=" & dst])
    r.checkReported("before the copy", "assertdefect")
    check "an empty target may have been created" in r.err
    check fileExists(dst)
    check getFileSize(dst) == 0

suite "the check lines are live":
  test "the seam exe built with --overflowChecks:off no longer exits 6":
    # The command line beats nim.cfg, so this is what removing the cfg's line
    # would do if a default ever moved; and it proves the cfg's line is what the
    # overflow vector above is standing on.
    let unchecked = scratch("unchecked.exe")
    var args = @["c", "--nimcache:" & scratch("nc"), "-o:" & unchecked, "-d:winddNobufSeam",
                 "--overflowChecks:off"]
    args.add getEnv("WINDD_BUILD_FLAGS").splitWhitespace
    args.add repo / "src" / "windd.nim"
    let built = runWindd(findExe("nim"), args, merge = true, timeoutMs = buildBoundMs)
    if built.code != 0: echo built.outp
    check built.code == 0
    let (r, _) = overflowCase(unchecked)
    check r.code == 0
    check "internal error" notin r.err
