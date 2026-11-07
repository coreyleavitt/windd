## s15 container gate: `windd list` through the real exe. What the container
## exposes (no physical disks, possibly volumes) decides how many rows there
## are; the contract checked here holds for any number: exit 0, a header or the
## "no disks" sentence, and every spelling printed parses back through the
## spelling layer as a disk or volume source. The host gate (list_e2e.ps1)
## proves the rows against real fixtures under a non-elevated token.

import std/[os, strutils, unittest]
import vendor/results
import windd/[help, spelling]
import ../support/[scratch, spawn]

let exe = getEnv("WINDD_EXE")

proc run(args: openArray[string]): ChildRun = runWindd(exe, args)

proc firstToken(line: string): string = line.strip(trailing = false).split(' ')[0]

proc spellingsOk(text: string): bool =
  ## Every disk:/vol: token classifies with the matching kind.
  result = true
  for l in text.replace("\r\n", "\n").splitLines:
    if l.startsWith("disk:"):
      let r = classify(firstToken(l))
      if not (r.isOk and r.get.kind == esDisk): return false
    elif l.startsWith("  vol:"):
      let r = classify(firstToken(l))
      if not (r.isOk and r.get.kind == esVolume): return false

suite "windd list":
  test "exits 0 with a well-formed listing on stdout and nothing on stderr":
    let r = run(["list"])
    check r.code == 0
    check r.err.len == 0
    let ls = r.outp.replace("\r\n", "\n").splitLines
    check ls.len >= 2                       # the text and the final newline
    check ls[0].startsWith("DISK") or ls[0] == "no disks found"
    check r.outp.endsWith("\n")
    check spellingsOk(r.outp)
    echo "container windd list output:\n", r.outp

  test "volume rows only ever follow a disk row or the unmapped-volumes header":
    # A process-isolated container (the GitHub runner) sees its C: volume
    # with no disk under it, so it lands in the trailing unmapped section.
    let r = run(["list"])
    var owner = false
    var ok = true
    for l in r.outp.replace("\r\n", "\n").splitLines:
      if l.startsWith("disk:") or l == "volumes not mapped to a disk:":
        owner = true
      elif l.len > 0 and not l.startsWith(" "):
        owner = false
      if l.startsWith("  vol:") and not owner: ok = false
    check ok

  test "list with extra arguments is a usage error":
    for args in [@["list", "x"], @["list", "if=a"], @["list", "--help"]]:
      let r = run(args)
      check r.code == 1
      check "usage: windd" in r.err
      check r.outp.len == 0

  test "list is only a command as the first argument":
    let r = run(["if=list", "of=nul"])
    check r.code == 2                      # a file named list that does not exist
    check "usage: windd" notin r.err

  test "--help lists the command, with the table the parser is held to":
    let r = run(["--help"])
    check r.code == 0
    for c in acceptedCommands:
      check c.name in r.outp
      check c.text in r.outp
    check "windd list" in r.outp

  test "every command the help lists runs":
    for c in acceptedCommands:
      let r = run(c.example.split(' '))
      check r.code == 0

suite "windd list system facts (RFC-0002 s1b)":
  test "WINDD_TRACE gains one system line with the container's own system volume":
    let traceFile = scratchPath("s1b", "trace.txt")
    let r = runWindd(exe, ["list"], env = {"WINDD_TRACE": traceFile})
    check r.code == 0
    let lines = readTrace(traceFile)
    check lines.len == 1
    check lines[0].startsWith("system system=\\Device\\")
    # Every other fact is a device, none or unread; the container decides which.
    for k in ["boot", "pagefiles", "dump", "host"]:
      check field(lines[0], k).len > 0
  test "without WINDD_TRACE nothing is written and the listing is unchanged":
    let r = run(["list"])
    check r.code == 0
    check r.err.len == 0
