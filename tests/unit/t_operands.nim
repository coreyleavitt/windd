## s10 gate: the pure operand grammar. Size suffixes follow GNU coreutils
## dd.c parse_integer over xstrtoumax; refusals are exact strings.

import std/[options, unittest]
import vendor/results
import windd/[operands, plan, probetypes]

const
  KiB = 1024'i64
  MiB = KiB * 1024
  GiB = MiB * 1024

proc copyArgs(extra: varargs[string]): seq[string] =
  result = @["if=a", "of=b"]
  for e in extra: result.add e

proc okOf(extra: varargs[string]): Operands =
  let r = parse(copyArgs(extra))
  doAssert r.isOk, "rejected: " & (if r.isErr: r.error.msg else: "")
  r.get

proc errOf(args: openArray[string]): UsageError =
  let r = parse(args)
  doAssert r.isErr, "accepted: " & $(@args)
  r.error

proc msgOf(extra: varargs[string]): string = errOf(copyArgs(extra)).msg

proc size(s: string): int64 =
  let r = parseGnuSize(s)
  doAssert r.isOk, s & " rejected"
  r.get

proc sizeIs(s: string; want: int64): bool =
  ## A bool, not `check`: unittest's check does not fail inside a helper.
  let r = parseGnuSize(s)
  result = r.isOk and r.get == want
  if not result: echo "    size ", s, " wanted ", want, " got ", (if r.isOk: $r.get else: "error")

proc sizeFails(s: string; why: SizeError): bool =
  let r = parseGnuSize(s)
  result = r.isErr and r.error == why
  if not result: echo "    size ", s, " should fail with ", why

proc req(extra: varargs[string]): PlanRequest =
  let r = toPlanRequest(okOf(extra))
  doAssert r.isOk, "toPlanRequest failed: " & (if r.isErr: r.error.msg else: "")
  r.get

suite "size suffixes (GNU)":
  test "plain numbers and the byte suffixes":
    check sizeIs("0", 0)
    check sizeIs("1", 1)
    check sizeIs("512", 512)
    check sizeIs("7c", 7)
    check sizeIs("3w", 6)
    check sizeIs("2b", 1024)
    check sizeIs("+5", 5)

  test "K is 1024 and kB is 1000":
    check sizeIs("1K", 1024)
    check sizeIs("1k", 1024)
    check sizeIs("1KiB", 1024)
    check sizeIs("1kB", 1000)
    check sizeIs("1KB", 1000)
    check sizeIs("4K", 4096)
    check size("1kB") != size("1K")

  test "M G T P E, binary and decimal":
    check sizeIs("1M", MiB)
    check sizeIs("1MiB", MiB)
    check sizeIs("1MB", 1_000_000)
    check sizeIs("2G", 2 * GiB)
    check sizeIs("1GiB", GiB)
    check sizeIs("1GB", 1_000_000_000)
    check sizeIs("1T", GiB * 1024)
    check sizeIs("1TB", 1_000_000_000_000)
    check sizeIs("1P", GiB * 1024 * 1024)
    check sizeIs("1PB", 1_000_000_000_000_000)
    check sizeIs("1E", GiB * 1024 * 1024 * 1024)
    check sizeIs("1EB", 1_000_000_000_000_000_000)

  test "a bare suffix means one of it":
    check sizeIs("K", 1024)
    check sizeIs("M", MiB)
    check sizeIs("b", 512)

  test "the suffix letters are case-sensitive as in GNU":
    for bad in ["1m", "1g", "1t", "1B2", "1kb", "1Kb", "1mb", "1x", "1X2", "1 K"]:
      check sizeFails(bad, seInvalid)
    check sizeIs("1B", 1)       # GNU accepts a trailing B and ignores it

  test "x multiplies":
    check sizeIs("2x512", 1024)
    check sizeIs("1Mx2", 2 * MiB)
    check sizeIs("2x3x4", 24)
    check sizeIs("1kBx2", 2000)
    check sizeIs("0x10", 0)         # GNU: a zero factor
    check sizeFails("2x", seInvalid)
    check sizeFails("x2", seInvalid)
    check sizeFails("2xx3", seInvalid)

  test "garbage, empty and negative values are invalid":
    for bad in ["", "abc", "-1", "-0", "1.5", "0x", "1K1", "K1", "--1", "1,5", "1_000"]:
      check sizeFails(bad, seInvalid)

  test "overflow":
    check sizeFails("9223372036854775808", seOverflow)
    check sizeFails("99999999999999999999999", seOverflow)
    check sizeFails("8E", seOverflow)
    check sizeFails("1Y", seOverflow)
    check sizeFails("4000000000x4000000000", seOverflow)
    check sizeIs("9223372036854775807", high(int64))
    check sizeIs("7E", 7 * GiB * 1024 * 1024 * 1024)
    check sizeIs("0Y", 0)               # zero never overflows

