## s12 gate: every operand through the real exe, against oracles computed here
## from the source bytes (never from windd's output).
##
## Trap: unittest's `check` inside a helper proc does not fail the test, so
## helpers return a bool or a value and the test body checks it.

import std/[os, osproc, sequtils, strutils, unittest]
import windd/[help, operands]
from windd/trace import traceValue
import ../support/[scratch, spawn]

const
  fileWriteThrough = 0x2          # FILE_WRITE_THROUGH in FileModeInformation
  fileNoIntermediateBuffering = 0x8
  K = 1024
  M = 1024 * 1024

let exe = getEnv("WINDD_EXE")
let seamExe = getEnv("WINDD_SEAM_EXE")

proc pattern(n: int; seed = 0): string =
  result = newString(n)
  for i in 0 ..< n:
    result[i] = char(((uint64(i + seed) + 1) * 2654435761'u64 shr 7) mod 255 + 1)

proc scratch(name: string): string = scratchPath("s12", name)

proc run(args: openArray[string]; dir = ""; program = exe): ChildRun =
  let traceFile = scratch("trace.txt")
  let c = runWindd(program, args, env = {"WINDD_TRACE": traceFile}, workingDir = dir,
                   merge = true)
  result = c
  result.trace = readTrace(traceFile)

proc idOf(r: ChildRun; role: string): string =
  ## The `id=` key of the role's open line; "" when there is no such line.
  let l = r.linesOf("open role=" & role)
  if l.len == 1: field(l[0], "id") else: ""

proc modeOf(r: ChildRun; role: string): int =
  let l = r.linesOf("open role=" & role)
  doAssert l.len == 1, "no " & role & " open line"
  parseHexInt(field(l[0], "mode"))

proc dstMode(r: ChildRun): int = r.modeOf("dst")

proc zeroPad(s: string; n: int): string =
  if s.len >= n: s else: s & repeat('\0', n - s.len)

proc oracle(dstInit, src: string; skip, seek, count: int; notrunc: bool): string =
  ## What GNU dd leaves in the target: byte offsets throughout.
  let a = min(skip, src.len)
  let b = if count < 0: src.len else: min(src.len, a + count)
  let payload = src[a ..< b]
  if notrunc:
    var res = zeroPad(dstInit, seek)
    let endAt = seek + payload.len
    res = zeroPad(res, endAt)
    for i in 0 ..< payload.len: res[seek + i] = payload[i]
    res
  else:
    zeroPad(dstInit[0 ..< min(seek, dstInit.len)], seek) & payload

# ---- raw command lines (CreateProcessW; osproc would re-quote) ---------------

type
  SecAttr {.pure.} = object
    nLength: uint32
    descriptor: pointer
    inherit: int32
  StartupInfoW {.pure.} = object
    cb: uint32
    reserved, desktop, title: pointer
    x, y, xSize, ySize, xChars, yChars, fill, flags: uint32
    showWindow, cbReserved2: uint16
    reserved2: pointer
    hStdInput, hStdOutput, hStdError: pointer
  ProcInfo {.pure.} = object
    hProcess, hThread: pointer
    pid, tid: uint32

proc mbToWide(cp, flags: uint32; s: cstring; n: int32; w: pointer; wn: int32): int32
  {.importc: "MultiByteToWideChar", stdcall, dynlib: "kernel32".}
proc createFileW(name: pointer; access, share: uint32; sa: ptr SecAttr;
                 disp, flags: uint32; tmpl: pointer): pointer
  {.importc: "CreateFileW", stdcall, dynlib: "kernel32".}
proc createProcessW(app, cmd: pointer; pa, ta: pointer; inherit: int32; flags: uint32;
                    env, cwd: pointer; si: ptr StartupInfoW; pi: ptr ProcInfo): int32
  {.importc: "CreateProcessW", stdcall, dynlib: "kernel32".}
proc waitForSingleObject(h: pointer; ms: uint32): uint32
  {.importc: "WaitForSingleObject", stdcall, dynlib: "kernel32".}
proc terminateProcess(h: pointer; code: uint32): int32
  {.importc: "TerminateProcess", stdcall, dynlib: "kernel32".}
proc getExitCodeProcess(h: pointer; code: ptr uint32): int32
  {.importc: "GetExitCodeProcess", stdcall, dynlib: "kernel32".}
proc closeHandle(h: pointer): int32 {.importc: "CloseHandle", stdcall, dynlib: "kernel32".}
proc createHardLinkW(newName, existing: pointer; sa: pointer): int32
  {.importc: "CreateHardLinkW", stdcall, dynlib: "kernel32".}
proc getShortPathNameW(longPath, shortPath: pointer; n: uint32): uint32
  {.importc: "GetShortPathNameW", stdcall, dynlib: "kernel32".}

proc wide(s: string): seq[uint16] =
  let n = mbToWide(65001, 0, cstring(s), int32(s.len), nil, 0)
  result = newSeq[uint16](n + 1)
  if n > 0: discard mbToWide(65001, 0, cstring(s), int32(s.len), addr result[0], n)

proc narrow(w: openArray[uint16]): string =
  proc wcToMb(cp, flags: uint32; w: pointer; n: int32; s: pointer; sn: int32;
              d1, d2: pointer): int32
    {.importc: "WideCharToMultiByte", stdcall, dynlib: "kernel32".}
  if w.len == 0: return ""
  let n = wcToMb(65001, 0, unsafeAddr w[0], int32(w.len), nil, 0, nil, nil)
  result = newString(n)
  if n > 0: discard wcToMb(65001, 0, unsafeAddr w[0], int32(w.len), addr result[0], n, nil, nil)

proc hardLink(existing, link: string): bool =
  var l = wide(link)
  var e = wide(existing)
  createHardLinkW(addr l[0], addr e[0], nil) != 0

proc shortPath(p: string): string =
  var w = wide(p)
  var buf = newSeq[uint16](1024)
  let n = getShortPathNameW(addr w[0], addr buf[0], 1024)
  if n == 0 or n >= 1024: return ""
  narrow(buf.toOpenArray(0, int(n) - 1))

proc runRaw(args: string): ChildRun =
  ## Spawns windd with exactly `args` after the quoted exe, output to a file.
  let outFile = scratch("raw.out")
  let traceFile = scratch("trace.txt")
  putEnv("WINDD_TRACE", traceFile)
  var sa = SecAttr(nLength: uint32(sizeof SecAttr), inherit: 1)
  var wo = wide(outFile)
  let h = createFileW(addr wo[0], 0x40000000'u32, 3, addr sa, 2, 0x80, nil)
  doAssert h != cast[pointer](-1), "cannot create the output file"
  var si = StartupInfoW(cb: uint32(sizeof StartupInfoW), flags: 0x100,
                        hStdOutput: h, hStdError: h)
  var pi: ProcInfo
  var cmd = wide("\"" & exe & "\" " & args)
  doAssert createProcessW(nil, addr cmd[0], nil, nil, 1, 0, nil, nil, addr si, addr pi) != 0,
           "CreateProcessW failed"
  if waitForSingleObject(pi.hProcess, 60000) != 0:
    discard terminateProcess(pi.hProcess, 1)
    discard closeHandle(pi.hProcess)
    discard closeHandle(pi.hThread)
    discard closeHandle(h)
    delEnv("WINDD_TRACE")
    raise newException(CatchableError, "windd did not exit within 60 s (killed): " & args)
  var code: uint32
  discard getExitCodeProcess(pi.hProcess, addr code)
  discard closeHandle(pi.hProcess)
  discard closeHandle(pi.hThread)
  discard closeHandle(h)
  delEnv("WINDD_TRACE")
  result.code = int(code)
  result.outp = readFile(outFile)
  removeFile(outFile)
  result.trace = readTrace(traceFile)

# ---- the operands ---------------------------------------------------------

suite "block sizes, counts, skips and seeks":
  test "bs=4M on a 9 MiB file plans 4 MiB transfers":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, pattern(9 * M))
    let r = run(@["if=" & sp, "of=" & dp, "bs=4M"])
    check r.code == 0
    check r.xferSize == "4194304"
    check readFile(dp) == pattern(9 * M)
    removeFile(sp)
    removeFile(dp)

  test "ibs and obs: the larger sizes the transfer, units follow each":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, pattern(64 * K))
    writeFile(dp, pattern(64 * K, 9))
    let r = run(@["if=" & sp, "of=" & dp, "ibs=1K", "obs=2M", "skip=2", "seek=1",
                  "count=3"])
    check r.code == 0
    check r.xferSize == "2097152"
    check readFile(dp) == oracle(pattern(64 * K, 9), pattern(64 * K), 2 * K, 2 * M, 3 * K, false)
    removeFile(sp)
    removeFile(dp)

  test "count, skip and seek, with and without notrunc, against the oracle":
    let src = pattern(40 * K)
    let init = pattern(30 * K, 9)
    type Case = tuple[args: seq[string]; skip, seek, count: int; notrunc: bool]
    let cases: seq[Case] = @[
      (@["bs=1K", "count=3"], 0, 0, 3 * K, false),
      (@["bs=1K", "skip=5"], 5 * K, 0, -1, false),
      (@["bs=1K", "seek=4"], 0, 4 * K, -1, false),
      (@["bs=1K", "skip=2", "seek=3", "count=7"], 2 * K, 3 * K, 7 * K, false),
      (@["bs=1K", "skip=2", "seek=3", "count=7", "conv=notrunc"], 2 * K, 3 * K, 7 * K, true),
      (@["bs=512", "seek=100", "count=1"], 0, 100 * 512, 512, false),   # past the target's end
      (@["bs=512", "seek=100", "count=1", "conv=notrunc"], 0, 100 * 512, 512, true),
      (@["ibs=100", "obs=300", "skip=7", "seek=2", "count=11"], 700, 600, 1100, false),
      (@["bs=1K", "count=0"], 0, 0, 0, false),
      (@["bs=1K", "count=0", "conv=notrunc"], 0, 0, 0, true),
      (@["bs=1K", "skip=1000"], 40 * K, 0, -1, false),                  # skip past EOF
      (@["bs=1K", "count=1000"], 0, 0, -1, false)]                      # count past EOF
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, src)
    for c in cases:
      writeFile(dp, init)
      let r = run(@["if=" & sp, "of=" & dp] & c.args)
      check r.code == 0
      check readFile(dp) == oracle(init, src, c.skip, c.seek, c.count, c.notrunc)
    removeFile(sp)
    removeFile(dp)

  test "skip past the end warns in windd's words; at the end or inside it is silent (s25)":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, pattern(40 * K))
    let past = run(@["if=" & sp, "of=" & dp, "bs=1K", "skip=1000"])
    check past.code == 0
    check ("windd: skip=1000 (" & $(1000 * K) & " bytes) is past the end of the source " &
           sp & " (" & $(40 * K) & " bytes); nothing was copied") in past.output
    check "0+0 records in" in past.output
    check readFile(dp).len == 0
    for n in ["40", "5"]:
      let r = run(@["if=" & sp, "of=" & dp, "bs=1K", "skip=" & n])
      check r.code == 0
      check "past the end" notin r.output
    let quiet = run(@["if=" & sp, "of=" & dp, "bs=1K", "skip=1000", "status=none"])
    check quiet.code == 0
    check quiet.output.len == 0
    removeFile(sp)
    removeFile(dp)

  test "the _bytes flags and the B suffix count bytes":
    let src = pattern(40 * K)
    let init = pattern(30 * K, 9)
    type Case = tuple[args: seq[string]; skip, seek, count: int]
    let cases: seq[Case] = @[
      (@["ibs=512", "iflag=skip_bytes", "skip=1000"], 1000, 0, -1),
      (@["ibs=512", "iflag=count_bytes", "count=1000"], 0, 0, 1000),
      (@["obs=512", "oflag=seek_bytes", "seek=1000", "count=3"], 0, 1000, 3 * 512),
      (@["ibs=512", "skip=1kB"], 1000, 0, -1),
      (@["ibs=512", "count=1kB"], 0, 0, 1000),
      (@["obs=512", "seek=1kB", "count=2"], 0, 1000, 2 * 512),
      (@["ibs=512", "iflag=skip_bytes,count_bytes", "skip=77", "count=999"], 77, 0, 999)]
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, src)
    for c in cases:
      writeFile(dp, init)
      let r = run(@["if=" & sp, "of=" & dp] & c.args)
      check r.code == 0
      check readFile(dp) == oracle(init, src, c.skip, c.seek, c.count, false)
    removeFile(sp)
    removeFile(dp)

  test "size suffixes through the exe: 1K, 2x512, 1kB":
    let src = pattern(40 * K)
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, src)
    # bs=1K with count=2: 2048 bytes.
    check run(@["if=" & sp, "of=" & dp, "bs=1K", "count=2"]).code == 0
    check readFile(dp) == src[0 ..< 2 * K]
    # bs=2x512 is 1024; count=3 is 3072 bytes.
    check run(@["if=" & sp, "of=" & dp, "bs=2x512", "count=3"]).code == 0
    check readFile(dp) == src[0 ..< 3 * K]
    # bs=1kB is 1000; count=3 is 3000 bytes.
    check run(@["if=" & sp, "of=" & dp, "bs=1kB", "count=3"]).code == 0
    check readFile(dp) == src[0 ..< 3000]
    # A byte-count operand: count=1kB is 1000 bytes whatever the block size.
    check run(@["if=" & sp, "of=" & dp, "count=1kB"]).code == 0
    check readFile(dp) == src[0 ..< 1000]
    check run(@["if=" & sp, "of=" & dp, "count=2x512"]).code == 0
    check readFile(dp) == src               # 1024 records of 512 outrun the source
    removeFile(sp)
    removeFile(dp)

  test "--transfer-size is the size the trace records":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, pattern(256 * K))
    for (arg, size) in [("--transfer-size=65536", 65536), ("--transfer-size=64K", 65536),
                        ("--transfer-size=4096", 4096)]:
      let r = run(@["if=" & sp, "of=" & dp, arg])
      check r.code == 0
      check r.xferSize == $size
      check readFile(dp) == pattern(256 * K)
    check run(@["if=" & sp, "of=" & dp]).xferSize == "1048576"
    removeFile(sp)
    removeFile(dp)

  test "--queue-depth sets both depths and the ring, and the copy is byte-exact":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, pattern(1 * M + 12 * K))
    for (arg, depth, slots) in [("--queue-depth=4", "4", "9"), ("--queue-depth=1", "1", "3"),
                                ("--queue-depth=64", "64", "129")]:
      let r = run(@["if=" & sp, "of=" & dp, "--transfer-size=4096", arg])
      check r.code == 0
      check readFile(dp) == pattern(1 * M + 12 * K)
      let x = r.linesOf("xfer ")
      check x.len == 1
      check field(x[0], "rdepth") == depth
      check field(x[0], "wdepth") == depth
      check field(x[0], "asked") == depth
      check field(x[0], "slots") == slots
    # Nothing asked: the default shape, and asked says so.
    let d = run(@["if=" & sp, "of=" & dp])
    check d.code == 0
    let dx = d.linesOf("xfer ")
    check field(dx[0], "rdepth") == "8" and field(dx[0], "wdepth") == "8"
    check field(dx[0], "asked") == "none"
    # A refused depth moves nothing.
    removeFile(dp)
    for bad in ["--queue-depth=0", "--queue-depth=65", "--queue-depth=x"]:
      let r = run(@["if=" & sp, "of=" & dp, bad])
      check r.code == 1
      check not fileExists(dp)
    removeFile(sp)
    removeFile(dp)

