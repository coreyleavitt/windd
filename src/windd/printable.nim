## `printable`: a string that came from the system (a process image, a handle's
## NT path, a mount point, a volume or interface name), made safe to print to
## the elevated console. Any user process chooses such names, and a control
## sequence or a bidi override in one would rewrite the line around it.
##
## The text is decoded as UTF-8. A rune that is a C0 control, DEL, a C1
## control, a line or paragraph separator, a format character (bidi marks and
## isolates, zero-width and joiner characters, the BOM, soft hyphen, tag
## characters and the other Cf runes), blank braille, or any other Unicode
## Default_Ignorable_Code_Point (U+034F, the variation selectors, the Hangul
## fillers, the Khmer and Mongolian ignorables) becomes one `?`. A byte that
## is not part of a valid sequence (overlong, surrogate, above U+10FFFF,
## truncated, stray) becomes one `?`. Everything else is kept. Pure.
##
## The result type is `Printable`, a distinct string whose only entries are
## `printable` and the compile-time `lit`, so a record field typed `Printable`
## cannot be filled with raw system text.

include "warnings.inc"
include "strict.inc"

{.push raises: [], tags: [], noSideEffect.}

const hostileRanges = [
  (0x00, 0x1f), (0x7f, 0x9f),
  (0xad, 0xad),            # soft hyphen
  (0x34f, 0x34f),          # combining grapheme joiner
  (0x600, 0x605), (0x61c, 0x61c), (0x6dd, 0x6dd), (0x70f, 0x70f), (0x8e2, 0x8e2),
  (0x115f, 0x1160),        # Hangul fillers
  (0x17b4, 0x17b5),        # Khmer inherent vowels
  (0x180b, 0x180f),        # Mongolian variation selectors and vowel separator
  (0x200b, 0x200f), (0x2028, 0x202e), (0x2060, 0x206f),
  (0x2800, 0x2800),        # blank braille
  (0x3164, 0x3164), (0xfe00, 0xfe0f), (0xfeff, 0xfeff), (0xffa0, 0xffa0),
  (0xfff0, 0xfffb),        # unassigned default-ignorables and the interlinear marks
  (0x110bd, 0x110bd), (0x110cd, 0x110cd), (0x13430, 0x1343f),
  (0x1bca0, 0x1bca3),
  (0x1d159, 0x1d159), (0x1d173, 0x1d17a),
  (0xe0000, 0xe0fff)]      # tags and the variation selectors supplement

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

type Printable* = distinct string
  ## Text from the system that is safe to print. The only ways in are `printable`
  ## (any string, sanitised) and `lit` (a compile-time constant already clean), so
  ## a field typed `Printable` cannot be assigned raw system text: a producer that
  ## forgets to sanitise does not compile. Identities that are matched or opened
  ## stay `string` and byte-exact.

func printable*(s: string): Printable = Printable(sanitize(s))

func printables*(ss: openArray[string]): seq[Printable] =
  result = @[]
  for s in ss: result.add printable(s)

template lit*(s: static string): Printable =
  ## Constant text, checked at compile time to be printable already.
  static:
    doAssert sanitize(s) == s, "lit: the text is not printable"
  Printable(s)

func `$`*(p: Printable): string {.borrow.}
func len*(p: Printable): int {.borrow.}
func `==`*(a, b: Printable): bool {.borrow.}
func `&`*(a, b: Printable): Printable {.borrow.}
func add*(a: var Printable; b: Printable) {.borrow.}

func join*(parts: openArray[Printable]; sep: Printable): Printable =
  result = Printable("")
  for i, p in parts:
    if i > 0: result.add sep
    result.add p
