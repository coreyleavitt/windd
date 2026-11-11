## The only writer of user-visible text. One Win32 write per message, so a
## message and the lines that belong with it reach a pipe together (two
## separate stderr.writeLine calls lost the second line in the container).
##
## A console gets UTF-16 through WriteConsoleW; anything else (a file, a
## pipe) gets the UTF-8 bytes through WriteFile.

include "warnings.inc"

import std/options
import vendor/results
import stop, wide, win32

{.push raises: [].}

type Stream* = enum sOut, sErr

const
  stdOutputHandle = 0xFFFFFFF5'u32    # STD_OUTPUT_HANDLE, (DWORD)-11
  stdErrorHandle = 0xFFFFFFF4'u32     # STD_ERROR_HANDLE, (DWORD)-12
  stdInputHandle = 0xFFFFFFF6'u32     # STD_INPUT_HANDLE, (DWORD)-10

proc writeAllBytes(h: StdHandle; p: pointer; len: int) =
  var done = 0
  while done < len:
    var n: DWORD
    let chunk = DWORD(min(len - done, 1 shl 20))
    if writeStdFile(h, cast[pointer](cast[int](p) + done), chunk, addr n, nil) == 0 or
       n == 0:
      return
    done += int(n)

const consoleChunk = 8192
  ## UTF-16 units per WriteConsoleW call: the console refuses a very large single
  ## write, and a call may write fewer than asked, so the loop below goes on from
  ## the count it is given.

proc writeAllConsole(h: StdHandle; w: openArray[uint16]; len: int) =
  ## The first `len` units of `w`, in as many calls as it takes, stopping at the
  ## first failure or zero-length write as `writeAllBytes` does. A chunk never
  ## ends between the halves of a surrogate pair.
  var done = 0
  while done < len:
    let chunk = chunkLen(w, done, len, consoleChunk)
    var n: DWORD
    if writeConsoleW(h, unsafeAddr w[done], DWORD(chunk), addr n, nil) == 0 or n == 0:
      return
    done = resumeAt(w, done, int(n))

proc emit*(s: Stream; text: string) =
  ## Writes text exactly as given, as one call.
  if text.len == 0: return
  let h = getStdHandle(if s == sOut: stdOutputHandle else: stdErrorHandle)
  if pointer(h) == nil or pointer(h) == invalidHandleValue: return
  var mode: DWORD
  if getConsoleMode(h, addr mode) != 0:
    let w = toWide(text)
    # The trailing NUL toWide appends is not written.
    writeAllConsole(h, w, w.len - 1)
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

const answerUnits = 512
  ## UTF-16 units one prompt read takes. A longer line cannot be the token, so
  ## what is left in the console's buffer is not read.

func answerLine*(w: openArray[uint16]): string =
  ## The text of one ReadConsoleW result: the units read, less the line end the
  ## console's line mode appends (CR LF, or a lone LF).
  var n = w.len
  if n > 0 and w[n - 1] == 10: dec n
  if n > 0 and w[n - 1] == 13: dec n
  if n == 0: "" else: fromWide(w.toOpenArray(0, n - 1))

proc readAnswer*(stop: StopSignal): Answer[Option[string]] =
  ## The line the user types at the confirmation prompt. None when stdin is not a
  ## console (a pipe or a file: GetConsoleMode fails), so nothing was asked and the
  ## caller decides what no answer means. Some(line) from ReadConsoleW, less its
  ## line end; a read of no units (Ctrl+Z) is some(""). A read that fails is the
  ## stop when one is set (a press cancels the read: Ctrl+C aborts it, and the
  ## handler's CancelSynchronousIo reaches the console driver), else some("").
  ## One blocking call: run it as the cancellable region of a `blocking` step.
  let h = getStdHandle(stdInputHandle)
  if pointer(h) == nil or pointer(h) == invalidHandleValue: return ok(none(string))
  var mode: DWORD
  if getConsoleMode(h, addr mode) == 0: return ok(none(string))
  var buf: array[answerUnits, uint16]
  var n: DWORD
  if readConsoleW(h, addr buf[0], DWORD(answerUnits), addr n, nil) == 0:
    if stop.stopped: return err(Stopped())
    return ok(some(""))
  if stop.stopped: return err(Stopped())
  ok(some(answerLine(buf.toOpenArray(0, min(int(n), answerUnits) - 1))))
