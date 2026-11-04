## F34: UTF-16 that is not valid is refused, never turned into U+FFFD.

import std/[options, unittest]
import vendor/results
import windd/[errors, wide]

suite "strict UTF-16 to UTF-8":
  test "valid text, including a surrogate pair, converts":
    check fromWideStrict([uint16('a'), 0xD83D, 0xDE00]) == some("a\xF0\x9F\x98\x80")
    check fromWideStrict(newSeq[uint16]()) == some("")

  test "a lone high surrogate is refused":
    check fromWideStrict([uint16('a'), 0xD800, uint16('b')]).isNone

  test "a lone low surrogate is refused":
    check fromWideStrict([uint16(0xDC00), uint16('b')]).isNone

  test "the lossy fromWide still substitutes, for display text":
    check fromWide([uint16('a'), 0xD800]) == "a\xEF\xBF\xBD"

suite "console write chunking":
  const w = [uint16('a'), 0xD83D, 0xDE00, uint16('b')]

  test "a chunk never ends between the halves of a pair":
    check chunkLen(w, 0, 4, 2) == 1
    check chunkLen(w, 0, 4, 3) == 3
    check chunkLen(w, 1, 4, 1) == 1
    check chunkLen(w, 0, 4, 100) == 4

  test "a partial write that ends inside a pair resumes at the high half":
    check resumeAt(w, 0, 2) == 1
    check resumeAt(w, 0, 3) == 3
    check resumeAt(w, 0, 1) == 1
    check resumeAt(w, 0, 4) == 4
    check resumeAt(w, 1, 1) == 2

suite "bad argument message":
  test "names the 1-based position":
    check badArgumentMsg(2) == "argument 2 is not valid Unicode (unpaired surrogate)"

suite "command line split":
  test "a failed CommandLineToArgvW is a failure carrying its code, not no arguments":
    let r = argsFromArgv(nil, 0, Win32Code(8))
    check r.isErr
    check r.error.kind == afNoCommandLine
    check r.error.code == Win32Code(8)