suite "status levels":
  test "default, noxfer, none and progress":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, pattern(5 * K))
    let full = run(@["if=" & sp, "of=" & dp])
    let lines = full.output.splitLines.filterIt(it.len > 0)
    check lines.len == 3
    check lines[0] == "10+0 records in"
    check lines[1] == "10+0 records out"
    check lines[2].startsWith("5120 bytes (5.1 kB, 5.0 KiB) copied, ")
    let noxfer = run(@["if=" & sp, "of=" & dp, "status=noxfer"])
    check noxfer.output.splitLines.filterIt(it.len > 0) == lines[0 .. 1]
    let none = run(@["if=" & sp, "of=" & dp, "status=none"])
    check none.code == 0
    check none.output == ""
    let progress = run(@["if=" & sp, "of=" & dp, "status=progress"])
    check progress.code == 0
    check "10+0 records in" in progress.output
    check readFile(dp) == pattern(5 * K)
    removeFile(sp)
    removeFile(dp)

suite "flags a healthy file leaves unchanged":
  test "direct, fullblock and nocache leave the bytes and the trace identical":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, pattern(8 * K))
    writeFile(dp, pattern(8 * K, 3))
    # Every line is compared whole, except the done line's ns, which is the
    # loop's own clock.
    proc untimed(line: string): string =
      if line.startsWith("done "): line.replace(" ns=" & field(line, "ns"), "") else: line
    let base = run(@["if=" & sp, "of=" & dp])
    check base.code == 0
    check base.trace.len > 0
    for args in [@["iflag=direct"], @["oflag=direct"], @["iflag=fullblock"],
                 @["iflag=nocache"], @["oflag=nocache"],
                 @["iflag=direct,fullblock", "oflag=direct"]]:
      let r = run(@["if=" & sp, "of=" & dp] & args)
      check r.code == 0
      check readFile(dp) == pattern(8 * K)
      check r.trace.mapIt(untimed(it)) == base.trace.mapIt(untimed(it))
      check (r.dstMode and fileNoIntermediateBuffering) != 0
    removeFile(sp)
    removeFile(dp)

