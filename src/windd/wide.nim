## UTF-8 <-> UTF-16 conversion for the Win32 wide-character entry points.

include "warnings.inc"

import std/[options, strutils]
import vendor/results
import errors, refusal, spelling, win32

{.push raises: [].}

# As in win32.nim: reaching this module is reaching Win32.
when defined(winddPure):
  {.error: "impure import in a pure module".}

proc toWide*(s: string): seq[uint16] =
  ## NUL-terminated.
  let n = multiByteToWideChar(CP_UTF8, 0, cstring(s), int32(s.len), nil, 0)
  result = newSeq[uint16](n + 1)
  if n > 0:
    discard multiByteToWideChar(CP_UTF8, 0, cstring(s), int32(s.len), addr result[0], n)

func isHighSurrogate(u: uint16): bool = u in 0xD800'u16 .. 0xDBFF'u16
func isLowSurrogate(u: uint16): bool = u in 0xDC00'u16 .. 0xDFFF'u16

func chunkLen*(w: openArray[uint16]; at, len, maxChunk: int): int =
  ## The units of the next console write from `at` in the first `len` of `w`: at most
  ## `maxChunk`, and never ending between the halves of a surrogate pair.
  result = min(len - at, maxChunk)
  if result > 1 and isHighSurrogate(w[at + result - 1]): dec result

func resumeAt*(w: openArray[uint16]; at, wrote: int): int =
  ## Where the write after a partial one starts: `wrote` units from `at` were taken, and
  ## when that ended between a high and a low surrogate the next write starts at the
  ## high half, so the low half is never the first unit of a call (a write of one unit
  ## goes on: backing up would never advance).
  result = at + wrote
  if wrote > 1 and result < w.len and isLowSurrogate(w[result]) and
     isHighSurrogate(w[result - 1]):
    dec result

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

type
  ArgvPtr* = ptr UncheckedArray[ptr UncheckedArray[uint16]]
  ArgsFailureKind* = enum
    afBadArgument     ## an argument is not valid UTF-16: `position` names it
    afNoCommandLine   ## CommandLineToArgvW failed: `code` is its GetLastError
  ArgsFailure* = object
    kind*: ArgsFailureKind
    position*: int        ## 1-based; afBadArgument only
    code*: Win32Code      ## afNoCommandLine only

proc argsFromArgv*(argv: ArgvPtr; argc: int; code: Win32Code): Result[seq[string], ArgsFailure] =
  ## The arguments after the program name in a CommandLineToArgvW result. A nil
  ## `argv` is that call failing (`code` is its error), never an empty command
  ## line: the program name is always there. An argument that is not valid
  ## UTF-16 is an error carrying its 1-based position.
  if argv == nil:
    return err(ArgsFailure(kind: afNoCommandLine, code: code))
  var args: seq[string]
  var bad = 0
  for i in 1 ..< argc:
    let p = argv[i]
    let a = fromWideStrict(p.toOpenArray(0, wideLen(p) - 1))
    if a.isNone:
      bad = i
      break
    args.add a.get
  discard localFree(argv)
  if bad > 0: err(ArgsFailure(kind: afBadArgument, position: bad)) else: ok(args)

proc argsFromWide(cmd: pointer): Result[seq[string], ArgsFailure] =
  var argc: int32
  let argv = commandLineToArgvW(cmd, addr argc)
  let code = if argv == nil: Win32Code(getLastErrorRaw()) else: Win32Code(0)
  argsFromArgv(argv, int(argc), code)

proc commandLineArgs*(): Result[seq[string], ArgsFailure] =
  ## The arguments after the program name, split by CommandLineToArgvW from
  ## the process's UTF-16 command line, so Unicode is exact and quoting
  ## follows the Windows backslash-quote rule. An argument that is not valid
  ## UTF-16 cannot be represented, and a lossy copy would name some other file.
  argsFromWide(getCommandLineW())

proc argsFromLine*(line: string): Result[seq[string], ArgsFailure] =
  ## The arguments after the program token of a given command line, split by
  ## CommandLineToArgvW as commandLineArgs does for the process's own.
  let w = toWide(line)
  argsFromWide(unsafeAddr w[0])

