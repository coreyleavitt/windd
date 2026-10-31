## F109: the planner refuses after the open, so a target the open created is
## already on disk, empty. The refusal says so, in the words the interrupted
## open uses; the file is reported, not deleted, and the exit code is the
## refusal's. `created` is the open's own fact (`dst.facts.created`).

import std/[options, strutils, unittest]
import windd/[cli, endpoint]

suite "a plan refusal names the empty target it left":
  let sameFile = Refusal(msg: "source and target are the same file")
  let aboutSrc = Refusal(msg: "the source does not support reading", role: some(rSrc))
  let aboutDst = Refusal(msg: "the target does not support writing", role: some(rDst))

  test "a refusal after the open created the target says so":
    check planRefusalText(sameFile, "in.bin", "out.bin", true) ==
      "source and target are the same file; the empty target out.bin was created"
    check planRefusalText(aboutDst, "in.bin", "out.bin", true) ==
      "the target does not support writing: out.bin; the empty target out.bin was created"

  test "the note is the one the interrupted open uses":
    check planRefusalText(sameFile, "in.bin", "out.bin", true).endsWith(
      "; the empty target out.bin was created")

  test "a target that was already there gets no note":
    check planRefusalText(sameFile, "in.bin", "out.bin", false) ==
      "source and target are the same file"
    check planRefusalText(aboutSrc, "in.bin", "out.bin", false) ==
      "the source does not support reading: in.bin"
