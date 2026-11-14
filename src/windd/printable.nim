## `printable`: a string that came from the system (a process image, a handle's
## NT path, a mount point, a volume or interface name), made safe to print to
## the elevated console. Any user process chooses such names, and a control
## sequence or a bidi override in one would rewrite the line around it.
##
## The text is decoded as UTF-8. A rune in the hostile set becomes one `?`.
## The set is the Unicode Default_Ignorable_Code_Point property minus the
## variation selectors (U+FE00-FE0F, U+E0100-E01EF), plus the C0 controls, DEL,
## the C1 controls, the line and paragraph separators, the bidi marks and
## isolates and the other format characters (Cf) listed below, and the
## noncharacters U+FFFE and U+FFFF. The variation selectors are allowed because
## they only pick a glyph variant of the character before them and cannot move
## the cursor; U+FE0F follows many emoji, so a name with an emoji would
## otherwise show a stray `?`. A byte that is not part of a valid sequence
## (overlong, surrogate, above U+10FFFF, truncated, stray) becomes one `?`.
## Everything else is kept. Pure.
##
## The result type is `Printable`, an object with a private field: only
## `printable`, `printables` and `lit` in this module can build one, so a record
## field typed `Printable` cannot be filled with raw system text. Taking a
## slice (`runeCut`, `afterLast`) and joining (`&`) stay inside the type: a
## slice of printable text at a character boundary is printable, so no caller
## sanitises a second time. The type ends where a message is assembled into a
## `string` (`$`), because output is bytes.
##
## A module whose public record has a `Printable` field re-exports this module
## (`export printable`), since Nim finds `$` only where it is imported; a module
## that builds or slices `Printable` imports it directly.

include "warnings.inc"
include "strict.inc"

from std/strutils import rfind
from std/unicode import nil

{.push raises: [], tags: [], noSideEffect.}

const hostileRanges = [
  (0x00, 0x1f), (0x7f, 0x9f),
  (0xad, 0xad),            # soft hyphen
  (0x34f, 0x34f),          # combining grapheme joiner
  (0x600, 0x605), (0x890, 0x891), (0x61c, 0x61c), (0x6dd, 0x6dd), (0x70f, 0x70f), (0x8e2, 0x8e2),
  (0x115f, 0x1160),        # Hangul fillers
  (0x17b4, 0x17b5),        # Khmer inherent vowels
  (0x180b, 0x180f),        # Mongolian variation selectors and vowel separator
  (0x200b, 0x200f), (0x2028, 0x202e), (0x2060, 0x206f),
  (0x2800, 0x2800),        # blank braille
  (0x3164, 0x3164), (0xfeff, 0xfeff), (0xffa0, 0xffa0),
  (0xfff0, 0xfffb),        # unassigned default-ignorables and the interlinear marks
  (0xfffe, 0xffff),        # noncharacters
  (0x110bd, 0x110bd), (0x110cd, 0x110cd), (0x13430, 0x1343f),
  (0x1bca0, 0x1bca3),
  (0x1d173, 0x1d17a),
  (0xe0000, 0xe00ff), (0xe01f0, 0xe0fff)]  # tags and the unassigned rest; U+E0100-E01EF are allowed

func hostile(c: int): bool =
  for (lo, hi) in hostileRanges:
    if c >= lo and c <= hi: return true
  false

func sanitize(s: string): string =
  result = ""
  var i = 0
  while i < s.len:
    let b = int(s[i])
    var need = 0                       # continuation bytes
    var cp = 0
    var lo = 0x80                      # the allowed range of the first continuation
    var hi = 0xbf
    if b < 0x80:
      cp = b
    elif b in 0xc2 .. 0xdf:
      need = 1; cp = b and 0x1f
    elif b in 0xe0 .. 0xef:
      need = 2; cp = b and 0x0f
      if b == 0xe0: lo = 0xa0
      if b == 0xed: hi = 0x9f
    elif b in 0xf0 .. 0xf4:
      need = 3; cp = b and 0x07
      if b == 0xf0: lo = 0x90
      if b == 0xf4: hi = 0x8f
    else:
      result.add '?'
      inc i
      continue
    var ok = i + need < s.len or need == 0
    if ok:
      for k in 1 .. need:
        let c = int(s[i + k])
        if c < (if k == 1: lo else: 0x80) or c > (if k == 1: hi else: 0xbf):
          ok = false
          break
        cp = (cp shl 6) or (c and 0x3f)
    if not ok:
      result.add '?'
      inc i
    elif hostile(cp):
      result.add '?'
      i += need + 1
    else:
      result.add s[i ..< i + need + 1]
      i += need + 1

type Printable* = object
  ## Text from the system that is safe to print. The field is private: the only
  ## ways in are `printable` (any string, sanitised) and `lit` (a compile-time
  ## constant already clean), so a field typed `Printable` cannot be assigned raw
  ## system text, and no other module can wrap a raw string. Identities that are
  ## matched or opened stay `string` and byte-exact.
  text: string

func printable*(s: string): Printable = Printable(text: sanitize(s))

func printables*(ss: openArray[string]): seq[Printable] =
  result = @[]
  for s in ss: result.add printable(s)

func lit*(s: static string): Printable =
  ## Constant text, checked at compile time to be printable already.
  static:
    doAssert sanitize(s) == s, "lit: the text is not printable"
  Printable(text: s)

func `$`*(p: Printable): string = p.text
func len*(p: Printable): int = p.text.len
func `&`*(a, b: Printable): Printable = Printable(text: a.text & b.text)

func runeLen*(p: Printable): int = unicode.runeLen(p.text)

func runeCut*(p: Printable; n: int): Printable =
  ## The first `n` characters. A cut at a character boundary of printable text
  ## is printable.
  Printable(text: unicode.runeSubStr(p.text, 0, n))

func afterLast*(p: Printable; sep: char): Printable =
  ## The text after the last `sep` (an ASCII character, so the cut is on a
  ## boundary); all of `p` when it has none.
  let i = p.text.rfind(sep)
  if i < 0: p else: Printable(text: p.text[i + 1 .. ^1])