suite "open dispositions":
  test "conv=excl onto an existing target exits 2 and leaves it unchanged":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, pattern(4 * K))
    writeFile(dp, pattern(3000, 9))
    let r = run(@["if=" & sp, "of=" & dp, "conv=excl"])
    check r.code == 2
    check readFile(dp) == pattern(3000, 9)
    removeFile(sp)
    removeFile(dp)

  test "conv=excl onto an absent target creates it":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, pattern(4 * K))
    check run(@["if=" & sp, "of=" & dp, "conv=excl"]).code == 0
    check readFile(dp) == pattern(4 * K)
    removeFile(sp)
    removeFile(dp)

  test "conv=nocreat onto an absent target exits 2 and creates nothing":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, pattern(4 * K))
    let r = run(@["if=" & sp, "of=" & dp, "conv=nocreat"])
    check r.code == 2
    check not fileExists(dp)
    removeFile(sp)

  test "conv=nocreat onto an existing target copies":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, pattern(4 * K))
    writeFile(dp, pattern(100, 9))
    check run(@["if=" & sp, "of=" & dp, "conv=nocreat"]).code == 0
    check readFile(dp) == pattern(4 * K)
    removeFile(sp)
    removeFile(dp)

suite "flags and flush":
  test "oflag=sync and oflag=dsync set FILE_WRITE_THROUGH on the target only":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, pattern(4 * K))
    for flag in ["oflag=sync", "oflag=dsync"]:
      let r = run(@["if=" & sp, "of=" & dp, flag])
      check r.code == 0
      check (r.dstMode and fileWriteThrough) != 0
      check (r.dstMode and fileNoIntermediateBuffering) != 0
      check (r.modeOf("src") and fileWriteThrough) == 0
      check readFile(dp) == pattern(4 * K)
    let plain = run(@["if=" & sp, "of=" & dp])
    check (plain.dstMode and fileWriteThrough) == 0
    removeFile(sp)
    removeFile(dp)

  test "conv=fsync and conv=fdatasync flush the target once":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, pattern(4 * K))
    for conv in ["conv=fsync", "conv=fdatasync", "conv=fsync,fdatasync"]:
      let r = run(@["if=" & sp, "of=" & dp, conv])
      check r.code == 0
      check r.linesOf("flush").mapIt(it.split(" ns=")[0]) == @["flush role=dst"]
    check run(@["if=" & sp, "of=" & dp]).linesOf("flush").len == 0
    removeFile(sp)
    removeFile(dp)

  test "conv=fsync still flushes after a mid-copy failure, which stays exit 3 (s25)":
    let sp = scratch("s.midfail.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, pattern(256 * K))
    let r = run(@["if=" & sp, "of=" & dp, "--transfer-size=64K", "conv=fsync"],
                program = seamExe)
    check r.code == 3
    check r.linesOf("flush").mapIt(it.split(" ns=")[0]) == @["flush role=dst"]
    removeFile(sp)
    removeFile(dp)

  test "a failing flush is exit 3, named on stderr, and not traced as done (s27)":
    # ".flushfail." (seam build) makes Win32File.flush fail with ERROR_IO_DEVICE
    # (1117), what FlushFileBuffers returns for a device that cannot commit.
    let sp = scratch("src.bin")
    let dp = scratch("d.flushfail.bin")
    writeFile(sp, pattern(256 * K))
    let r = run(@["if=" & sp, "of=" & dp, "--transfer-size=64K", "conv=fsync"],
                program = seamExe)
    check r.code == 3
    check "windd: flushing target " & dp & ": " in r.output
    check "(error 1117)" in r.output
    check r.linesOf("flush").len == 0
    check readFile(dp) == pattern(256 * K)
    # Without the marker, the same seam exe flushes.
    let plain = scratch("plain.bin")
    let ok = run(@["if=" & sp, "of=" & plain, "conv=fsync"], program = seamExe)
    check ok.code == 0
    check ok.linesOf("flush").mapIt(it.split(" ns=")[0]) == @["flush role=dst"]
    removeFile(sp)
    removeFile(dp)
    removeFile(plain)

  test "conv=fsync onto nul is a successful no-op flush":
    let sp = scratch("src.bin")
    writeFile(sp, pattern(4 * K))
    let r = run(@["if=" & sp, "of=nul", "conv=fsync"])
    check r.code == 0
    check r.linesOf("flush").mapIt(it.split(" ns=")[0]) == @["flush role=dst"]
    removeFile(sp)

suite "refusals":
  test "each refused operand exits 1, touches nothing, and names its owner":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, pattern(4 * K))
    const rfc5 = "(planned: RFC-0005, rescue reads)"
    const rfc6 = "(planned: RFC-0006, streams and images)"
    type Case = tuple[arg, msg: string]
    var cases: seq[Case] = @[
      ("conv=noerror", "conv=noerror is not supported yet " & rfc5),
      ("conv=sync", "conv=sync is not supported yet " & rfc5),
      ("conv=notrunc,noerror", "conv=noerror is not supported yet " & rfc5),
      ("conv=sparse", "conv=sparse is not supported yet " & rfc6),
      ("oflag=append", "oflag=append is out of scope for windd")]
    for c in ["ascii", "ebcdic", "ibm", "block", "unblock", "lcase", "ucase", "swab"]:
      cases.add (arg: "conv=" & c, msg: "conv=" & c & " is out of scope for windd")
    for existing in [false, true]:
      if existing: writeFile(dp, pattern(777, 5))
      for c in cases:
        let r = run(@["if=" & sp, "of=" & dp, c.arg])
        check r.code == 1
        check ("windd: " & c.msg & "\n") in r.output
        check fileExists(dp) == existing
        if existing: check readFile(dp) == pattern(777, 5)
    # Streams are RFC-0006's, on either side.
    let std = "'-' (standard streams) is not supported yet (planned: RFC-0006, streams and images)"
    for args in [@["if=-", "of=" & dp], @["if=" & sp, "of=-"]]:
      let r = run(args)
      check r.code == 1
      check ("windd: " & std & "\n") in r.output
      check readFile(dp) == pattern(777, 5)
    # Anything else is a usage error: exit 1, with the synopsis.
    for arg in ["conv=bogus", "iflag=bogus", "oflag=bogus", "status=bogus", "frob=1",
                "--frob", "bs=", "bs=0", "bs=1m"]:
      let r = run(@["if=" & sp, "of=" & dp, arg])
      check r.code == 1
      check "usage: windd" in r.output
      check readFile(dp) == pattern(777, 5)
    removeFile(sp)
    removeFile(dp)

  test "bare windd exits 1 with the synopsis on stderr":
    let r = run(newSeq[string]())
    check r.code == 1
    check "usage: windd" in r.output

