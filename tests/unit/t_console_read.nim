## RFC-0002 s5: the console reader in output.nim. The container reaches the
## non-console arm only (stdin is not a console here, so the read gives none)
## and the pure decoding of what ReadConsoleW returns. The console arm
## (ReadConsoleW itself, and a press at the prompt exiting 4) cannot run in a
## container: s12's host test owns it, through windd.exe on a real console.

import std/[options, unittest]
import vendor/results
import windd/[output, stop, win32]

proc stdinIsConsole(): bool =
  var mode: DWORD
  getConsoleMode(getStdHandle(STD_INPUT_HANDLE), addr mode) != 0

suite "the console reader":
  test "stdin that is not a console reads none":
    if stdinIsConsole():
      skip()
    else:
      let r = readAnswer(noStop())
      check r.isOk
      check r.get.isNone
  test "the line ReadConsoleW returns loses its CR LF and nothing else":
    check answerLine([uint16('7'), uint16('F'), 13, 10]) == "7F"
    check answerLine([uint16('a'), uint16(' '), uint16('b'), 13, 10]) == "a b"
    check answerLine([uint16('a'), 10]) == "a"
    check answerLine([uint16(13), 10]) == ""
    check answerLine(newSeq[uint16]()) == ""     # Ctrl+Z: no units
    check answerLine([uint16(0x00E9), 13, 10]) == "\xC3\xA9"
