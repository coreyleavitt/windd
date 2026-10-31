## UTF-8 <-> UTF-16 conversion for the Win32 wide-character entry points.

import std/options
import vendor/results
import errors, win32

proc toWide*(s: string): seq[uint16] =
  ## NUL-terminated.
  let n = multiByteToWideChar(CP_UTF8, 0, cstring(s), int32(s.len), nil, 0)
  result = newSeq[uint16](n + 1)
  if n > 0:
    discard multiByteToWideChar(CP_UTF8, 0, cstring(s), int32(s.len), addr result[0], n)

proc fromWide*(w: openArray[uint16]): string =
  if w.len == 0: return ""
  let n = wideCharToMultiByte(CP_UTF8, 0, unsafeAddr w[0], int32(w.len), nil, 0, nil, nil)
  result = newString(n)
  if n > 0:
    discard wideCharToMultiByte(CP_UTF8, 0, unsafeAddr w[0], int32(w.len),
                                addr result[0], n, nil, nil)

proc fromWideStrict*(w: openArray[uint16]): Option[string] =
  ## Like fromWide, but none for text that is not valid UTF-16 (an unpaired
  ## surrogate): fromWide would turn it into U+FFFD, a different name.
  if w.len == 0: return some("")
  let n = wideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, unsafeAddr w[0],
                              int32(w.len), nil, 0, nil, nil)
  if n <= 0: return none(string)
  var s = newString(n)
  if wideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, unsafeAddr w[0],
                         int32(w.len), addr s[0], n, nil, nil) <= 0:
    return none(string)
  some(s)

proc wideLen(p: ptr UncheckedArray[uint16]): int =
  while p[result] != 0: inc result

proc commandLineArgs*(): Result[seq[string], int] =
  ## The arguments after the program name, split by CommandLineToArgvW from
  ## the process's UTF-16 command line, so Unicode is exact and quoting
  ## follows the Windows backslash-quote rule. An argument that is not valid
  ## UTF-16 is an error carrying its 1-based position: it cannot be
  ## represented, and a lossy copy would name some other file.
  var argc: int32
  let argv = commandLineToArgvW(getCommandLineW(), addr argc)
  if argv == nil: return ok(newSeq[string]())
  var args: seq[string]
  var bad = 0
  for i in 1 ..< int(argc):
    let p = argv[i]
    let a = fromWideStrict(p.toOpenArray(0, wideLen(p) - 1))
    if a.isNone:
      bad = i
      break
    args.add a.get
  discard localFree(argv)
  if bad > 0: err(bad) else: ok(args)

proc fullPath*(path: string): tuple[ok: bool, path: string, code: DWORD] =
  ## GetFullPathNameW: a pure string function, no handle is opened.
  let w = toWide(path)
  let need = getFullPathNameW(addr w[0], 0, nil, nil)
  if need == 0:
    return (false, "", getLastError())
  var buf = newSeq[uint16](int(need) + 1)
  let n = getFullPathNameW(addr w[0], DWORD(buf.len), addr buf[0], nil)
  if n == 0 or int(n) >= buf.len:
    return (false, "", getLastError())
  (true, fromWide(buf.toOpenArray(0, int(n) - 1)), 0'u32)

const langNeutralDefault* = 0x0400'u32  # MAKELANGID(LANG_NEUTRAL, SUBLANG_DEFAULT)

proc messageFor*(code: DWORD): string =
  ## FormatMessageW (the wide API, converted to UTF-8) in the neutral
  ## language, tidied: no trailing CRLF, no final period. Empty when the
  ## system has no text for the code; the rendered error still carries
  ## "(error N)".
  var buf: array[2048, uint16]
  let n = formatMessageW(FORMAT_MESSAGE_FROM_SYSTEM or FORMAT_MESSAGE_IGNORE_INSERTS,
                         nil, code, langNeutralDefault, addr buf[0], DWORD(buf.len), nil)
  tidyMessage(fromWide(buf.toOpenArray(0, int(n) - 1)))