suite "--help":
  test "prints the full help on stdout, exit 0, nothing on stderr":
    let h = runWindd(exe, ["--help"])
    let o = h.outp
    let e = h.err
    check h.code == 0
    check e.len == 0
    check o.replace("\r\n", "\n") == helpText
    check "usage: windd" in o
    for d in acceptedOperands: check d.name in o
    for e in documentedEnv: check e.name in o
    check "WINDD_PROGRESS_INTERVAL_MS" in o
    for needle in ["WINDD_TRACE", "disk:N", "vol:X", "\\\\.\\PhysicalDriveN", "nul",
                   "Exit codes:", "kB (1000)", "KiB", "2x512", "conv=noerror",
                   "RFC-0005", "RFC-0006", "Ctrl+C"]:
      check needle in o
    for code in 0 .. 4: check ("\n  " & $code & "  ") in o

suite "targets with their own messages":
  test "a directory target exits 1 'is a directory' and nothing changes":
    let sp = scratch("src.bin")
    let dd = scratch("dir")
    writeFile(sp, pattern(4 * K))
    createDir(dd)
    let r = run(@["if=" & sp, "of=" & dd])
    check r.code == 1
    check "target is a directory: " & dd in r.output
    check toSeq(walkDir(dd)).len == 0
    removeDir(dd)
    removeFile(sp)

  test "a read-only file target exits 2 naming read-only and the path":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, pattern(4 * K))
    writeFile(dp, pattern(3000, 9))
    setFilePermissions(dp, {fpUserRead})
    let r = run(@["if=" & sp, "of=" & dp])
    check r.code == 2
    check "read-only" in r.output
    check dp in r.output
    check "elevat" notin r.output
    setFilePermissions(dp, {fpUserRead, fpUserWrite})
    check readFile(dp) == pattern(3000, 9)
    removeFile(sp)
    removeFile(dp)

