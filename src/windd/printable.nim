## `printable`: a string that came from the system (a process image, a handle's
## NT path, a mount point, a volume or interface name), made safe to print to
## the elevated console. Any user process chooses such names, and a control
## sequence or a bidi override in one would rewrite the line around it.
##
## The text is decoded as UTF-8. A rune that is a C0 control, DEL, a C1
## control, a line or paragraph separator or a format character (bidi marks and
## isolates, zero-width and joiner characters, the BOM, soft hyphen, tag
## characters and the other Cf runes) becomes one `?`. A byte that is not part
## of a valid sequence (overlong, surrogate, above U+10FFFF, truncated, stray)
## becomes one `?`. Everything else is kept. Pure.

include "warnings.inc"
include "strict.inc"

{.push raises: [], tags: [], noSideEffect.}

func hostile(c: int): bool =
  c < 0x20 or c in 0x7f .. 0x9f or c == 0xad or c in 0x600 .. 0x605 or c == 0x61c or
    c == 0x6dd or c == 0x70f or c == 0x8e2 or c == 0x115f or c == 0x1160 or c == 0x180e or
    c == 0x2800 or c == 0x3164 or c == 0xffa0 or c in 0x200b .. 0x200f or
    c in 0x2028 .. 0x202e or c in 0x2060 .. 0x206f or c == 0xfeff or c in 0xfff9 .. 0xfffb or
    c == 0x110bd or c == 0x110cd or c in 0x13430 .. 0x1343f or c in 0x1bca0 .. 0x1bca3 or
    c in 0x1d173 .. 0x1d17a or c == 0xe0001 or c in 0xe0020 .. 0xe007f

func printable*(s: string): string =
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
