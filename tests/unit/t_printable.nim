## printable: a string from the system, made safe to print to the console.
## Controls, DEL, C1, bidi and other format runes become `?`; valid text,
## including multi-byte, is kept; invalid UTF-8 becomes `?` per bad byte. Pure.

import std/[unicode, unittest]
import windd/printable

proc noControls(s: string): bool =
  for r in s.runes:
    let c = int(r)
    if c < 0x20 or c in 0x7f .. 0x9f or c in 0x200b .. 0x200f or c in 0x2028 .. 0x202e or
       c in 0x2060 .. 0x206f or c == 0xfeff or c == 0x061c:
      return false
  true

suite "printable":
  test "ordinary text, including non-ASCII, is unchanged":
    check printable("C:\\Users\\caf\xc3\xa9\\x.exe") == "C:\\Users\\caf\xc3\xa9\\x.exe"
    check printable("") == ""
    check printable("\xe6\x97\xa5\xe6\x9c\xac") == "\xe6\x97\xa5\xe6\x9c\xac"
  test "C0, DEL and C1 controls become ?":
    check printable("a\x1b[2Jb\r\n\x00\x7f") == "a?[2Jb????"
    check printable("a\xc2\x85b\xc2\x9bc") == "a?b?c"
  test "bidi and format runes become ?":
    for s in ["\xe2\x80\x8e", "\xe2\x80\x8f", "\xe2\x80\xaa", "\xe2\x80\xae", "\xe2\x81\xa6",
              "\xe2\x81\xa9", "\xd8\x9c", "\xe2\x80\x8b", "\xef\xbb\xbf", "\xe2\x80\xa8",
              "\xc2\xad", "\xf3\xa0\x80\x81"]:
      check printable("x" & s & "y") == "x?y"
  test "invisible filler runes become ?":
    # U+115F, U+1160, U+3164, U+FFA0 (Hangul fillers) and U+2800 (blank braille)
    for s in ["\xe1\x85\x9f", "\xe1\x85\xa0", "\xe3\x85\xa4", "\xef\xbe\xa0", "\xe2\xa0\x80"]:
      check printable("x" & s & "y") == "x?y"
  test "invalid UTF-8 becomes ?":
    check printable("a\xffb") == "a?b"
    check printable("a\xc3") == "a??".substr(0, 1) or printable("a\xc3") == "a?"
    check printable("\xc0\x80") == "??"                     # overlong
    check printable("\xed\xa0\x80") == "???"                # a surrogate
    check printable("\xf4\x90\x80\x80") == "????"           # above U+10FFFF
  test "the result never holds a control rune":
    check noControls(printable("\x01\xe2\x80\xaeevil\xe2\x81\xa7\x9b\xc2\x9b\x1b]0;t\x07"))
