## The only writer of user-visible text. One Win32 write per message, so a
## message and the lines that belong with it reach a pipe together (two
## separate stderr.writeLine calls lost the second line in the container).
##
## A console gets UTF-16 through WriteConsoleW; anything else (a file, a
## pipe) gets the UTF-8 bytes through WriteFile.

include "warnings.inc"

import wide, win32

{.push raises: [].}

type Stream* = enum sOut, sErr

const
  stdOutputHandle = 0xFFFFFFF5'u32    # STD_OUTPUT_HANDLE, (DWORD)-11
  stdErrorHandle = 0xFFFFFFF4'u32     # STD_ERROR_HANDLE, (DWORD)-12

proc writeAllBytes(h: StdHandle; p: pointer; len: int) =
  var done = 0
  while done < len:
    var n: DWORD
    let chunk = DWORD(min(len - done, 1 shl 20))
    if writeStdFile(h, cast[pointer](cast[int](p) + done), chunk, addr n, nil) == 0 or
       n == 0:
      return
    done += int(n)

proc emit*(s: Stream; text: string) =
  ## Writes text exactly as given, as one call.
  if text.len == 0: return
  let h = getStdHandle(if s == sOut: stdOutputHandle else: stdErrorHandle)
  if pointer(h) == nil or pointer(h) == invalidHandleValue: return
  var mode: DWORD
  if getConsoleMode(h, addr mode) != 0:
    let w = toWide(text)
    var n: DWORD
    # The trailing NUL toWide appends is not written.
    discard writeConsoleW(h, unsafeAddr w[0], DWORD(w.len - 1), addr n, nil)
  else:
    writeAllBytes(h, unsafeAddr text[0], text.len)

proc consoleWidth*(s: Stream): int =
  ## Columns of the console window behind the stream, or 0 when it is not a
  ## console (a file or a pipe).
  let h = getStdHandle(if s == sOut: stdOutputHandle else: stdErrorHandle)
  if pointer(h) == nil or pointer(h) == invalidHandleValue: return 0
  var mode: DWORD
  if getConsoleMode(h, addr mode) == 0: return 0
  var info: ConsoleScreenBufferInfo
  if getConsoleScreenBufferInfo(h, addr info) == 0: return 80
  max(int(info.windowRight) - int(info.windowLeft) + 1, 1)

proc consoleWidthOr*(s: Stream; fallback: int): int =
  ## The console's width, or `fallback` when the stream is a file or a pipe.
  let w = consoleWidth(s)
  if w > 0: w else: fallback

proc say*(s: Stream; text: string) =
  ## One line: text and a newline in a single write.
  emit(s, text & "\n")
