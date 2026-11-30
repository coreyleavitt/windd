## s10 gate: the pure operand grammar. Size suffixes follow GNU coreutils
## dd.c parse_integer over xstrtoumax; refusals are exact strings.

import std/[options, os, sets, strutils, unittest]
import vendor/results
import windd/[errors, help, operands, plan, probetypes, progress, refusal, shape, trace, uac]

const
  KiB = 1024'i64
  MiB = KiB * 1024
  GiB = MiB * 1024

proc copyArgs(extra: varargs[string]): seq[string] =
  result = @["if=a", "of=b"]
  for e in extra: result.add e

proc copyOf(o: Operands): CopyOperands =
  ## The copy payload of a parse that is one.
  case o.action
  of aCopy: o.copy
  of aHelp, aVersion, aList: raiseAssert "not a copy: " & $o.action

proc `==`(a, b: CopyPolicy): bool =
  (a.disposition, a.writeThrough, a.flush, a.srcDirect, a.dstDirect) ==
    (b.disposition, b.writeThrough, b.flush, b.srcDirect, b.dstDirect)

proc `==`(a, b: CopyOperands): bool =
  (a.src, a.dst, a.ibs, a.obs, a.skipGiven, a.srcOff, a.dstOff, a.count, a.eof,
   a.transferSize, a.queueDepth, a.status, a.allowFixed, a.yes, a.elevate) ==
    (b.src, b.dst, b.ibs, b.obs, b.skipGiven, b.srcOff, b.dstOff, b.count, b.eof,
     b.transferSize, b.queueDepth, b.status, b.allowFixed, b.yes, b.elevate) and a.policy == b.policy

proc okOf(extra: varargs[string]): CopyOperands =
  let r = parse(copyArgs(extra))
  doAssert r.isOk, "rejected: " & (if r.isErr: r.error.msg else: "")
  copyOf(r.get)

proc errOf(args: openArray[string]): UsageError =
  let r = parse(args)
  doAssert r.isErr, "accepted: " & $(@args)
  r.error

proc msgOf(extra: varargs[string]): string = errOf(copyArgs(extra)).msg

proc refusalOf(args: openArray[string]): Option[UsageError] =
  ## The one error a command line gets, wherever it is made.
  let r = parse(args)
  if r.isErr: return some(r.error)
  none(UsageError)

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

