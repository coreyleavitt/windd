## s5 gate: unaligned skip, seek and count through the real exe, against a
## pure byte-array oracle with GNU dd semantics. Every run also reads the
## trace: both handles must report FILE_NO_INTERMEDIATE_BUFFERING, so the
## edges never drop to buffered I/O.

import std/[options, os, osproc, sequtils, streams, strtabs, strutils, unittest]

const
  fileNoIntermediateBuffering = 0x08
  K = 1024

let exe = getEnv("WINDD_EXE")

proc pattern(n: int; seed = 0): string =
  ## Non-repeating bytes, never zero, so a zero in a result is always padding.
  result = newString(n)
  for i in 0 ..< n:
    result[i] = char(((uint64(i + seed) + 1) * 2654435761'u64 shr 7) mod 255 + 1)

type Run = object
  code: int
  output: string
  trace: seq[string]

var counter = 0

proc scratch(name: string): string =
  inc counter
  getTempDir() / ("windd_s5_" & $getCurrentProcessId() & "_" & $counter & "_" & name)

proc run(args: openArray[string]): Run =
  let traceFile = scratch("trace.txt")
  var env = newStringTable(modeCaseInsensitive)
  for k, v in envPairs(): env[k] = v
  env["WINDD_TRACE"] = traceFile
  let p = startProcess(exe, args = @args, env = env, options = {poStdErrToStdOut})
  result.output = p.outputStream.readAll()
  result.code = p.waitForExit()
  p.close()
  if fileExists(traceFile):
    result.trace = readFile(traceFile).splitLines.filterIt(it.len > 0)
    removeFile(traceFile)

proc field(line, key: string): string =
  for part in line.splitWhitespace:
    if part.startsWith(key & "="): return part[key.len + 1 .. ^1]

proc unbuffered(r: Run): bool =
  ## Both handles opened, and the kernel reports no intermediate buffering.
  let opens = r.trace.filterIt(it.startsWith("open role="))
  if opens.len != 2: return false
  for line in opens:
    let m = field(line, "mode")
    if not m.startsWith("0x"): return false
    if (parseHexInt(m) and fileNoIntermediateBuffering) == 0: return false
    if field(line, "buffered") != "0": return false
  true

type Case = object
  skip, seek: int
  count = none(int)
  skipBytes, countBytes, seekBytes, notrunc: bool
  transfer = ""

proc srcOff(c: Case): int = c.skip * (if c.skipBytes: 1 else: 512)
proc dstOff(c: Case): int = c.seek * (if c.seekBytes: 1 else: 512)

proc args(c: Case): seq[string] =
  if c.skip > 0: result.add "skip=" & $c.skip
  if c.seek > 0: result.add "seek=" & $c.seek
  if c.count.isSome: result.add "count=" & $c.count.get
  var iflag: seq[string]
  if c.skipBytes: iflag.add "skip_bytes"
  if c.countBytes: iflag.add "count_bytes"
  if iflag.len > 0: result.add "iflag=" & iflag.join(",")
  if c.seekBytes: result.add "oflag=seek_bytes"
  if c.notrunc: result.add "conv=notrunc"
  if c.transfer.len > 0: result.add "--transfer-size=" & c.transfer

proc oracle(old: Option[string]; src: string; c: Case): string =
  ## What GNU dd leaves in the target.
  let s = c.srcOff
  let d = c.dstOff
  let cnt = if c.count.isSome: c.count.get * (if c.countBytes: 1 else: 512)
            else: high(int)
  let l = max(0, min(cnt, src.len - s))
  let o = old.get("")
  let payload = if l > 0: src[s ..< s + l] else: ""
  if c.notrunc:
    if l == 0: return o                     # nothing written, nothing touched
    result = o
    if result.len < d + l: result.setLen(d + l)
    for i in 0 ..< l: result[d + i] = payload[i]
  else:
    result = o[0 ..< min(o.len, d)]
    if result.len < d: result.setLen(d)     # the gap reads back as zeros
    result.add payload

proc firstDiff(a, b: string): int =
  for i in 0 ..< min(a.len, b.len):
    if a[i] != b[i]: return i
  min(a.len, b.len)

proc caseOk(src: string; old: Option[string]; c: Case): bool =
  ## A bool, not `check`: unittest's check only counts inside a test body.
  let sp = scratch("src.bin")
  let dp = scratch("dst.bin")
  defer:
    removeFile(sp)
    removeFile(dp)
  writeFile(sp, src)
  if old.isSome: writeFile(dp, old.get)
  let r = run(@["if=" & sp, "of=" & dp] & c.args)
  let want = oracle(old, src, c)
  let got = if fileExists(dp): readFile(dp) else: ""
  result = r.code == 0 and got == want and r.unbuffered
  if not result:
    echo "    case failed: ", c.args.join(" "), " src ", src.len, " old ",
         (if old.isSome: $old.get.len else: "none")
    echo "      exit ", r.code, " unbuffered ", r.unbuffered, " got len ", got.len,
         " want len ", want.len, " first diff ", firstDiff(got, want)
    if r.code != 0: echo "      ", r.output

const transfers = ["", "4K"]
let sizes = [0, 1, 511, 4095, 64 * K - 1, 64 * K + 1, 3 * 64 * K + 17]

suite "windd edges: whole copies":
  test "WINDD_EXE names a built exe":
    check exe.len > 0
    check fileExists(exe)

  test "sizes byte-exact with exact size, onto a new and onto a longer target":
    for tr in transfers:
      for n in sizes:
        let src = pattern(n)
        check caseOk(src, none(string), Case(transfer: tr))
        check caseOk(src, some(pattern(4 * 64 * K, 5)), Case(transfer: tr))
        check caseOk(src, some(pattern(100, 5)), Case(transfer: tr))

  test "the same sizes with skip=17 iflag=skip_bytes":
    for tr in transfers:
      for n in sizes:
        let src = pattern(n)
        let c = Case(skip: 17, skipBytes: true, transfer: tr)
        check caseOk(src, none(string), c)
        check caseOk(src, some(pattern(4 * 64 * K, 5)), c)

suite "windd edges: seek":
  test "into the middle of a longer target, truncate and notrunc":
    let old = pattern(64 * K, 9)
    for tr in transfers:
      for nt in [false, true]:
        for n in [1, 700, 5000, 64 * K - 1000, 3 * 64 * K + 17]:
          let src = pattern(n, 3)
          check caseOk(src, some(old), Case(seek: 3, notrunc: nt, transfer: tr))
          check caseOk(src, some(old), Case(seek: 1000, seekBytes: true, notrunc: nt,
                                            transfer: tr))
          check caseOk(src, some(old), Case(seek: 1000, seekBytes: true, skip: 17,
                                            skipBytes: true, notrunc: nt, transfer: tr))

  test "truncate: bytes below the seek kept, the file ends at seek + length":
    let old = pattern(64 * K, 9)
    let src = pattern(5000, 3)
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, src)
    writeFile(dp, old)
    let r = run(@["if=" & sp, "of=" & dp, "seek=1000", "oflag=seek_bytes"])
    check r.code == 0
    let got = readFile(dp)
    check got.len == 6000
    check got[0 ..< 1000] == old[0 ..< 1000]
    check got[1000 .. ^1] == src
    removeFile(sp)
    removeFile(dp)

  test "notrunc onto a longer target with an unaligned end keeps length and tail":
    let old = pattern(64 * K, 9)
    for tr in transfers:
      for n in [3000, 3001, 700, 20000]:
        let src = pattern(n, 3)
        # D + L is not a multiple of 512 and is below the old length.
        check caseOk(src, some(old), Case(seek: 1000, seekBytes: true, notrunc: true,
                                          transfer: tr))
        check caseOk(src, some(old), Case(seek: 1, skip: 17, skipBytes: true,
                                          notrunc: true, transfer: tr))
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, pattern(3000, 3))
    writeFile(dp, old)
    let r = run(@["if=" & sp, "of=" & dp, "seek=1000", "oflag=seek_bytes", "conv=notrunc"])
    check r.code == 0
    let got = readFile(dp)
    check got.len == old.len
    check got[4000 .. ^1] == old[4000 .. ^1]
    check got[0 ..< 1000] == old[0 ..< 1000]
    removeFile(sp)
    removeFile(dp)

  test "seek past the end of a shorter target: the gap reads back as zeros":
    for tr in transfers:
      for nt in [false, true]:
        let src = pattern(5000, 3)
        check caseOk(src, some(pattern(1000, 9)), Case(seek: 10, notrunc: nt, transfer: tr))
        check caseOk(src, some(pattern(1000, 9)),
                     Case(seek: 7777, seekBytes: true, notrunc: nt, transfer: tr))
        check caseOk(src, none(string), Case(seek: 3, notrunc: nt, transfer: tr))
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, pattern(2000, 3))
    writeFile(dp, pattern(1000, 9))
    check run(@["if=" & sp, "of=" & dp, "seek=10"]).code == 0
    let got = readFile(dp)
    check got.len == 5120 + 2000
    check got[1000 ..< 5120] == newString(5120 - 1000)
    removeFile(sp)
    removeFile(dp)