proc commandLineText*(): string =
  ## The process's raw UTF-16 command line as it was typed, program token
  ## included, converted to UTF-8 and not split.
  let line = getCommandLineW()
  if line == nil: return ""
  var n = 0
  while line[n] != 0: inc n
  fromWide(line.toOpenArray(0, n - 1))

const langNeutralDefault* =0x0400'u32  # MAKELANGID(LANG_NEUTRAL, SUBLANG_DEFAULT)

proc messageFor*(code: Win32Code): string =
  ## FormatMessageW (the wide API, converted to UTF-8) in the neutral
  ## language, tidied: no trailing CRLF, no final period. Empty when the
  ## system has no text for the code; the rendered error still carries
  ## "(error N)".
  var buf: array[2048, uint16]
  let n = formatMessageW(FORMAT_MESSAGE_FROM_SYSTEM or FORMAT_MESSAGE_IGNORE_INSERTS,
                         nil, DWORD(code), langNeutralDefault, addr buf[0], DWORD(buf.len), nil)
  tidyMessage(fromWide(buf.toOpenArray(0, int(n) - 1)))

proc systemCause*(code: Win32Code): Cause =
  ## A Win32 code with the system's text, resolved here and read from the Cause
  ## from then on.
  win32Cause(code, messageFor(code))

proc fullPath*(path: string): Result[string, Cause] =
  ## GetFullPathNameW: a pure string function, no handle is opened. The error
  ## is the Cause, read where the call failed.
  let w = toWide(path)
  let need = getFullPathNameW(addr w[0], 0, nil, nil)
  if need == 0:
    return err(systemCause(Win32Code(getLastErrorRaw())))
  var buf = newSeq[uint16](int(need) + 1)
  let n = getFullPathNameW(addr w[0], DWORD(buf.len), addr buf[0], nil)
  if n == 0 or int(n) >= buf.len:
    return err(systemCause(Win32Code(getLastErrorRaw())))
  ok(fromWide(buf.toOpenArray(0, int(n) - 1)))

proc resolve*(spec: EndpointSpec): Result[OpenSpec, Why] =
  ## The path to open. Only an esPath operand calls GetFullPathNameW: a
  ## device spelling needs no path call, and a malformed one was already
  ## refused by `classify`.
  if spec.kind != esPath: return ok(qualify(spec))
  let spelling = spec.spelling
  # GetFullPathNameW maps nul, NUL and C:\nul (and, on OS builds before
  # Windows 11, nul.txt) to \\.\nul, and leaves \\.\ and \\?\ paths alone. The
  # null-device rule is whatever the OS in use maps (RFC: "any form
  # GetFullPathNameW maps to \\.\nul").
  var full = fullPath(spelling)
  # A legacy device name (com1, con, lpt1, prn, aux), bare or after a
  # directory on the OS builds that map those too, comes back from
  # GetFullPathNameW as \\.\NAME, the device. The RFC makes it an ordinary
  # file: the name is rebuilt from its directory part and its leaf. nul stays
  # the null device, and a spelling that itself says \\.\ or // is taken as
  # typed.
  if full.isOk and spelling.len > 0 and not spelling.startsWith("\\\\") and
     not spelling.startsWith("//") and
     full.get.startsWith("\\\\.\\") and full.get.toLowerAscii != "\\\\.\\nul":
    let (dir, leaf) = splitLeaf(spelling)
    let d = fullPath(dir)
    if d.isErr:
      full = d
    else:
      let sep = if d.get.endsWith("\\") or d.get.endsWith("/"): "" else: "\\"
      full = Result[string, Cause].ok(d.get & sep & leaf)
  if full.isErr:
    return err(Why(kind: wInvalidPath, cause: full.error))
  ok(qualify(spec, full.get))

proc resolveOperand*(spelling: string; role: Role): Result[OpenSpec, Refusal] =
  ## classify, then resolve: the one call for a caller that wants the path. A
  ## refusal is about the side `role` names, whose spelling `render` supplies.
  ## `classify` and `resolve` produce only kinds that name an operand (bad disk,
  ## bad volume, drive-relative, invalid path, a feature), the kinds `aboutSide`
  ## accepts.
  let spec = classify(spelling)
  if spec.isErr: return err(aboutSide(spec.error, role))
  let open = resolve(spec.get)
  if open.isErr: return err(aboutSide(open.error, role))
  ok(open.get)