# ---- same file and overlap (RFC-0001 "Same file and overlap") ------------

suite "same file":
  let sameFileMsg = "source and target are the same file"

  test "a hardlink to the source is refused before any write":
    let sp = scratch("src.bin")
    let hp = scratch("hard.bin")
    writeFile(sp, pattern(8 * K))
    check hardLink(sp, hp)
    let r = run(@["if=" & sp, "of=" & hp])
    check r.code == 1
    check sameFileMsg in r.output
    # NTFS answers FileIdInfo on both sides, and a refused copy still traces.
    check r.idOf("src") == "fileid"
    check r.idOf("dst") == "fileid"
    check readFile(sp) == pattern(8 * K)
    check readFile(hp) == pattern(8 * K)
    removeFile(hp)
    removeFile(sp)

  test "alternate spellings of the source: case, .\\ and the \\\\?\\ form":
    let dir = scratch("dir")
    createDir(dir)
    let name = "Same_File.bin"
    let sp = dir / name
    writeFile(sp, pattern(8 * K))
    var spellings = @[dir / name.toUpperAscii, "\\\\?\\" & sp]
    for target in spellings:
      let r = run(@["if=" & sp, "of=" & target])
      check r.code == 1
      check sameFileMsg in r.output
      check r.idOf("src") == "fileid"
      check r.idOf("dst") == "fileid"
      check readFile(sp) == pattern(8 * K)
    let rel = run(@["if=" & sp, "of=.\\" & name.toLowerAscii], dir = dir)
    check rel.code == 1
    check sameFileMsg in rel.output
    check readFile(sp) == pattern(8 * K)
    # And the source spelled the odd way, the target the plain way.
    let rev = run(@["if=\\\\?\\" & sp, "of=" & sp])
    check rev.code == 1
    check readFile(sp) == pattern(8 * K)
    removeDir(dir)

  test "the 8.3 short name of the source is refused":
    let dir = scratch("dir")
    createDir(dir)
    let sp = dir / "a_rather_long_file_name.bin"
    writeFile(sp, pattern(8 * K))
    defer: removeDir(dir)
    # A short name existing is the precondition of this vector, so its absence
    # fails the test (F21): a skip would count as a pass.
    var short = shortPath(sp)
    if short.len == 0 or short.toLowerAscii == sp.toLowerAscii:
      # The container's scratch volume may have 8.3 generation off. Turn it on
      # there (never on a developer's host volume) and make a fresh file.
      require sp.toLowerAscii.startsWith("c:\\scratch\\")
      let (fo, frc) = execCmdEx("fsutil 8dot3name set C: 0")
      if frc != 0: echo "fsutil 8dot3name set C: 0 exited ", frc, ": ", fo.strip
      require frc == 0
      removeFile(sp)
      writeFile(sp, pattern(8 * K))
      short = shortPath(sp)
    if short.len == 0 or short.toLowerAscii == sp.toLowerAscii:
      echo "precondition failed: this volume generates no short name for ", sp
    require short.len > 0 and short.toLowerAscii != sp.toLowerAscii
    let r = run(@["if=" & sp, "of=" & short])
    check r.code == 1
    check sameFileMsg in r.output
    check readFile(sp) == pattern(8 * K)

  test "f and f:stream are different files":
    let fp = scratch("host.bin")
    let op = scratch("other.bin")
    writeFile(fp, pattern(8 * K, 1))
    writeFile(op, pattern(5000, 2))
    let r1 = run(@["if=" & op, "of=" & fp & ":s"])
    check r1.code == 0
    check r1.idOf("src") == "fileid"
    check r1.idOf("dst") == "fileid"
    check readFile(fp & ":s") == pattern(5000, 2)
    check readFile(fp) == pattern(8 * K, 1)
    # And back: the stream as the source, the default stream as the target.
    let r2 = run(@["if=" & fp & ":s", "of=" & fp])
    check r2.code == 0
    check readFile(fp) == pattern(5000, 2)
    check readFile(fp & ":s") == pattern(5000, 2)
    # The same stream on both sides is the same file.
    let r3 = run(@["if=" & fp & ":s", "of=" & fp & ":s"])
    check r3.code == 1
    check sameFileMsg in r3.output
    removeFile(fp)
    removeFile(op)

  test "conv=notrunc allows the same file when the copy cannot clobber its source":
    let sp = scratch("same.bin")
    let src = pattern(8 * K)
    # seek == skip: copies onto itself, nothing changes.
    writeFile(sp, src)
    check run(@["if=" & sp, "of=" & sp, "conv=notrunc"]).code == 0
    check readFile(sp) == src
    # dstOff < srcOff, overlapping: a forward copy reads ahead of its writes.
    writeFile(sp, src)
    check run(@["if=" & sp, "of=" & sp, "conv=notrunc", "bs=512", "skip=1"]).code == 0
    check readFile(sp) == oracle(src, src, 512, 0, -1, true)
    # dstOff > srcOff and the ranges do not overlap: allowed.
    writeFile(sp, src)
    check run(@["if=" & sp, "of=" & sp, "conv=notrunc", "bs=512", "seek=1", "count=1"]).code == 0
    check readFile(sp) == oracle(src, src, 0, 512, 512, true)
    removeFile(sp)

  test "dstOff > srcOff with overlapping ranges under notrunc is refused":
    let sp = scratch("same.bin")
    let src = pattern(8 * K)
    writeFile(sp, src)
    for args in [@["bs=512", "seek=1"], @["bs=512", "seek=1", "count=2"],
                 @["bs=512", "skip=2", "seek=3", "count=4"],
                 @["iflag=skip_bytes", "oflag=seek_bytes", "skip=10", "seek=11"]]:
      let r = run(@["if=" & sp, "of=" & sp, "conv=notrunc"] & args)
      check r.code == 1
      check "overlap" in r.output
      check readFile(sp) == src
    removeFile(sp)