suite "windd edges: count":
  test "count in blocks and in bytes, with skip and seek combined":
    let old = pattern(64 * K, 9)
    for tr in transfers:
      for nt in [false, true]:
        let src = pattern(3 * 64 * K + 17, 3)
        check caseOk(src, some(old), Case(count: some(5), notrunc: nt, transfer: tr))
        check caseOk(src, some(old), Case(count: some(777), countBytes: true, notrunc: nt,
                                          transfer: tr))
        check caseOk(src, some(old), Case(count: some(5), skip: 3, seek: 2, notrunc: nt,
                                          transfer: tr))
        check caseOk(src, some(old), Case(count: some(777), countBytes: true, skip: 17,
                                          skipBytes: true, seek: 1000, seekBytes: true,
                                          notrunc: nt, transfer: tr))
        check caseOk(src, none(string), Case(count: some(777), countBytes: true, skip: 100,
                                             skipBytes: true, seek: 5, notrunc: nt,
                                             transfer: tr))
        # A count beyond the source's end is clamped to what is there.
        check caseOk(pattern(3000, 3), some(old), Case(count: some(100), skip: 2, seek: 1,
                                                       notrunc: nt, transfer: tr))
        check caseOk(src, some(old), Case(count: some(0), seek: 2, notrunc: nt,
                                          transfer: tr))

