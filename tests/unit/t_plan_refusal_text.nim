## The words of every plan refusal, pinned as literals (what the user reads is
## the contract), and F109: the planner refuses after the open, so a target the
## open created is already on disk, empty. The refusal says so, in the words the
## interrupted open uses; the file is reported, not deleted, and the exit code is
## the refusal's. `created` is the open's own fact (`dst.facts.created`).

import std/[options, strutils, unittest]
import vendor/results
import windd/[endpoint, plan, refusal]
import ../support/window

proc fileId(n: uint8): Identity =
  var f = FileIdentity(volume: 7, source: idFileId)
  f.fileId[0] = n
  known(f)

proc side(identity = fileId(1); length = knownExtent(4096); caps = {cRead, cWrite};
          maxTransfer = unlimited): EndpointInfo =
  EndpointInfo(geo: Geometry(length: length, unit: Unit(512), maxTransfer: maxTransfer),
               caps: caps, identity: identity)

proc refusedText(r: PlanRequest; src, dst: EndpointInfo; created = false): string =
  let p = plan(r, src, dst)
  doAssert p.isErr, "planned"
  render(p.error, spelled("in.bin", "out.bin"), created)

suite "every plan refusal reads as it always has":
  let base = PlanRequest(count: some(1024'i64), transferSize: anyTransfer)

  test "an identity that cannot be established names the side":
    check refusedText(base, side(unverifiable()), side(fileId(2))) ==
      "the source's identity could not be established, so the same-file check " &
      "cannot run: in.bin"
    check refusedText(base, side(), side(unverifiable())) ==
      "the target's identity could not be established, so the same-file check " &
      "cannot run: out.bin"

  test "a missing capability names the side":
    check refusedText(base, side(caps = {}), side()) ==
      "the source does not support reading: in.bin"
    check refusedText(base, side(), side(caps = {cRead})) ==
      "the target does not support writing: out.bin"
    check refusedText(PlanRequest(dstOff: Pos[rDst](100), eof: eofKeep, count: some(1024'i64), transferSize: anyTransfer),
                      side(), side(fileId(2), caps = {cWrite})) ==
      "the target does not support reading, which keeping its existing bytes needs: out.bin"

  test "a geometry that cannot carry the copy":
    check refusedText(base, side(maxTransfer = boundedBytes(256)), side()) ==
      "the endpoints' maximum transfer is too small for the sector size"
    check refusedText(PlanRequest(transferSize: anyTransfer), side(length = unboundedExtent), side(fileId(2))) ==
      "the source has no length, so a count is required"

  test "a target that cannot grow and is too small carries both sizes":
    check refusedText(base, side(), side(fileId(2), length = knownExtent(512), caps = {cRead, cWrite})) ==
      "the write needs 1024 bytes of the target but it holds 512"

  test "the same file, and the overlap":
    check refusedText(base, side(), side()) ==
      "source and target are the same file (copying a file onto itself needs conv=notrunc)"
    check refusedText(PlanRequest(eof: eofKeep, dstOff: Pos[rDst](512), count: some(2048'i64), transferSize: anyTransfer),
                      side(), side()) ==
      "source and target are the same file and their ranges overlap with the target " &
      "ahead of the source: a forward copy would overwrite bytes it has not read yet"

suite "a plan refusal names the empty target it left":
  let sameFile = refusal(wSameFile)
  let aboutSrc = aboutSide(Why(kind: wCannotRead), rSrc)
  let aboutDst = aboutSide(Why(kind: wCannotWrite), rDst)

  test "a refusal after the open created the target says so":
    check render(sameFile, spelled("in.bin", "out.bin"), true) ==
      "source and target are the same file (copying a file onto itself needs " &
      "conv=notrunc); the empty target out.bin was created"
    check render(aboutDst, spelled("in.bin", "out.bin"), true) ==
      "the target does not support writing: out.bin; the empty target out.bin was created"

  test "the note is the one the interrupted open uses":
    check render(sameFile, spelled("in.bin", "out.bin"), true).endsWith(
      emptyTargetNote("out.bin"))
    check emptyTargetNote("out.bin") == "; the empty target out.bin was created"

  test "a target that was already there gets no note":
    check render(aboutSrc, spelled("in.bin", "out.bin"), false) ==
      "the source does not support reading: in.bin"

suite "the pre-prompt size rule is the planner's own":
  let text = spelled("in.bin", "disk:3")

  proc sized(r: PlanRequest; srcLen, dstLen: int64): tuple[plan, early: Result[void, Refusal]] =
    let p = plan(r, side(length = knownExtent(srcLen)),
                 side(fileId(2), length = knownExtent(dstLen)))
    let planned = if p.isErr: Result[void, Refusal].err(p.error) else: Result[void, Refusal].ok()
    (planned, fitsRefusal(r, knownExtent(srcLen), Unit(512), knownExtent(dstLen), Unit(512)))

  test "an oversize source gives the same refusal, in the same words, on a disk and a volume":
    let r = PlanRequest(transferSize: anyTransfer)
    # A disk (64 KiB) and a volume (60 KiB) of the same disk, one source.
    for dstLen in [65536'i64, 61440'i64]:
      let both = sized(r, 65536 + 512, dstLen)
      check both.plan.isErr and both.early.isErr
      if both.plan.isErr and both.early.isErr:
        check render(both.early.error, text) == render(both.plan.error, text)

  test "an exact fit is ok for both":
    let r = PlanRequest(transferSize: anyTransfer)
    for dstLen in [65536'i64, 61440'i64]:
      let both = sized(r, dstLen, dstLen)
      check both.plan.isOk and both.early.isOk