# ---- argv by CommandLineToArgvW (RFC-0001 Toolchain) -----------------------

suite "argv":
  test "Unicode paths, including a non-BMP character, copy byte-exact":
    let dir = scratch("dir")
    createDir(dir)
    for name in ["\u0442\u0435\u0441\u0442.bin", "clef_\u{1D11E}.bin",
                 "\u0442\u0435\u0441\u0442 \u{1D11E} spaced.bin"]:
      let sp = dir / name
      let dp = dir / ("out_" & name)
      writeFile(sp, pattern(6 * K, 4))
      let r = runRaw("if=\"" & sp & "\" of=\"" & dp & "\"")
      check r.code == 0
      check readFile(dp) == pattern(6 * K, 4)
      # The trace names the endpoint exactly as it came in, quoted when it
      # holds a space.
      check r.linesOf("open role=src")[0].contains("endpoint=" & traceValue(sp))
    removeDir(dir)

  test "of=\"D:\\dir\\\" follows CommandLineToArgvW's backslash-quote rule":
    # The raw command line is   of="<dir>\"   .  Inside quotes, a backslash
    # run followed by a quote halves: 2n backslashes give n and the quote
    # closes the string; 2n+1 give n and a LITERAL quote. Here the run is one
    # backslash, so it yields no backslash and a literal quote, and the quote
    # never closes. argv is therefore   of=<dir>"   : a path ending in a
    # double quote, which no filesystem name can contain. windd must report
    # the open failure on exactly that path and create nothing.
    let sp = scratch("src.bin")
    let dir = scratch("dir")
    writeFile(sp, pattern(4 * K))
    createDir(dir)
    let r = runRaw("if=\"" & sp & "\" of=\"" & dir & "\\\"")
    check r.code == 2
    check "windd: opening target " in r.output
    check (dir & "\": ") in r.output           # the path, ending in the quote
    check "(error 123)" in r.output            # ERROR_INVALID_NAME
    check toSeq(walkDir(dir)).len == 0
    # Doubling the backslash (2n) closes the string at the quote: argv is the
    # directory with one trailing backslash, which is the directory itself.
    let r2 = runRaw("if=\"" & sp & "\" of=\"" & dir & "\\\\\"")
    check r2.code == 1
    check "target is a directory" in r2.output
    check toSeq(walkDir(dir)).len == 0
    removeDir(dir)
    removeFile(sp)
