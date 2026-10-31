## F116: the scratch helper removes a tree whose path is not ASCII, and refuses
## to register the temp root (or an empty name, which would name it) for removal.

import std/[os, unittest]
import ../support/scratch

suite "scratch":
  test "removeTree removes a directory whose path has non-ASCII characters":
    # The wide conversion decoded UTF-8 as Latin-1, so the attribute query named
    # a different path, found nothing and returned: the tree leaked.
    let dir = getTempDir() / ("windd-l7-\xC3\xA9\xE2\x82\xAC-" & $getCurrentProcessId())
    createDir(dir)
    writeFile(dir / "f\xC3\xB1.txt", "x")
    check dirExists(dir)
    removeTree(dir)
    check not dirExists(dir)

  test "scratchDir and track refuse an empty name or the temp root":
    let tmp = getTempDir()
    expect ValueError: discard scratchDir("", "x")
    expect ValueError: discard scratchDir("windd-l7", "")
    expect ValueError: discard scratchDir("", "")
    expect ValueError: discard scratchDir("windd-l7", "..")      # <temp> itself
    expect ValueError: discard scratchDir("..", "x")             # outside the temp root
    expect ValueError: discard track("")
    expect ValueError: discard track(tmp)
    expect ValueError: discard track(tmp / "")
    expect ValueError: discard track(tmp / "." )
    expect ValueError: discard track(tmp / "x" / "..")
    expect ValueError: discard track(parentDir(tmp.normalizedPath) / "elsewhere")

  test "a name under the temp root is accepted":
    check scratchRefusal(getTempDir() / "windd-l7-ok", getTempDir()) == ""
    check scratchRefusal(getTempDir() / "a" / "b", getTempDir()) == ""
    check scratchRefusal(getTempDir(), getTempDir()) == "the temp root itself"
    check scratchRefusal("", getTempDir()) == "empty path"
    # A sibling sharing the prefix is not under the root.
    check scratchRefusal(getTempDir().normalizedPath & "x" / "y", getTempDir()) == "outside the temp root"
