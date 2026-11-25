## s19 gate: a filesystem that refuses unbuffered I/O is opened buffered, and
## only then; the exact endpoint is named in the summary and the trace.
##
## No filesystem in the container refuses FILE_FLAG_NO_BUFFERING (handoff
## environment probe), so the producer is the compile-time seam in a separate
## test build of the exe (WINDD_SEAM_EXE): a path containing ".nobuf." has its
## unbuffered open refused with ERROR_INVALID_PARAMETER, ".probefail." fails
## the open-time probe, ".midfail." fails a later transfer. The release exe
## (WINDD_EXE) is also run, to prove it ignores every marker.

import std/[os, sequtils, strutils, unittest]
import ../support/[scratch, spawn]
import windd/faults

const
  fileNoIntermediateBuffering = 0x08
  K = 1024
  reason = "The parameter is incorrect"

let exe = getEnv("WINDD_EXE")
let seamExe = getEnv("WINDD_SEAM_EXE")

proc pattern(n: int; seed = 0): string =
  result = newString(n)
  for i in 0 ..< n:
    result[i] = char(((uint64(i + seed) + 1) * 2654435761'u64 shr 7) and 0xFF)

proc scratch(name: string): string = scratchPath("s19", name)

proc run(program: string; args: openArray[string]): ChildRun =
  let traceFile = scratch("trace.txt")
  let c = runWindd(program, args, env = {"WINDD_TRACE": traceFile}, merge = true)
  result = c
  result.trace = readTrace(traceFile)

proc hasBuffering(line: string): bool =
  ## The kernel's own FileModeInformation says the cache is in play.
  let v = field(line, "mode")
  doAssert v.startsWith("0x"), "no mode in: " & line
  (parseHexInt(v) and fileNoIntermediateBuffering) == 0

proc openLine(r: ChildRun; role: string): string =
  let ls = r.trace.filterIt(it.startsWith("open role=" & role))
  doAssert ls.len == 1, "open lines for " & role & ": " & $ls
  ls[0]

proc noticeLines(r: ChildRun): seq[string] =
  r.output.splitLines.filterIt("was opened buffered" in it)

proc notice(role, spelling: string): string =
  "windd: " & role & " " & spelling & " was opened buffered (the filesystem " &
    "refused unbuffered I/O: " & reason & ")"

proc checkBuffered(r: ChildRun; role: string; buffered: bool) =
  ## Helper procs cannot `check`; this raises instead.
  let line = r.openLine(role)
  doAssert field(line, "buffered") == (if buffered: "1" else: "0"),
           role & " buffered flag wrong in: " & line
  doAssert hasBuffering(line) == buffered,
           role & " mode DWORD disagrees with buffered in: " & line

proc summaryAfterNotice(r: ChildRun): bool =
  let n = r.output.find("was opened buffered")
  let s = r.output.find("records in")
  n >= 0 and s > n

const size = 3 * 64 * K

suite "fallback, release exe":
  test "the exe and the seam exe exist":
    check exe.len > 0 and fileExists(exe)
    check seamExe.len > 0 and fileExists(seamExe)

  test "the release exe ignores every marker: unbuffered, nothing named":
    # `markers` is faults.nim's own table, so a new fault cannot be forgotten.
    # conv=fsync so the flush a target's marker would fail is exercised too.
    for marker in markers:
      let src = scratch("a" & marker & "bin")
      let dst = scratch("b" & marker & "bin")
      let data = pattern(size)
      writeFile(src, data)
      let r = run(exe, ["if=" & src, "of=" & dst, "--transfer-size=64K", "conv=fsync"])
      check r.code == 0
      check readFile(dst) == data
      check r.noticeLines.len == 0
      r.checkBuffered("src", false)
      r.checkBuffered("dst", false)
      removeFile(src)
      removeFile(dst)

  test "the release exe does not contain the marker strings; the seam exe does":
    # Ignoring a marker is not enough: the fault code must not be linked.
    let release = readFile(exe)
    let seamBin = readFile(seamExe)
    for marker in markers:
      check marker notin release
      check marker in seamBin

suite "fallback, seam exe":
  test "unmarked paths stay unbuffered and say nothing":
    let src = scratch("plain.bin")
    let dst = scratch("plain.out")
    let data = pattern(size)
    writeFile(src, data)
    let r = run(seamExe, ["if=" & src, "of=" & dst, "--transfer-size=64K"])
    check r.code == 0
    check readFile(dst) == data
    check r.noticeLines.len == 0
    r.checkBuffered("src", false)
    r.checkBuffered("dst", false)
    removeFile(src)
    removeFile(dst)

  test "source refused at open: only the source is buffered":
    let src = scratch("s.nobuf.bin")
    let dst = scratch("d.out")
    let data = pattern(size)
    writeFile(src, data)
    let r = run(seamExe, ["if=" & src, "of=" & dst, "--transfer-size=64K"])
    check r.code == 0
    check readFile(dst) == data
    check r.noticeLines == @[notice("source", src)]
    check r.summaryAfterNotice
    r.checkBuffered("src", true)
    r.checkBuffered("dst", false)
    removeFile(src)
    removeFile(dst)

  test "status=none silences the buffered notice; every other status prints it":
    let src = scratch("s.nobuf.bin")
    let dst = scratch("d.out")
    let data = pattern(size)
    writeFile(src, data)
    let silent = run(seamExe, ["if=" & src, "of=" & dst, "--transfer-size=64K", "status=none"])
    check silent.code == 0
    check readFile(dst) == data
    check silent.noticeLines.len == 0
    silent.checkBuffered("src", true)       # the fallback happened; only the notice is silent
    removeFile(dst)
    for status in ["noxfer", "progress"]:
      let r = run(seamExe, ["if=" & src, "of=" & dst, "--transfer-size=64K", "status=" & status])
      check r.code == 0
      check readFile(dst) == data
      check r.noticeLines == @[notice("source", src)]
      removeFile(dst)
    removeFile(src)

  test "target refused at open: only the target is buffered":
    let src = scratch("s.bin")
    let dst = scratch("d.nobuf.out")
    let data = pattern(size)
    writeFile(src, data)
    let r = run(seamExe, ["if=" & src, "of=" & dst, "--transfer-size=64K"])
    check r.code == 0
    check readFile(dst) == data
    check r.noticeLines == @[notice("target", dst)]
    check r.summaryAfterNotice
    r.checkBuffered("src", false)
    r.checkBuffered("dst", true)
    removeFile(src)
    removeFile(dst)

  test "both refused: both named, both buffered":
    let src = scratch("s.nobuf.bin")
    let dst = scratch("d.nobuf.out")
    let data = pattern(size)
    writeFile(src, data)
    let r = run(seamExe, ["if=" & src, "of=" & dst, "--transfer-size=64K"])
    check r.code == 0
    check readFile(dst) == data
    check r.noticeLines == @[notice("source", src), notice("target", dst)]
    check r.summaryAfterNotice
    r.checkBuffered("src", true)
    r.checkBuffered("dst", true)
    removeFile(src)
    removeFile(dst)

  test "a buffered target with an unaligned length still copies exactly":
    let src = scratch("s.bin")
    let dst = scratch("d.nobuf.out")
    let old = pattern(size, 7)
    let data = pattern(100 * K + 17, 3)
    writeFile(src, data)
    writeFile(dst, old)
    let r = run(seamExe, ["if=" & src, "of=" & dst, "conv=notrunc",
                          "--transfer-size=64K"])
    check r.code == 0
    check readFile(dst) == data & old[data.len .. ^1]
    check r.noticeLines == @[notice("target", dst)]
    removeFile(src)
    removeFile(dst)

  test "the open-time probe refusing also falls back (source)":
    let src = scratch("s.probefail.bin")
    let dst = scratch("d.out")
    let data = pattern(size)
    writeFile(src, data)
    let r = run(seamExe, ["if=" & src, "of=" & dst, "--transfer-size=64K"])
    check r.code == 0
    check readFile(dst) == data
    check r.noticeLines == @[notice("source", src)]
    r.checkBuffered("src", true)
    r.checkBuffered("dst", false)
    removeFile(src)
    removeFile(dst)

  test "the probe reads an existing target back and never modifies it":
    let src = scratch("s.bin")
    let dst = scratch("d.probefail.out")
    let old = pattern(size, 9)
    let data = pattern(64 * K, 1)
    writeFile(src, data)
    writeFile(dst, old)
    let r = run(seamExe, ["if=" & src, "of=" & dst, "conv=notrunc",
                          "--transfer-size=64K"])
    check r.code == 0
    check readFile(dst) == data & old[data.len .. ^1]
    check r.noticeLines == @[notice("target", dst)]
    r.checkBuffered("src", false)
    r.checkBuffered("dst", true)
    removeFile(src)
    removeFile(dst)

  test "a mid-copy 87 on the source is exit 3, never a fallback":
    let src = scratch("s.midfail.bin")
    let dst = scratch("d.out")
    writeFile(src, pattern(size))
    let r = run(seamExe, ["if=" & src, "of=" & dst, "--transfer-size=64K"])
    check r.code == 3
    check r.noticeLines.len == 0
    check "(error 87)" in r.output
    r.checkBuffered("src", false)
    r.checkBuffered("dst", false)
    removeFile(src)
    removeFile(dst)

  test "a mid-copy 87 on the target is exit 3, never a fallback":
    let src = scratch("s.bin")
    let dst = scratch("d.midfail.out")
    writeFile(src, pattern(size))
    let r = run(seamExe, ["if=" & src, "of=" & dst, "--transfer-size=64K"])
    check r.code == 3
    check r.noticeLines.len == 0
    check "(error 87)" in r.output
    r.checkBuffered("src", false)
    r.checkBuffered("dst", false)
    removeFile(src)
    removeFile(dst)

suite "iflag=direct / oflag=direct forbid the fallback (s22)":
  test "a refused source with iflag=direct is exit 2 naming the source":
    let src = scratch("s.nobuf.bin")
    let dst = scratch("d.out")
    writeFile(src, pattern(size))
    let r = run(seamExe, ["if=" & src, "of=" & dst, "iflag=direct", "--transfer-size=64K"])
    check r.code == 2
    check "opening source " & src in r.output
    check "iflag=direct" in r.output
    check "(error 87)" in r.output
    check r.noticeLines.len == 0
    check not fileExists(dst) or getFileSize(dst) == 0
    removeFile(src)
    if fileExists(dst): removeFile(dst)

  test "a refused target with oflag=direct is exit 2 and the target is untouched":
    let src = scratch("s.bin")
    let dst = scratch("d.nobuf.out")
    let old = pattern(size, 5)
    writeFile(src, pattern(size))
    writeFile(dst, old)
    let r = run(seamExe, ["if=" & src, "of=" & dst, "oflag=direct", "--transfer-size=64K"])
    check r.code == 2
    check "opening target " & dst in r.output
    check "oflag=direct" in r.output
    check "(error 87)" in r.output
    check r.noticeLines.len == 0
    check readFile(dst) == old
    removeFile(src)
    removeFile(dst)

  test "a probe refusal on the source with iflag=direct is exit 2":
    let src = scratch("s.probefail.bin")
    let dst = scratch("d.out")
    writeFile(src, pattern(size))
    let r = run(seamExe, ["if=" & src, "of=" & dst, "iflag=direct", "--transfer-size=64K"])
    check r.code == 2
    check "opening source " & src in r.output
    check "iflag=direct" in r.output
    removeFile(src)
    if fileExists(dst): removeFile(dst)

  test "direct is per role: oflag=direct leaves a refused source falling back":
    let src = scratch("s.nobuf.bin")
    let dst = scratch("d.out")
    let data = pattern(size)
    writeFile(src, data)
    let r = run(seamExe, ["if=" & src, "of=" & dst, "oflag=direct", "--transfer-size=64K"])
    check r.code == 0
    check readFile(dst) == data
    check r.noticeLines == @[notice("source", src)]
    r.checkBuffered("src", true)
    r.checkBuffered("dst", false)
    removeFile(src)
    removeFile(dst)

  test "unmarked with both direct flags: exit 0, unbuffered on both handles":
    let src = scratch("s.bin")
    let dst = scratch("d.out")
    let data = pattern(size)
    writeFile(src, data)
    let r = run(exe, ["if=" & src, "of=" & dst, "iflag=direct", "oflag=direct",
                      "--transfer-size=64K"])
    check r.code == 0
    check readFile(dst) == data
    check r.noticeLines.len == 0
    r.checkBuffered("src", false)
    r.checkBuffered("dst", false)
    removeFile(src)
    removeFile(dst)

  test "help describes direct as a requirement and exit 1 as nothing written":
    let r = run(exe, ["--help"])
    check r.code == 0
    check "require unbuffered I/O on the source (fail rather than fall back)" in r.output
    check "require unbuffered I/O on the target (fail rather than fall back)" in r.output
    check "accepted, no effect (I/O is always unbuffered)" notin r.output
    check "usage error or refusal (" in r.output
    check "nothing was written" in r.output

suite "a target shorter than one unit is probed too (s23)":
  # ".ioref." models a redirector that accepts the unbuffered open and then
  # refuses every unbuffered I/O with 87. Before s23 a new or short target was
  # never probed, so the refusal surfaced at the first write as exit 3.
  test "an absent target falls back, byte-exact":
    let src = scratch("s.bin")
    let dst = scratch("d.ioref.out")
    let data = pattern(100 * K + 17, 2)
    writeFile(src, data)
    let r = run(seamExe, ["if=" & src, "of=" & dst, "--transfer-size=64K"])
    check r.code == 0
    check readFile(dst) == data
    check r.noticeLines == @[notice("target", dst)]
    check r.summaryAfterNotice
    r.checkBuffered("src", false)
    r.checkBuffered("dst", true)
    removeFile(src)
    removeFile(dst)

  test "an existing empty target falls back, byte-exact":
    let src = scratch("s.bin")
    let dst = scratch("d.ioref.out")
    let data = pattern(3 * K, 4)
    writeFile(src, data)
    writeFile(dst, "")
    let r = run(seamExe, ["if=" & src, "of=" & dst, "--transfer-size=64K"])
    check r.code == 0
    check readFile(dst) == data
    check r.noticeLines == @[notice("target", dst)]
    r.checkBuffered("dst", true)
    removeFile(src)
    removeFile(dst)

  test "a 100-byte target under conv=notrunc keeps its bytes":
    let src = scratch("s.bin")
    let dst = scratch("d.ioref.out")
    let old = pattern(100, 6)
    let data = pattern(1000, 8)
    writeFile(src, data)
    writeFile(dst, old)
    let r = run(seamExe, ["if=" & src, "of=" & dst, "conv=notrunc", "seek=1",
                          "--transfer-size=64K"])
    check r.code == 0
    check readFile(dst) == old & newString(512 - 100) & data
    check r.noticeLines == @[notice("target", dst)]
    r.checkBuffered("dst", true)
    removeFile(src)
    removeFile(dst)

  test "a refused short source also falls back":
    let src = scratch("s.ioref.bin")
    let dst = scratch("d.out")
    let data = pattern(100, 1)
    writeFile(src, data)
    let r = run(seamExe, ["if=" & src, "of=" & dst])
    check r.code == 0
    check readFile(dst) == data
    check r.noticeLines == @[notice("source", src)]
    removeFile(src)
    removeFile(dst)

  test "a mid-copy 87 on a new target is still exit 3":
    let src = scratch("s.bin")
    let dst = scratch("d.midfail.out")
    writeFile(src, pattern(size))
    let r = run(seamExe, ["if=" & src, "of=" & dst, "--transfer-size=64K"])
    check r.code == 3
    check r.noticeLines.len == 0
    removeFile(src)
    removeFile(dst)

  test "release exe: a fresh target stays unbuffered and ends exactly the payload":
    for n in [0, 1, 100, 511, 512, 4096, 100 * K + 17]:
      let src = scratch("s.bin")
      let dst = scratch("d.ioref.out")
      let data = pattern(n, 3)
      writeFile(src, data)
      let r = run(exe, ["if=" & src, "of=" & dst, "--transfer-size=64K"])
      check r.code == 0
      check readFile(dst) == data
      check r.noticeLines.len == 0
      r.checkBuffered("dst", false)
      removeFile(src)
      removeFile(dst)

  test "release exe: count=0 into a new target leaves it empty":
    let src = scratch("s.bin")
    let dst = scratch("d.out")
    writeFile(src, pattern(4 * K))
    let r = run(exe, ["if=" & src, "of=" & dst, "count=0"])
    check r.code == 0
    check fileExists(dst)
    check getFileSize(dst) == 0
    r.checkBuffered("dst", false)
    removeFile(src)
    removeFile(dst)

  test "release exe: a short existing target is not modified by the probe":
    let src = scratch("s.bin")
    let dst = scratch("d.out")
    let old = pattern(100, 6)
    writeFile(src, pattern(10, 1))
    writeFile(dst, old)
    let r = run(exe, ["if=" & src, "of=" & dst, "conv=notrunc", "count=0"])
    check r.code == 0
    check readFile(dst) == old
    r.checkBuffered("dst", false)
    removeFile(src)
    removeFile(dst)

suite "the file unit query is part of establishing the unbuffered path (F5)":
  # ".unitfail." makes FileStorageInfo fail with 87 as a redirector that
  # rejects the class does; ".unitzero." makes it report a logical sector size
  # of 0. Both mean "no usable unit for unbuffered I/O": the unbuffered path
  # cannot be established, so the endpoint falls back (unless direct) and the
  # buffered handle, which needs no alignment, uses the 512 convention.
  const failReason = "querying the sector size: " & reason
  const zeroReason = "the file system reported an unusable sector size (0)"

  proc noticeWith(role, spelling, why: string): string =
    "windd: " & role & " " & spelling & " was opened buffered (the filesystem " &
      "refused unbuffered I/O: " & why & ")"

  for (marker, why) in [(".unitfail.", failReason), (".unitzero.", zeroReason)]:
    test marker & " source falls back and copies byte-exact":
      let src = scratch("s" & marker & "bin")
      let dst = scratch("d.out")
      let data = pattern(size)
      writeFile(src, data)
      let r = run(seamExe, ["if=" & src, "of=" & dst, "--transfer-size=64K"])
      check r.code == 0
      check readFile(dst) == data
      check r.noticeLines == @[noticeWith("source", src, why)]
      check r.summaryAfterNotice
      r.checkBuffered("src", true)
      r.checkBuffered("dst", false)
      check field(r.openLine("src"), "unit") == "512"
      removeFile(src)
      removeFile(dst)

    test marker & " target falls back and copies byte-exact":
      let src = scratch("s.bin")
      let dst = scratch("d" & marker & "out")
      let data = pattern(100 * K + 17, 5)
      writeFile(src, data)
      let r = run(seamExe, ["if=" & src, "of=" & dst, "--transfer-size=64K"])
      check r.code == 0
      check readFile(dst) == data
      check r.noticeLines == @[noticeWith("target", dst, why)]
      r.checkBuffered("src", false)
      r.checkBuffered("dst", true)
      check field(r.openLine("dst"), "unit") == "512"
      removeFile(src)
      removeFile(dst)

    test marker & " existing target under conv=nocreat falls back":
      let src = scratch("s.bin")
      let dst = scratch("d" & marker & "out")
      let data = pattern(3 * K, 2)
      writeFile(src, data)
      writeFile(dst, "")
      let r = run(seamExe, ["if=" & src, "of=" & dst, "conv=nocreat"])
      check r.code == 0
      check readFile(dst) == data
      check r.noticeLines == @[noticeWith("target", dst, why)]
      removeFile(src)
      removeFile(dst)

    test marker & " source with iflag=direct is exit 2, clean message":
      let src = scratch("s" & marker & "bin")
      let dst = scratch("d.out")
      writeFile(src, pattern(size))
      let r = run(seamExe, ["if=" & src, "of=" & dst, "iflag=direct"])
      check r.code == 2
      check "opening source " & src in r.output
      check "iflag=direct" in r.output
      check why in r.output
      check r.noticeLines.len == 0
      removeFile(src)
      if fileExists(dst): removeFile(dst)

    test marker & " target with oflag=direct is exit 2 and untouched":
      let src = scratch("s.bin")
      let dst = scratch("d" & marker & "out")
      let old = pattern(size, 5)
      writeFile(src, pattern(size))
      writeFile(dst, old)
      let r = run(seamExe, ["if=" & src, "of=" & dst, "oflag=direct"])
      check r.code == 2
      check "opening target " & dst in r.output
      check "oflag=direct" in r.output
      check why in r.output
      check readFile(dst) == old
      removeFile(src)
      removeFile(dst)

  test "the release exe ignores the unit markers":
    for marker in [".unitfail.", ".unitzero."]:
      let src = scratch("s" & marker & "bin")
      let dst = scratch("d.out")
      let data = pattern(size)
      writeFile(src, data)
      let r = run(exe, ["if=" & src, "of=" & dst, "--transfer-size=64K"])
      check r.code == 0
      check readFile(dst) == data
      check r.noticeLines.len == 0
      r.checkBuffered("src", false)
      removeFile(src)
      removeFile(dst)

proc copiedBytes(r: ChildRun): int =
  ## N from the summary's "N bytes (" line; -1 when there is none.
  for l in r.output.splitLines:
    let i = l.find(" bytes (")
    if i > 0 and l[0 ..< i].allCharsInSet(Digits): return parseInt(l[0 ..< i])
  -1

suite "a mid-copy failure leaves exactly the confirmed prefix (F26)":
  ## RFC-0001 "Length of the target": on every exit path the target is the
  ## confirmed prefix, and the failed transfer is not confirmed even if part of
  ## it reached the disk. ".midfail." fails the second 64 KiB transfer (the
  ## first is at offset 0 and succeeds), so the prefix is one transfer. The
  ## contents are asserted byte for byte; the exit code alone would pass with a
  ## target holding the failed window.
  const T = 64 * K

  test "a failing source read: the target is the first transfer, no more":
    let src = scratch("s.midfail.bin")
    let dst = scratch("d.out")
    let data = pattern(size)
    writeFile(src, data)
    let r = run(seamExe, ["if=" & src, "of=" & dst, "--transfer-size=64K"])
    check r.code == 3
    check r.copiedBytes == T
    check readFile(dst) == data[0 ..< T]
    removeFile(src)
    removeFile(dst)

  test "a failing target write: the failed window is not in the target":
    let src = scratch("s.bin")
    let dst = scratch("d.midfail.out")
    let data = pattern(size)
    writeFile(src, data)
    let r = run(seamExe, ["if=" & src, "of=" & dst, "--transfer-size=64K"])
    check r.code == 3
    check r.copiedBytes == T
    check readFile(dst) == data[0 ..< T]
    removeFile(src)
    removeFile(dst)

  test "truncate mode over a longer target cuts it to the prefix at a seek":
    let src = scratch("s.midfail.bin")
    let dst = scratch("d.out")
    let data = pattern(size)
    let old = pattern(size + 5 * K, 9)
    writeFile(src, data)
    writeFile(dst, old)
    let r = run(seamExe, ["if=" & src, "of=" & dst, "--transfer-size=64K", "bs=4K", "seek=2"])
    check r.code == 3
    check r.copiedBytes == T
    check readFile(dst) == old[0 ..< 2 * 4 * K] & data[0 ..< T]
    removeFile(src)
    removeFile(dst)

  test "conv=notrunc keeps the old bytes past the prefix":
    let src = scratch("s.midfail.bin")
    let dst = scratch("d.out")
    let data = pattern(size)
    let old = pattern(size + 5 * K, 9)
    writeFile(src, data)
    writeFile(dst, old)
    let r = run(seamExe, ["if=" & src, "of=" & dst, "--transfer-size=64K", "conv=notrunc"])
    check r.code == 3
    check r.copiedBytes == T
    check readFile(dst) == data[0 ..< T] & old[T .. ^1]
    removeFile(src)
    removeFile(dst)
