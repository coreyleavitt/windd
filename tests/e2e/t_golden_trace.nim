## s0c gate: the trace of the exe, compared to the transcripts committed in
## tests/golden/trace. This is the oracle for every slice that says trace
## output is byte-identical; it is not regenerated on a mismatch (see
## tests/support/trace_golden_regen.nim).
##
## Lines are decoded into key/value fields and compared field by field, with
## the machine-dependent fields masked (tests/support/trace_vectors.nim). The
## goldens come from the release exe, so the seam exe's `fault <name> pending`
## lines, written outside the Tracer, never appear in them.

import std/[os, sequtils, sets, strutils, unittest]
import ../support/[spawn, trace_vectors]

let exe = getEnv("WINDD_EXE")

proc readGolden(name: string): seq[string] =
  let path = traceGoldenDir() / name & ".txt"
  doAssert fileExists(path), "no golden " & path
  readFile(path).splitLines.filterIt(it.len > 0)

var sectorChecked = false

proc requireSector512() =
  ## `unit` is compared exactly, so a 4Kn scratch volume would fail every
  ## vector on that field; fail once, for that reason, before comparing.
  if sectorChecked: return
  let r = runVector(exe, vectors()[0])
  doAssert r.code == 0, r.output
  let units = r.trace.filterIt(it.startsWith("open role=")).mapIt(field(it, "unit"))
  doAssert units.len > 0 and units.allIt(it == "512"),
           "the scratch volume must have 512-byte sectors (the trace goldens " &
           "record unit=512); the open lines report unit " & $units
  sectorChecked = true

suite "trace goldens":
  test "WINDD_EXE names a built exe":
    check exe.len > 0
    check fileExists(exe)

  test "every vector is unique and has a golden, and every golden a vector":
    var names = initHashSet[string]()
    for v in vectors():
      check v.name notin names
      names.incl v.name
      check fileExists(traceGoldenDir() / v.name & ".txt")
    for f in walkFiles(traceGoldenDir() / "*.txt"):
      check extractFilename(f).changeFileExt("") in names

  test "the source's open line says which volume device it lives on, the target's says nothing":
    # RFC-0002 s3b: place= is the NT device of the source's volume, from the held
    # handle. It is masked in the goldens (the volume number is the machine's).
    let r = runVector(exe, vectors()[0])
    doAssert r.code == 0, r.output
    let opens = r.trace.filterIt(it.startsWith("open role="))
    check opens.len == 2
    check field(opens[0], "place").startsWith("\\Device\\")
    check field(opens[0], "place").len > "\\Device\\".len
    check "place=" notin opens[1]

  test "the xfer and done lines carry the depth-era fields at the depth-one shape on the session port, prep from the target":
    # RFC-0003 s1: later slices change these values only. The done line closes
    # the loop: its first word is not `xfer`, its ns is the machine's.
    for (name, prep) in [("copy-aligned", "extend"), ("copy-to-nul", "null"),
                         ("copy-notrunc-existing", "rewrite"),
                         ("copy-truncate-existing", "extend")]:
      for v in vectors():
        if v.name != name: continue
        let r = runVector(exe, v)
        check r.code == 0
        let x = r.linesOf("xfer ")
        let d = r.linesOf("done ")
        check x.len == 1
        check d.len == 1
        for (k, w) in [("rdepth", "8"), ("wdepth", "8"), ("asked", "none"), ("slots", "17"),
                     ("exec", "pipeline"), ("prep", prep)]:
          check field(x[0], k) == w
        check field(d[0], "bytesIn") == $v.srcSize
        check field(d[0], "bytesOut") == $v.srcSize
        check parseBiggestInt(field(d[0], "ns")) > 0
        # A file side took a port mode (skip where the file system allows it);
        # nul has no handle behind it.
        check field(d[0], "srcmode") in ["skip", "dequeue"]
        if prep == "null": check field(d[0], "dstmode") == "none"
        else: check field(d[0], "dstmode") in ["skip", "dequeue"]
        check r.trace.find(x[0]) < r.trace.find(d[0])
        for o in r.linesOf("open role="): check field(o, "bus") == "unknown"

  test "the masked fields are exactly the machine-dependent ones":
    check @maskedKeys == @["endpoint", "id", "mode", "attrs", "place", "ns"]
    check masked("open role=src endpoint=C:/t/a.bin unit=512 mode=0x00000008 attrs=0x20 id=fileid") ==
      "open role=src endpoint=* unit=512 mode=* attrs=* id=*"

  test "a changed unmasked field, a changed order and a missing line are reported":
    check differences(@["xfer size=1"], @["xfer size=1"]).len == 0
    check differences(@["xfer size=1"], @["xfer size=2"]).len == 1
    check differences(@["open role=src unit=512 buffered=0"],
                      @["open role=src buffered=0 unit=512"]).len == 1
    check differences(@["xfer size=1", "flush role=dst"], @["xfer size=1"]).len > 0

  for v in vectors():
    test v.name:
      requireSector512()
      let r = runVector(exe, v)
      check r.code == 0
      let diffs = differences(readGolden(v.name), r.trace)
      if diffs.len > 0: echo diffs.join("\n")
      check diffs.len == 0