proc req(extra: varargs[string]): PlanRequest = toPlanRequest(okOf(extra))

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
    check o.src == "a"
    check o.dst == "b"
    check o.ibs == 4096
    check o.obs == 4096
    check o.skipGiven == 3
    check o.srcOff == Pos[rSrc](3 * 4096)
    check o.dstOff == Pos[rDst](4 * 4096)
    check o.count == some(5 * 4096'i64)
    check o.status.isNone
    check o.transferSize == int(MiB)

  test "defaults: ibs and obs are 512, count is unbounded":
    let o = okOf()
    check o.ibs == 512
    check o.obs == 512
    check o.skipGiven == 0
    check o.srcOff == Pos[rSrc](0)
    check o.dstOff == Pos[rDst](0)
    check o.count.isNone
    check o.eof == eofTruncate
    check o.policy == CopyPolicy(disposition: tdAlways)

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
    check okOf("skip=1K", "bs=1").srcOff == Pos[rSrc](1024)
    check okOf("count=2b", "bs=1").count == some(1024'i64)

  test "iflag, oflag, conv and status values":
    let o = okOf("iflag=fullblock,nocache", "oflag=sync,dsync,direct",
                 "conv=notrunc,fsync,fdatasync", "status=progress")
    check o.policy == CopyPolicy(disposition: tdAlways, writeThrough: true, flush: true,
                                 dstDirect: true)
    check o.eof == eofKeep
    check o.status == some(stProgress)
    check okOf("iflag=direct").policy.srcDirect
    check okOf("oflag=nocache").policy == CopyPolicy(disposition: tdAlways)
    check okOf("conv=excl").policy.disposition == tdCreateNew
    check okOf("conv=nocreat").policy.disposition == tdExisting
    check okOf("status=noxfer").status == some(stNoxfer)
    check okOf("status=none").status == some(stNone)

  test "--allow-fixed and --yes are windd switches, off unless given":
    check not okOf().allowFixed
    check not okOf().yes
    check okOf("--allow-fixed").allowFixed
    check not okOf("--allow-fixed").yes
    check okOf("--yes").yes
    check not okOf("--yes").allowFixed
    check okOf("--yes", "--allow-fixed", "--yes").yes

  test "--no-elevate is a switch: epAsk by default, epDeny with it, repeated is accepted":
    check okOf().elevate == epAsk
    check okOf("--no-elevate").elevate == epDeny
    check okOf("--no-elevate", "--yes", "--no-elevate").elevate == epDeny
    check okOf("--yes").elevate == epAsk

  test "--no-elevate takes no value":
    check errOf(copyArgs("--no-elevate=1")).msg == "unrecognized option '--no-elevate=1'"

  test "with a file target both switches are accepted and change nothing else":
    let plain = okOf()
    var both = okOf("--allow-fixed", "--yes")
    check both.allowFixed and both.yes
    both.allowFixed = false
    both.yes = false
    check both == plain

  test "the two switches take no value":
    check errOf(copyArgs("--yes=1")).msg == "unrecognized option '--yes=1'"
    check errOf(copyArgs("--allow-fixed=1")).msg == "unrecognized option '--allow-fixed=1'"

  test "the help lines for the two switches say they apply to device targets":
    for sw in [swAllowFixed, swYes]:
      check switchRows[sw].text.contains("device")

  test "--transfer-size":
    check okOf("--transfer-size=64K").transferSize == int(64 * KiB)
    check okOf("--transfer-size=2M").transferSize == int(2 * MiB)

  test "--queue-depth is a depth for both sides, none when not given":
    check okOf().queueDepth == none(Depth)
    check okOf("--queue-depth=1").queueDepth == some(Depth(1))
    check okOf("--queue-depth=4").queueDepth == some(Depth(4))
    check okOf("--queue-depth=64").queueDepth == some(Depth(64))
  test "help documents --queue-depth beside --transfer-size":
    check "--queue-depth=N" in helpText
    check helpText.find("--transfer-size=N") < helpText.find("--queue-depth=N")
    check helpText.find("--queue-depth=N") < helpText.find("--allow-fixed")
    check "1 to 64" in switchRows[swQueueDepth].text
  test "the hidden --elevated entry is in neither the help nor the synopsis (RFC-0009)":
    check "--elevated" notin helpText
    check "--elevated" notin usageSynopsis
    for row in switchRows:
      check "--elevated" notin row.usage & row.name & row.text

  test "--help and --version are actions":
    check parse(["--help"]).get.action == aHelp
    check parse(["--version"]).get.action == aVersion

  test "a B in skip, seek or count counts bytes (GNU)":
    let o = okOf("skip=1kB", "seek=3B", "count=2MiB")
    check o.srcOff == Pos[rSrc](1000)
    check o.dstOff == Pos[rDst](3)
    check o.count == some(2 * MiB)

suite "repetition":
  test "the last operand wins":
    check okOf("bs=1K", "bs=2K").ibs == 2048
    check okOf("skip=1", "skip=9").skipGiven == 9
    check okOf("skip=1", "skip=9", "bs=1").srcOff == Pos[rSrc](9)
    check okOf("seek=1", "seek=9", "bs=1").dstOff == Pos[rDst](9)
    check okOf("count=1", "count=9", "bs=1").count == some(9'i64)
    check okOf("status=none", "status=progress").status == some(stProgress)
    let r = copyOf(parse(@["if=a", "if=c", "of=b", "of=d"]).get)
    check r.src == "c"
    check r.dst == "d"
    check okOf("--transfer-size=1M", "--transfer-size=2M").transferSize == int(2 * MiB)
    check okOf("--queue-depth=2", "--queue-depth=8").queueDepth == some(Depth(8))

  test "flags from repeated iflag, oflag and conv accumulate":
    let i = okOf("iflag=skip_bytes", "iflag=count_bytes", "skip=2", "count=3", "bs=1K")
    check i.srcOff == Pos[rSrc](2)
    check i.count == some(3'i64)
    let o = okOf("oflag=sync", "oflag=seek_bytes", "seek=4", "bs=1K")
    check o.policy.writeThrough
    check o.dstOff == Pos[rDst](4)
    let c = okOf("conv=notrunc", "conv=fsync", "conv=notrunc")
    check c.eof == eofKeep
    check c.policy.flush

suite "units":
  test "skip and count are ibs units, seek is obs units":
    let r = req("ibs=1K", "obs=4K", "skip=2", "seek=3", "count=5")
    check r.srcOff == Pos[rSrc](2048)
    check r.dstOff == Pos[rDst](3 * 4096)
    check r.count == some(5 * 1024'i64)

  test "bs sets all three units":
    let r = req("bs=4K", "skip=1", "seek=1", "count=1")
    check r.srcOff == Pos[rSrc](4096)
    check r.dstOff == Pos[rDst](4096)
    check r.count == some(4096'i64)

  test "the _bytes flags make the value bytes":
    let r = req("ibs=1K", "obs=4K", "skip=17", "seek=33", "count=100",
                 "iflag=skip_bytes,count_bytes", "oflag=seek_bytes")
    check r.srcOff == Pos[rSrc](17)
    check r.dstOff == Pos[rDst](33)
    check r.count == some(100'i64)

  test "each _bytes flag affects only its own operand":
    let r = req("ibs=1K", "obs=4K", "skip=2", "seek=3", "count=5", "iflag=skip_bytes")
    check r.srcOff == Pos[rSrc](2)
    check r.dstOff == Pos[rDst](3 * 4096)
    check r.count == some(5 * 1024'i64)
    let c = req("ibs=1K", "obs=4K", "skip=2", "seek=3", "count=5", "oflag=seek_bytes")
    check c.srcOff == Pos[rSrc](2048)
    check c.dstOff == Pos[rDst](3)
    check c.count == some(5 * 1024'i64)

  test "no count stays unbounded; notrunc comes from conv":
    check req().count.isNone
    check req().eof == eofTruncate
    check req("conv=notrunc").eof == eofKeep
    check req("conv=fsync").eof == eofTruncate

  test "byte offsets that overflow are usage errors":
    for bad in ["skip=1E", "seek=4E", "skip=4000000000G", "seek=2P"]:
      check refusalOf(copyArgs(bad, "bs=4K")).isSome
    check refusalOf(copyArgs("skip=9223372036854775807")).isSome
    # a count beyond any source means everything, not an error
    check refusalOf(copyArgs("count=9223372036854775807")).isNone

  test "the transfer size is --transfer-size, else max(ibs, obs, 1 MiB)":
    check req().transferSize == int(MiB)
    check req("bs=4M").transferSize == int(4 * MiB)
    check req("bs=4K").transferSize == int(MiB)
    check req("ibs=2M", "obs=512").transferSize == int(2 * MiB)
    check req("ibs=512", "obs=8M").transferSize == int(8 * MiB)
    check req("bs=4M", "--transfer-size=64K").transferSize == int(64 * KiB)

  test "the transfer size is capped at maxTransferSize, by flag or by block size":
    check req("--transfer-size=1T").transferSize == maxTransferSize
    check req("ibs=1T", "obs=512").transferSize == maxTransferSize
    check req("ibs=2T", "obs=512").transferSize == maxTransferSize

suite "units by flag and by bs":
  # ibs=1K obs=4K: skip and count read the input unit, seek the output unit.
  const units = ["ibs=1K", "obs=4K"]
  proc rq(extra: varargs[string]): PlanRequest = req(@units & @extra)

  test "each operand with and without its own flag":
    check rq("skip=3").srcOff == Pos[rSrc](3072)
    check rq("skip=3", "iflag=skip_bytes").srcOff == Pos[rSrc](3)
    check rq("seek=3").dstOff == Pos[rDst](12288)
    check rq("seek=3", "oflag=seek_bytes").dstOff == Pos[rDst](3)
    check rq("count=3").count == some(3072'i64)
    check rq("count=3", "iflag=count_bytes").count == some(3'i64)

  test "bs overrides both units, wherever it is given":
    for args in [@["bs=2K", "skip=3", "seek=3", "count=3"],
                 @["skip=3", "seek=3", "count=3", "bs=2K"]]:
      let r = req(@units & args)
      check r.srcOff == Pos[rSrc](6144)
      check r.dstOff == Pos[rDst](6144)
      check r.count == some(6144'i64)
    let b = req(@units & @["bs=2K", "skip=3", "seek=3", "count=3", "iflag=skip_bytes,count_bytes",
                           "oflag=seek_bytes"])
    check b.srcOff == Pos[rSrc](3)
    check b.dstOff == Pos[rDst](3)
    check b.count == some(3'i64)

  test "a B in the value counts bytes for that operand, and the last given wins":
    check rq("skip=1kB").srcOff == Pos[rSrc](1000)
    check rq("seek=3B").dstOff == Pos[rDst](3)
    check rq("count=2kB").count == some(2000'i64)
    check rq("skip=1kB", "skip=5").srcOff == Pos[rSrc](5120)
    check rq("skip=5", "skip=1kB").srcOff == Pos[rSrc](1000)
    check rq("skip=1kB", "skip=5", "iflag=skip_bytes").srcOff == Pos[rSrc](5)

  test "the count clamps to the largest byte offset; skip and seek at the limit are exact":
    let top = 1'i64 shl 62
    check rq("count=9223372036854775807").count == some(top)
    check rq("count=4503599627370497").count == some(top)
    check rq("count=4503599627370496").count == some(top)
    check rq("count=4611686018427387905", "iflag=count_bytes").count == some(top)
    check rq("count=4611686018427387903", "iflag=count_bytes").count == some(top - 1)
    check rq("skip=4503599627370496").srcOff == Pos[rSrc](top)
    check rq("seek=1125899906842624").dstOff == Pos[rDst](top)
    check req("skip=0", "ibs=4E").srcOff == Pos[rSrc](0)

suite "overflow against the other faults of a line":
  const big = "skip=9999999999999999"
  const bigSeek = "seek=9999999999999999"
  proc msg(args: openArray[string]): string =
    let e = refusalOf(args)
    doAssert e.isSome, "accepted: " & $(@args)
    e.get.msg

  test "the overflow is a refusal with no synopsis, skip before seek":
    for args in [@[big], @[bigSeek], @[big, bigSeek], @[bigSeek, big]]:
      check not errOf(copyArgs(args)).showUsage
    check msg(copyArgs(big)) == "skip is too large: it overflows a byte offset"
    check msg(copyArgs(bigSeek)) == "seek is too large: it overflows a byte offset"
    check msg(copyArgs(big, bigSeek)) == "skip is too large: it overflows a byte offset"
    check msg(copyArgs(bigSeek, big)) == "skip is too large: it overflows a byte offset"

  test "every other fault of the line wins over an overflow":
    check msg(@[big, "of=b"]) == msg(@["of=b"])
    check msg(@["if=a", big]) == msg(@["if=a"])
    check msg(@["if=a", "of=b", big, "foo=1"]) == "unrecognized operand 'foo=1'"
    check msg(@["if=a", "of=b", big, "bs=abc"]) == "invalid number: bs=abc"
    check msg(@["if=a", "of=b", big, "conv=excl,nocreat"]) ==
      "conv=excl and conv=nocreat cannot be combined"
    check msg(@["if=a", "of=b", big, "iflag=direct,nocache"]) ==
      "direct and nocache cannot be combined"
    check msg(@["if=a", "of=b", big, "conv=sync"]) ==
      "conv=sync is not supported yet (planned: RFC-0005, rescue reads)"
    check parse(@["if=a", "of=b", big, "--help"]).get.action == aHelp
    check parse(@["if=a", "of=b", bigSeek, "--version"]).get.action == aVersion

suite "policy":
  test "operands that act on the open and the end":
    let p = okOf("conv=excl", "oflag=sync", "conv=fsync", "status=noxfer").policy
    check p.disposition == tdCreateNew
    check p.writeThrough
    check p.flush
    check okOf("oflag=dsync").policy.writeThrough
    check okOf("conv=fdatasync").policy.flush
    check okOf("conv=nocreat").policy.disposition == tdExisting
    check okOf("conv=notrunc").policy.disposition == tdAlways
    let d = okOf().policy
    check d.disposition == tdAlways
    check not d.writeThrough and not d.flush
    check not d.srcDirect and not d.dstDirect

  test "direct is carried per role":
    let s = okOf("iflag=direct").policy
    check s.srcDirect and not s.dstDirect
    let t = okOf("oflag=direct").policy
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
    check msgOf("count=99999999999999999999") == "number too large: count=99999999999999999999"
    check msgOf("count=9223372036854775808") == "number too large: count=9223372036854775808"
    check msgOf("--transfer-size=junk") == "invalid number: --transfer-size=junk"
    check msgOf("--transfer-size=2T") == "number too large: --transfer-size=2T"

  test "zero block sizes are usage errors":
    check msgOf("bs=0") == "invalid number: bs=0 (must be at least 1)"
    check msgOf("ibs=0") == "invalid number: ibs=0 (must be at least 1)"
    check msgOf("obs=0x5") == "invalid number: obs=0x5 (must be at least 1)"
    check msgOf("--transfer-size=0") == "invalid number: --transfer-size=0 (must be at least 1)"
    check msgOf("--queue-depth=0") == "invalid number: --queue-depth=0 (must be at least 1)"
    check msgOf("--queue-depth=65") == "invalid number: --queue-depth=65 (must be at most 64)"
    check msgOf("--queue-depth=junk") == "invalid number: --queue-depth=junk"
    check msgOf("--queue-depth=") == "invalid number: --queue-depth="
    check msgOf("--queue-depth") == "unrecognized option '--queue-depth'"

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
    check copyOf(o.get).src == "-"

  test "empty argv asks for the synopsis only":
    let e = errOf(newSeq[string]())
    check e.msg == ""
    check e.showUsage
    check usageSynopsis.len > 0

suite "characterization (RFC-0007 s18a)":
  ## Every spelling the grammar accepts or refuses today, with its exact outcome,
  ## written literally so a table-driven rewrite cannot move a message unseen.

  test "every accepted flag spelling lands in its set":
    # Each spelling's whole effect, against the plain copy.
    let plain = okOf("bs=1K", "skip=2", "seek=2", "count=2")
    check okOf("iflag=skip_bytes", "bs=1K", "skip=2", "seek=2", "count=2").srcOff == Pos[rSrc](2)
    check okOf("iflag=count_bytes", "bs=1K", "skip=2", "seek=2", "count=2").count == some(2'i64)
    check okOf("iflag=direct").policy.srcDirect
    check okOf("iflag=fullblock", "bs=1K", "skip=2", "seek=2", "count=2") == plain
    check okOf("iflag=nocache", "bs=1K", "skip=2", "seek=2", "count=2") == plain
    check okOf("oflag=seek_bytes", "bs=1K", "skip=2", "seek=2", "count=2").dstOff == Pos[rDst](2)
    check okOf("oflag=sync").policy.writeThrough
    check okOf("oflag=dsync").policy.writeThrough
    check okOf("oflag=direct").policy.dstDirect
    check okOf("oflag=nocache", "bs=1K", "skip=2", "seek=2", "count=2") == plain
    check okOf("conv=notrunc").eof == eofKeep
    check okOf("conv=excl").policy.disposition == tdCreateNew
    check okOf("conv=nocreat").policy.disposition == tdExisting
    check okOf("conv=fsync").policy.flush
    check okOf("conv=fdatasync").policy.flush

  test "a refused conv or oflag spelling is a refusal, exactly, without the synopsis":
    for (v, want) in [
        ("noerror", "conv=noerror is not supported yet (planned: RFC-0005, rescue reads)"),
        ("sync", "conv=sync is not supported yet (planned: RFC-0005, rescue reads)"),
        ("sparse", "conv=sparse is not supported yet (planned: RFC-0006, streams and images)"),
        ("ascii", "conv=ascii is out of scope for windd"),
        ("ebcdic", "conv=ebcdic is out of scope for windd"),
        ("ibm", "conv=ibm is out of scope for windd"),
        ("block", "conv=block is out of scope for windd"),
        ("unblock", "conv=unblock is out of scope for windd"),
        ("lcase", "conv=lcase is out of scope for windd"),
        ("ucase", "conv=ucase is out of scope for windd"),
        ("swab", "conv=swab is out of scope for windd")]:
      let e = errOf(copyArgs("conv=" & v))
      check e.msg == want
      check not e.showUsage
    let a = errOf(copyArgs("oflag=append"))
    check a.msg == "oflag=append is out of scope for windd"
    check not a.showUsage

  test "the order an error is reported across a list is item by item":
    check msgOf("conv=notrunc,noerror,wat") ==
      "conv=noerror is not supported yet (planned: RFC-0005, rescue reads)"
    check msgOf("conv=wat,noerror") == "invalid conversion: wat"
    check msgOf("conv=sparse,sync") ==
      "conv=sparse is not supported yet (planned: RFC-0006, streams and images)"
    check msgOf("conv=swab,ascii") == "conv=swab is out of scope for windd"
    check msgOf("conv=notrunc,fsync,") == "invalid conversion: "
    check msgOf("conv=,noerror") == "invalid conversion: "
    check msgOf("oflag=sync,append") == "oflag=append is out of scope for windd"
    check msgOf("oflag=append,wat") == "oflag=append is out of scope for windd"
    check msgOf("oflag=wat,append") == "invalid output flag: wat"
    check msgOf("oflag=sync,fullblock,append") == "invalid output flag: fullblock"
    check msgOf("iflag=wat,direct,nocache") == "invalid input flag: wat"
    check msgOf("iflag=direct,nocache,wat") == "invalid input flag: wat"
    check msgOf("iflag=direct,append") == "invalid input flag: append"
    check errOf(copyArgs("conv=wat,noerror")).showUsage
    check not errOf(copyArgs("oflag=append,wat")).showUsage
    check errOf(copyArgs("iflag=wat")).showUsage
    # across operands the first one in argv order reports
    check msgOf("conv=wat", "oflag=append") == "invalid conversion: wat"
    check msgOf("oflag=append", "conv=wat") == "oflag=append is out of scope for windd"
    check msgOf("bs=abc", "conv=wat") == "invalid number: bs=abc"

  test "status takes a comma list, the last good level wins, the first bad one reports":
    check okOf("status=progress,none").status == some(stNone)
    check okOf("status=none,progress,noxfer").status == some(stNoxfer)
    check okOf("status=noxfer", "status=progress").status == some(stProgress)
    check msgOf("status=progress,loud,none") == "invalid status level: loud"
    check msgOf("status=loud,none") == "invalid status level: loud"
    check msgOf("status=none,loud") == "invalid status level: loud"
    check msgOf("status=") == "invalid status level: "
    check msgOf("status=none,") == "invalid status level: "
    check msgOf("status=default") == "invalid status level: default"
    check msgOf("status=stDefault") == "invalid status level: stDefault"
    check errOf(copyArgs("status=loud")).showUsage

  test "spellings are exact: case, underscores and padding are not normalised":
    check msgOf("iflag=skipbytes") == "invalid input flag: skipbytes"
    check msgOf("iflag=SKIP_BYTES") == "invalid input flag: SKIP_BYTES"
    check msgOf("iflag=Skip_Bytes") == "invalid input flag: Skip_Bytes"
    check msgOf("iflag=count_Bytes") == "invalid input flag: count_Bytes"
    check msgOf("iflag=countbytes") == "invalid input flag: countbytes"
    check msgOf("iflag=ifSkipBytes") == "invalid input flag: ifSkipBytes"
    check msgOf("oflag=seekbytes") == "invalid output flag: seekbytes"
    check msgOf("oflag=SEEK_BYTES") == "invalid output flag: SEEK_BYTES"
    check msgOf("oflag=Sync") == "invalid output flag: Sync"
    check msgOf("oflag=APPEND") == "invalid output flag: APPEND"
    check msgOf("conv=NOTRUNC") == "invalid conversion: NOTRUNC"
    check msgOf("conv=Noerror") == "invalid conversion: Noerror"
    check msgOf("conv=no_trunc") == "invalid conversion: no_trunc"
    check msgOf("conv=fData_sync") == "invalid conversion: fData_sync"
    check msgOf("conv= notrunc") == "invalid conversion:  notrunc"
    check msgOf("conv=notrunc ") == "invalid conversion: notrunc "
    check msgOf("status=Progress") == "invalid status level: Progress"
    check msgOf("status=NONE") == "invalid status level: NONE"
    check msgOf("status= none") == "invalid status level:  none"

  test "operand names are exact and a value is needed for the equals sign":
    check msgOf("IF=a") == "unrecognized operand 'IF=a'"
    check msgOf("Bs=1") == "unrecognized operand 'Bs=1'"
    check msgOf("conv") == "unrecognized operand 'conv'"
    check msgOf("if") == "unrecognized operand 'if'"
    check msgOf("=x") == "unrecognized operand '=x'"
    check msgOf("") == "unrecognized operand ''"
    check msgOf("-x") == "unrecognized operand '-x'"
    check msgOf("list") == "unrecognized operand 'list'"
    check msgOf("skipbytes=1") == "unrecognized operand 'skipbytes=1'"
    check msgOf("--transfer-size") == "unrecognized option '--transfer-size'"
    check msgOf("--bs=4") == "unrecognized option '--bs=4'"
    check msgOf("--help=x") == "unrecognized option '--help=x'"
    check msgOf("--version=1") == "unrecognized option '--version=1'"
    check msgOf("--HELP") == "unrecognized option '--HELP'"
    check msgOf("--transfer-size=") == "invalid number: --transfer-size="
    check msgOf("--") == "unrecognized option '--'"

  test "--help and --version are acted on where they are reached":
    check parse(["foo=1", "--help"]).error.msg == "unrecognized operand 'foo=1'"
    check parse(["--help", "foo=1"]).get.action == aHelp
    check parse(["--version", "foo=1"]).get.action == aVersion
    check parse(["if=a", "--help"]).get.action == aHelp
    check parse(["list", "x"]).error.msg == "list takes no arguments"
    check parse(["list"]).get.action == aList

  test "the missing-endpoint and conflict checks come after every operand parses":
    check errOf(["bs=abc"]).msg == "invalid number: bs=abc"
    check errOf(["conv=excl,nocreat"]).msg ==
      "missing if= (reading standard input is planned: RFC-0006, streams and images)"
    check msgOf("conv=excl,nocreat", "iflag=direct,nocache") ==
      "conv=excl and conv=nocreat cannot be combined"
    check msgOf("iflag=direct,nocache", "oflag=direct,nocache") ==
      "direct and nocache cannot be combined"

suite "operand tables (RFC-0007 s18a)":
  test "skipbytes and SKIP_BYTES are refused, as is any spelling only a normalising parser takes":
    check msgOf("iflag=skipbytes") == "invalid input flag: skipbytes"
    check msgOf("iflag=SKIP_BYTES") == "invalid input flag: SKIP_BYTES"
    check msgOf("oflag=SeekBytes") == "invalid output flag: SeekBytes"
    check msgOf("conv=NoTrunc") == "invalid conversion: NoTrunc"
    check msgOf("status=Progress") == "invalid status level: Progress"

  test "the synopsis built from the operand rows is the one help has always printed":
    check usageSynopsis ==
      "usage: windd if=<source> of=<target> [bs=N] [ibs=N] [obs=N] [count=N] [skip=N]\n" &
      "             [seek=N] [iflag=FLAGS] [oflag=FLAGS] [conv=CONVS] [status=LEVEL]\n" &
      "             [--transfer-size=N] [--queue-depth=N] [--allow-fixed] [--yes]\n" &
      "             [--no-elevate]\n" &
      "       windd list\n" &
      "       windd --help | --version"

  test "every operand and switch has a row, and the help lines are the 33 the help lists":
    check ord(high(Operand)) + 1 == 12
    check ord(high(Switch)) + 1 == 7
    check acceptedOperands.len == 33
    check acceptedOperands[0].name == "if=SOURCE"
    check acceptedOperands[8].name == "iflag=skip_bytes"
    check acceptedOperands[26].name == "--transfer-size=N"
    check acceptedOperands[27].name == "--queue-depth=N"
    check acceptedOperands[28].name == "--allow-fixed"
    check acceptedOperands[29].name == "--yes"
    check acceptedOperands[30].name == "--no-elevate"
    check acceptedOperands[32].name == "--version"

  test "every operand the help lists is accepted by the parser":
    ## Was an e2e test (27 spawns, each asserting exit 0 for `if= of= <example>`).
    ## Exit 0 needs the parse and the plan request to succeed; --help and
    ## --version are acted on where reached, so their examples parse to an action.
    var tried = 0
    var rejected: seq[string] = @[]
    for d in acceptedOperands:
      if d.example.len == 0: continue         # if= and of=, which every copy carries
      inc tried
      let r = parse(copyArgs(d.example))
      if r.isErr:
        rejected.add d.example & ": " & r.error.msg
    check rejected == newSeq[string]()
    check tried == 31
    # Each row's own example is among those tried: a row dropped from the
    # iteration is seen here, not only in the count.
    var seen = initHashSet[string]()
    for d in acceptedOperands: seen.incl d.example
    for op in Operand:
      if operandRows[op].example.len > 0: check operandRows[op].example in seen
    for sw in Switch: check switchRows[sw].example in seen

# The Not-supported paragraph of help is hand-written (grouped, hand-wrapped), so
# nothing renders it from the flag tables. `entries` reads what it names: the
# paragraph's first sentence, whitespace folded, minus its parentheses, is
# `NAME=value` items where a bare word continues the NAME before it
# (`conv=ascii, ebcdic`) and `and` joins the last. An entry is a whole
# `NAME=value`, never a substring of one: `fsync` does not stand for `sync`.
func entries(paragraph: string): HashSet[string] =
  result = initHashSet[string]()
  var folded = paragraph.splitWhitespace.join(" ")
  let stop = folded.find(". ")
  if stop >= 0: folded = folded[0 ..< stop]
  let colon = folded.find("): ")
  if colon >= 0: folded = folded[colon + 3 .. ^1]
  var plain = ""
  var depth = 0
  for c in folded:
    if c == '(': inc depth
    elif c == ')': dec depth
    elif depth == 0: plain.add c
  var name = ""
  for word in plain.replace(",", " ").replace(";", " ").splitWhitespace:
    if word == "and": continue
    let eq = word.find('=')
    if eq >= 0:
      name = word[0 ..< eq]
      result.incl word
    elif name.len > 0:
      result.incl name & "=" & word

func drift(refused: seq[string]; paragraph: string): seq[string] =
  ## Disagreements, either way: a refused row the paragraph does not name, and an
  ## entry the paragraph names that no refused row backs.
  result = @[]
  let named = entries(paragraph)
  let rows = refused.toHashSet
  for r in refused:
    if r notin named: result.add "unnamed: " & r
  for e in named:
    if e notin rows: result.add "unbacked: " & e

suite "help's Not-supported paragraph":
  test "names exactly the refused flag rows":
    check drift(refusedSpellings(), notSupportedText).len == 0
    check entries(notSupportedText).len == 12

  test "a refused row missing from the text is seen":
    # `conv=fsync` is supported and `conv=sync` is refused: a substring match
    # would pass this text, a whole-entry match does not.
    let cut = notSupportedText.replace("conv=sync (planned:", "conv=fsync (planned:")
    check "unnamed: conv=sync" in drift(refusedSpellings(), cut)
    let grouped = notSupportedText.replace(" swab and", " and")
    check "unnamed: conv=swab" in drift(refusedSpellings(), grouped)

  test "an entry no refused row backs is seen":
    check "unbacked: conv=fake" in
      drift(refusedSpellings(), notSupportedText.replace("conv=sparse", "conv=fake"))
    check "unbacked: conv=notrunc" in
      drift(refusedSpellings(), notSupportedText.replace("swab and", "swab, notrunc and"))

  test "a refused row the tables gain is seen":
    check "unnamed: oflag=fake" in drift(refusedSpellings() & "oflag=fake", notSupportedText)

  test "entries across a line break, a group and a parenthesis are read":
    let got = entries(notSupportedText)
    check "conv=lcase" in got       # after the break that ends a line of the group
    check "conv=sync" in got        # before a parenthesis that breaks mid-note
    check "oflag=append" in got     # after `and`
    check "conv=RFC-0005" notin got

func rfcDrift(planned: seq[tuple[spelling: string, rfc: PlannedRfc]];
              paragraph: string): seq[string] =
  ## A planned row whose parenthesised RFC in the paragraph is not the row's own.
  result = @[]
  let folded = paragraph.splitWhitespace.join(" ")
  for p in planned:
    let at = folded.find(p.spelling)
    let open = folded.find('(', at)
    let close = folded.find(')', open)
    if at < 0 or open < 0 or close < 0 or $p.rfc notin folded[open .. close]:
      result.add "wrong rfc: " & p.spelling

suite "help's Not-supported paragraph, RFC numbers":
  test "each planned row's RFC is the one its group is parenthesised with":
    check rfcDrift(plannedSpellings(), notSupportedText).len == 0

  test "a wrong RFC number in the text is seen":
    check "wrong rfc: conv=sparse" in
      rfcDrift(plannedSpellings(), notSupportedText.replace("(RFC-0006)", "(RFC-0007)"))
    check "wrong rfc: conv=sync" in
      rfcDrift(plannedSpellings(), notSupportedText.replace("RFC-0005", "RFC-0006"))

const helpLine: array[Feature, string] = [
  # Each feature's words in help's hand-written prose, keyed so a new member needs one;
  # the RFC in each is a literal here (RFC-0006 owns streams and pipes, RFC-0002 device writes),
  # so a change to featureInfo that help follows is still seen.
  fStdin: "`-` (standard streams) is not supported yet (planned: RFC-0006)",
  fStdout: "`-` (standard streams) is not supported yet (planned: RFC-0006)",
  fPipe: "Pipes and character devices are planned for RFC-0006"]

func unnamedFeatures(text: string): seq[Feature] =
  ## The features whose line a help text does not carry, read across its wrapping.
  let flat = text.splitWhitespace.join(" ")
  result = @[]
  for f in Feature:
    if helpLine[f] notin flat: result.add f

proc repoRfc(id: string): string =
  ## The RFC file of an id like "RFC-0006", or "" when docs/rfc has none.
  let dir = currentSourcePath().parentDir.parentDir.parentDir / "docs" / "rfc"
  for f in walkFiles(dir / (id[4 .. ^1] & "-*.md")): return f

suite "not-yet-supported features":
  test "each has an owner RFC that exists, a topic, and a help line naming its owner":
    for f in Feature:
      let info = featureInfo[f]
      check repoRfc($info.rfc).len > 0
      check plannedTopic[info.rfc].len > 0
      check info.what.len > 0
      check $info.rfc in helpLine[f]
    check unnamedFeatures(helpText).len == 0

  test "a feature whose line help lost is seen":
    check unnamedFeatures(helpText.replace("Pipes and character", "Character")) == @[fPipe]
    check unnamedFeatures(helpText.replace("(standard streams)", "(streams)")) ==
      @[fStdin, fStdout]

  test "a refusal for a feature names the topic its row states":
    for f in Feature:
      let words = render(aboutSide(Why(kind: wFeature, feature: f), rDst), spelled("", "x"))
      check ("planned: " & $featureInfo[f].rfc & ", " & plannedTopic[featureInfo[f].rfc] & ")") in words

  test "every planned RFC of the one table has a file, and operands' planned rows use it":
    for r in PlannedRfc:
      check repoRfc($r).len > 0
      check plannedTopic[r].len > 0
    check plannedSpellings().len == 3
    for p in plannedSpellings():
      check repoRfc($p.rfc).len > 0

  test "the pipe refusal names the topic RFC-0006 has everywhere else":
    check render(aboutSide(Why(kind: wFeature, feature: fPipe), rDst), spelled("", "x")).contains(
      "(planned: RFC-0006, streams and images)")

  test "the transfer size row says the size is rounded up, as RFC-0001 plans":
    check switchRows[swTransferSize].text.contains("rounded up")
    check not switchRows[swTransferSize].text.contains("a multiple of")

  test "help documents each environment variable under the name its reader uses":
    check documentedEnv[0].name.startsWith(traceEnv & "=")
    check documentedEnv[1].name.startsWith(progressIntervalEnv & "=")
    check ("(default " & $defaultProgressIntervalMs & ")") in documentedEnv[1].text

  test "a missing if= or of= reads the table":
    check missingOperand(fStdin, "if") ==
      "missing if= (reading standard input is planned: RFC-0006, streams and images)"
    check missingOperand(fStdout, "of") ==
      "missing of= (writing standard output is planned: RFC-0006, streams and images)"