suite "accepted operands":
  test "each plain operand lands in its field":
    let o = okOf("bs=4K", "skip=3", "seek=4", "count=5")
    check o.action == aCopy
    check o.src == "a"
    check o.dst == "b"
    check o.ibs == 4096
    check o.obs == 4096
    check o.skip == 3
    check o.seek == 4
    check o.count == some(5'i64)
    check o.status == stDefault
    check o.transferSize.isNone

  test "defaults: ibs and obs are 512, count is unbounded":
    let o = okOf()
    check o.ibs == 512
    check o.obs == 512
    check o.skip == 0
    check o.seek == 0
    check o.count.isNone
    check o.iflag == {}
    check o.oflag == {}
    check o.conv == {}

  test "ibs and obs differ":
    let o = okOf("ibs=1K", "obs=4K")
    check o.ibs == 1024
    check o.obs == 4096

  test "bs sets both and overrides ibs/obs in either order":
    for args in [@["bs=2K", "ibs=1K", "obs=4K"], @["ibs=1K", "obs=4K", "bs=2K"]]:
      let o = okOf(args)
      check o.ibs == 2048
      check o.obs == 2048

  test "numbers take GNU suffixes":
    check okOf("bs=2x512").ibs == 1024
    check okOf("bs=1Mx2").obs == 2 * MiB
    check okOf("skip=1K").skip == 1024
    check okOf("count=2b").count == some(1024'i64)

  test "iflag, oflag, conv and status values":
    let o = okOf("iflag=skip_bytes,count_bytes,fullblock,nocache",
                 "oflag=seek_bytes,sync,dsync,direct",
                 "conv=notrunc,fsync,fdatasync", "status=progress")
    check o.iflag == {ifSkipBytes, ifCountBytes, ifFullblock, ifNocache}
    check o.oflag == {ofSeekBytes, ofSync, ofDsync, ofDirect}
    check o.conv == {cvNotrunc, cvFsync, cvFdatasync}
    check o.status == stProgress
    check okOf("iflag=direct").iflag == {ifDirect}
    check okOf("oflag=nocache").oflag == {ofNocache}
    check okOf("conv=excl").conv == {cvExcl}
    check okOf("conv=nocreat").conv == {cvNocreat}
    check okOf("status=noxfer").status == stNoxfer
    check okOf("status=none").status == stNone

  test "--transfer-size":
    check okOf("--transfer-size=64K").transferSize == some(64 * KiB)
    check okOf("--transfer-size=2M").transferSize == some(2 * MiB)

  test "--help and --version are actions":
    check parse(["--help"]).get.action == aHelp
    check parse(["--version"]).get.action == aVersion

  test "a B in skip, seek or count counts bytes (GNU)":
    let o = okOf("skip=1kB", "seek=3B", "count=2MiB")
    check o.skip == 1000
    check o.seek == 3
    check o.count == some(2 * MiB)
    check ifSkipBytes in o.iflag
    check ofSeekBytes in o.oflag
    check ifCountBytes in o.iflag

suite "repetition":
  test "the last operand wins":
    check okOf("bs=1K", "bs=2K").ibs == 2048
    check okOf("skip=1", "skip=9").skip == 9
    check okOf("seek=1", "seek=9").seek == 9
    check okOf("count=1", "count=9").count == some(9'i64)
    check okOf("status=none", "status=progress").status == stProgress
    let r = parse(@["if=a", "if=c", "of=b", "of=d"])
    check r.get.src == "c"
    check r.get.dst == "d"
    check okOf("--transfer-size=1M", "--transfer-size=2M").transferSize == some(2 * MiB)

  test "flags from repeated iflag, oflag and conv accumulate":
    check okOf("iflag=skip_bytes", "iflag=count_bytes").iflag == {ifSkipBytes, ifCountBytes}
    check okOf("oflag=sync", "oflag=seek_bytes").oflag == {ofSync, ofSeekBytes}
    check okOf("conv=notrunc", "conv=fsync", "conv=notrunc").conv == {cvNotrunc, cvFsync}

suite "units":
  test "skip and count are ibs units, seek is obs units":
    let r = req("ibs=1K", "obs=4K", "skip=2", "seek=3", "count=5")
    check r.srcOff == 2048
    check r.dstOff == 3 * 4096
    check r.count == some(5 * 1024'i64)

  test "bs sets all three units":
    let r = req("bs=4K", "skip=1", "seek=1", "count=1")
    check r.srcOff == 4096
    check r.dstOff == 4096
    check r.count == some(4096'i64)

  test "the _bytes flags make the value bytes":
    let r = req("ibs=1K", "obs=4K", "skip=17", "seek=33", "count=100",
                 "iflag=skip_bytes,count_bytes", "oflag=seek_bytes")
    check r.srcOff == 17
    check r.dstOff == 33
    check r.count == some(100'i64)

  test "each _bytes flag affects only its own operand":
    let r = req("ibs=1K", "obs=4K", "skip=2", "seek=3", "count=5", "iflag=skip_bytes")
    check r.srcOff == 2
    check r.dstOff == 3 * 4096
    check r.count == some(5 * 1024'i64)
    let c = req("ibs=1K", "obs=4K", "skip=2", "seek=3", "count=5", "oflag=seek_bytes")
    check c.srcOff == 2048
    check c.dstOff == 3
    check c.count == some(5 * 1024'i64)

  test "no count stays unbounded; notrunc comes from conv":
    check req().count.isNone
    check not req().notrunc
    check req("conv=notrunc").notrunc
    check not req("conv=fsync").notrunc

  test "byte offsets that overflow are usage errors":
    for bad in ["skip=1E", "seek=4E", "skip=4000000000G", "seek=2P"]:
      let r = toPlanRequest(okOf(bad, "bs=4K"))
      check r.isErr
    check toPlanRequest(okOf("skip=9223372036854775807")).isErr
    # a count beyond any source means everything, not an error
    check toPlanRequest(okOf("count=9223372036854775807")).isOk

  test "the transfer size is --transfer-size, else max(ibs, obs, 1 MiB)":
    check req().transferSize == int(MiB)
    check req("bs=4M").transferSize == int(4 * MiB)
    check req("bs=4K").transferSize == int(MiB)
    check req("ibs=2M", "obs=512").transferSize == int(2 * MiB)
    check req("ibs=512", "obs=8M").transferSize == int(8 * MiB)
    check req("bs=4M", "--transfer-size=64K").transferSize == int(64 * KiB)

suite "policy":
  test "operands that act on the open and the end":
    let p = policy(okOf("conv=excl", "oflag=sync", "conv=fsync", "status=noxfer"))
    check p.disposition == tdCreateNew
    check p.writeThrough
    check p.flush
    check policy(okOf("oflag=dsync")).writeThrough
    check policy(okOf("conv=fdatasync")).flush
    check policy(okOf("conv=nocreat")).disposition == tdExisting
    check policy(okOf("conv=notrunc")).disposition == tdAlways
    let d = policy(okOf())
    check d.disposition == tdAlways
    check not d.writeThrough and not d.flush
    check not d.srcDirect and not d.dstDirect

  test "direct is carried per role":
    let s = policy(okOf("iflag=direct"))
    check s.srcDirect and not s.dstDirect
    let t = policy(okOf("oflag=direct"))
    check t.dstDirect and not t.srcDirect

suite "refusals and usage errors":
  test "conv refusals name the owning RFC, exactly":
    check msgOf("conv=noerror") == "conv=noerror is not supported yet (planned: RFC-0005, rescue reads)"
    check msgOf("conv=sync") == "conv=sync is not supported yet (planned: RFC-0005, rescue reads)"
    check msgOf("conv=sparse") ==
      "conv=sparse is not supported yet (planned: RFC-0006, streams and images)"
    for c in ["ascii", "ebcdic", "ibm", "block", "unblock", "lcase", "ucase", "swab"]:
      check msgOf("conv=" & c) == "conv=" & c & " is out of scope for windd"

  test "oflag=append is out of scope":
    check msgOf("oflag=append") == "oflag=append is out of scope for windd"

  test "a refusal inside a list is found, and a refusal is not a usage error":
    check msgOf("conv=notrunc,noerror") ==
      "conv=noerror is not supported yet (planned: RFC-0005, rescue reads)"
    check not errOf(copyArgs("conv=noerror")).showUsage
    check not errOf(copyArgs("oflag=append")).showUsage

  test "excl together with nocreat is a usage error":
    check msgOf("conv=excl,nocreat") == "conv=excl and conv=nocreat cannot be combined"
    check msgOf("conv=excl", "conv=nocreat") == "conv=excl and conv=nocreat cannot be combined"

  test "direct together with nocache is a usage error":
    check errOf(copyArgs("iflag=direct,nocache")).showUsage
    check errOf(copyArgs("oflag=nocache", "oflag=direct")).showUsage

  test "unknown operands, flags and values name the bad token":
    check msgOf("foo=1") == "unrecognized operand 'foo=1'"
    check msgOf("foo") == "unrecognized operand 'foo'"
    check msgOf("--frobnicate") == "unrecognized option '--frobnicate'"
    check msgOf("iflag=skip_bytes,foo") == "invalid input flag: foo"
    check msgOf("iflag=append") == "invalid input flag: append"
    check msgOf("oflag=seek_bytes,wat") == "invalid output flag: wat"
    check msgOf("oflag=fullblock") == "invalid output flag: fullblock"
    check msgOf("conv=notrunc,wat") == "invalid conversion: wat"
    check msgOf("conv=") == "invalid conversion: "
    check msgOf("status=loud") == "invalid status level: loud"
    check msgOf("iflag=skip_bytes,") == "invalid input flag: "
    check errOf(copyArgs("foo=1")).showUsage

  test "malformed sizes name the operand and value":
    check msgOf("bs=abc") == "invalid number: bs=abc"
    check msgOf("skip=-1") == "invalid number: skip=-1"
    check msgOf("seek=") == "invalid number: seek="
    check msgOf("count=1.5") == "invalid number: count=1.5"
    check msgOf("ibs=1m") == "invalid number: ibs=1m"
    check msgOf("skip=99999999999999999999") == "number too large: skip=99999999999999999999"
    check msgOf("--transfer-size=junk") == "invalid number: --transfer-size=junk"
    check msgOf("--transfer-size=2T") == "number too large: --transfer-size=2T"

  test "zero block sizes are usage errors":
    check msgOf("bs=0") == "invalid number: bs=0 (must be at least 1)"
    check msgOf("ibs=0") == "invalid number: ibs=0 (must be at least 1)"
    check msgOf("obs=0x5") == "invalid number: obs=0x5 (must be at least 1)"
    check msgOf("--transfer-size=0") == "invalid number: --transfer-size=0 (must be at least 1)"

  test "empty values and missing endpoints":
    check msgOf("if=") == "if= needs a value"
    check msgOf("of=") == "of= needs a value"
    check errOf(["of=b"]).msg ==
      "missing if= (reading standard input is planned: RFC-0006, streams and images)"
    check errOf(["if=a"]).msg ==
      "missing of= (writing standard output is planned: RFC-0006, streams and images)"

  test "the - spelling is the spelling layer's, not this one's":
    let o = parse(["if=-", "of=b"])
    check o.isOk
    check o.get.src == "-"

  test "empty argv asks for the synopsis only":
    let e = errOf(newSeq[string]())
    check e.msg == ""
    check e.showUsage
    check usageSynopsis.len > 0
