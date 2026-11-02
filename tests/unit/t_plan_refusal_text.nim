## The words of every plan refusal, pinned as literals (what the user reads is
## the contract), and F109: the planner refuses after the open, so a target the
## open created is already on disk, empty. The refusal says so, in the words the
## interrupted open uses; the file is reported, not deleted, and the exit code is
## the refusal's. `created` is the open's own fact (`dst.facts.created`).

import std/[options, strutils, unittest]
import vendor/results
import windd/[endpoint, plan, refusal]

proc fileId(n: uint8): Identity =
  var f = FileIdentity(volume: 7, source: idFileId)
  f.fileId[0] = n
  known(f)

proc side(identity = fileId(1); length = some(4096'i64); caps = {cRead, cWrite};
          maxTransfer = int.high): EndpointInfo =
  EndpointInfo(geo: Geometry(length: length, unit: 512, maxTransfer: maxTransfer),
               caps: caps, identity: identity)

proc refusedText(r: PlanRequest; src, dst: EndpointInfo; created = false): string =
  let p = plan(r, src, dst)
  doAssert p.isErr, "planned"
  render(p.error, "in.bin", "out.bin", created)

suite "every plan refusal reads as it always has":
  let base = PlanRequest(count: some(1024'i64))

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
    check refusedText(PlanRequest(dstOff: 100, notrunc: true, count: some(1024'i64)),
                      side(), side(fileId(2), caps = {cWrite})) ==
      "the target does not support reading, which keeping its existing bytes needs: out.bin"

  test "a geometry that cannot carry the copy":
    check refusedText(base, side(maxTransfer = 256), side()) ==
      "the endpoints' maximum transfer is too small for the sector size"
    check refusedText(PlanRequest(), side(length = none(int64)), side(fileId(2))) ==
      "the source has no length, so a count is required"

  test "the same file, and the overlap":
    check refusedText(base, side(), side()) ==
      "source and target are the same file (copying a file onto itself needs conv=notrunc)"
    check refusedText(PlanRequest(notrunc: true, dstOff: 512, count: some(2048'i64)),
                      side(), side()) ==
      "source and target are the same file and their ranges overlap with the target " &
      "ahead of the source: a forward copy would overwrite bytes it has not read yet"

suite "a plan refusal names the empty target it left":
  let sameFile = Refusal(why: Why(kind: wSameFile))
  let aboutSrc = aboutSide(wCannotRead, rSrc)
  let aboutDst = aboutSide(wCannotWrite, rDst)

  test "a refusal after the open created the target says so":
    check render(sameFile, "in.bin", "out.bin", true) ==
      "source and target are the same file (copying a file onto itself needs " &
      "conv=notrunc); the empty target out.bin was created"
    check render(aboutDst, "in.bin", "out.bin", true) ==
      "the target does not support writing: out.bin; the empty target out.bin was created"

  test "the note is the one the interrupted open uses":
    check render(sameFile, "in.bin", "out.bin", true).endsWith(
      emptyTargetNote("out.bin"))
    check emptyTargetNote("out.bin") == "; the empty target out.bin was created"

  test "a target that was already there gets no note":
    check render(aboutSrc, "in.bin", "out.bin", false) ==
      "the source does not support reading: in.bin"

  test "words already written render as they are":
    check render(textRefusal("nul is not a source: X")) == "nul is not a source: X"
