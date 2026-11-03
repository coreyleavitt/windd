## The typed issuers (endpoint.nim: issueRead, issueMergeRead, issueWrite,
## issueEof) are the one place a source position and a target position meet the
## untyped method call, and the engine is their only caller. A second caller
## would be a place the two sides could be mixed that the types do not see
## (RFC-0007 section A, s22c), so this holds the call sites: every `issue*` call
## in src/windd is in engine.nim, and endpoint.nim only defines them.

import std/[os, strutils, unittest]

const
  issuers = ["issueRead", "issueMergeRead", "issueWrite", "issueEof"]
  engineFile = "engine.nim"
  definingFile = "endpoint.nim"

proc callsIn(text: string): seq[string] =
  ## The lines of `text` that name an issuer: a call, or anything else that
  ## could hand one on (a reference, a rename). Comments do not count.
  for raw in text.splitLines:
    let code = raw.split('#')[0]
    for name in issuers:
      if name in code:
        result.add raw.strip
        break

proc outsideEngine(dir: string): seq[string] =
  ## `file: line` for each mention of an issuer outside engine.nim and the file
  ## that defines them.
  for f in walkFiles(dir / "*.nim"):
    let name = extractFilename(f)
    if name in [engineFile, definingFile]: continue
    for l in callsIn(readFile(f)):
      result.add name & ": " & l

let srcDir = currentSourcePath().parentDir.parentDir.parentDir / "src" / "windd"

suite "the engine is the only caller of the typed issuers":
  test "no module of src/windd but the engine and the defining module names an issuer":
    check outsideEngine(srcDir).len == 0
    for f in outsideEngine(srcDir): echo f

  test "the engine does call them (the lint is looking at the right file)":
    let hits = callsIn(readFile(srcDir / engineFile))
    check hits.len > 0
    for name in ["issueRead", "issueWrite"]:
      var found = false
      for l in hits:
        if name & "(" in l: found = true
      check found

  test "the defining module defines every issuer":
    let text = readFile(srcDir / definingFile)
    for name in issuers:
      check ("proc " & name & "*") in text

  test "a call elsewhere is found, and a comment is not":
    check callsIn("  discard dst.issueWrite(io, off, 1, buf)").len == 1
    check callsIn("  let f = issueEof").len == 1
    check callsIn("  # issueRead is the engine's").len == 0
    check callsIn("  discard dst.start(io, ioWrite, off, 1, buf)").len == 0