suite "windd edges: nothing to write":
  test "skip past the end of the source: exit 0, the target is cut to the seek":
    for tr in transfers:
      let src = pattern(3000, 3)
      let old = pattern(8 * K, 9)
      check caseOk(src, some(old), Case(skip: 100, transfer: tr))
      check caseOk(src, some(old), Case(skip: 100, seek: 2, transfer: tr))
      check caseOk(src, some(old), Case(skip: 5000, skipBytes: true, seek: 1000,
                                        seekBytes: true, transfer: tr))
      check caseOk(src, some(pattern(100, 9)), Case(skip: 100, seek: 2, transfer: tr))

  test "notrunc with nothing to write leaves the target untouched, even a shorter one":
    for tr in transfers:
      let src = pattern(3000, 3)
      let short = pattern(100, 9)
      let long = pattern(8 * K, 9)
      check caseOk(src, some(short), Case(skip: 100, seek: 10, notrunc: true, transfer: tr))
      check caseOk(src, some(short), Case(count: some(0), seek: 10, notrunc: true,
                                          transfer: tr))
      check caseOk(src, some(long), Case(skip: 100, seek: 2, notrunc: true, transfer: tr))
      check caseOk(src, some(long), Case(count: some(0), seek: 2, notrunc: true,
                                         transfer: tr))
      check caseOk(pattern(0), some(short), Case(seek: 1000, seekBytes: true,
                                                 notrunc: true, transfer: tr))
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, pattern(3000, 3))
    writeFile(dp, pattern(100, 9))
    check run(@["if=" & sp, "of=" & dp, "skip=100", "seek=10", "conv=notrunc"]).code == 0
    check getFileSize(dp) == 100
    removeFile(sp)
    removeFile(dp)

suite "windd edges: operand refusals":
  test "malformed or unsupported values exit 1 and create nothing":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, pattern(4 * K))
    for bad in ["skip=-1", "skip=abc", "skip=1K", "skip=", "seek=-3", "seek=", "seek=0x10",
                "count=", "count=1M", "count=1.5", "iflag=fullblock", "iflag=skip_bytes,foo",
                "iflag=", "iflag=skip_bytes,", "oflag=append", "oflag=", "oflag=seek_bytes,sync",
                "conv=sync", "conv=notrunc,sync", "conv=", "bs=512"]:
      let r = run(@["if=" & sp, "of=" & dp, bad])
      check r.code == 1
      check not fileExists(dp)
    removeFile(sp)

  test "skip_bytes and count_bytes together are accepted":
    let src = pattern(8 * K, 3)
    check caseOk(src, none(string), Case(skip: 17, skipBytes: true, count: some(100),
                                         countBytes: true))
