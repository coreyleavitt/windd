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

suite "bad argument message":
  test "names the 1-based position":
    check badArgumentMsg(2) == "argument 2 is not valid Unicode (unpaired surrogate)"

suite "command line split":
  test "a failed CommandLineToArgvW is a failure carrying its code, not no arguments":
    let r = argsFromArgv(nil, 0, Win32Code(8))
    check r.isErr
    check r.error.kind == afNoCommandLine
    check r.error.code == Win32Code(8)
