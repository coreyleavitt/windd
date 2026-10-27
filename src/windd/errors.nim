## The error value carried through the copy path. Nothing here raises.

import std/options

type
  IoOp* = enum opOpen, opRead, opWrite, opSetEof, opFlush, opAlloc
  Role* = enum rSrc, rDst

  ErrorKind* = enum
    ekIo              ## an operation failed; op, code and msg say how
    ekTargetChanged   ## the target was not the object the probe saw: a refusal, not an I/O failure

  WinddError* = object
    kind*: ErrorKind
    op*: IoOp
    role*: Role
    endpoint*: string   # the spelling the user gave; the CLI fills it when empty
    offset*: int64
    code*: uint32   # Win32 error code; 0 for windd's own conditions
    msg*: string    # the reason: FormatMessageW text, tidied, or windd's own words
    hint*: string   # advice appended after the code; empty for most errors

type
  Refusal* = object
    ## A pure layer's "no": the message is the whole explanation. `role` is
    ## set when the refusal is about one side, so the caller can append the
    ## spelling the user gave for it (the pure layers never see spellings).
    msg*: string
    role*: Option[Role]

type
  ExitClass* = enum
    ## The RFC exit table as a type: every way the process ends is one of
    ## these, and `exitCode` is the only place a number appears.
    ecOk        ## 0
    ecUsage     ## 1: usage error or refusal; nothing was written
    ecOpen      ## 2: a failure to set up, before any byte moves
    ecCopy      ## 3: I/O failure mid-copy, or a failed final flush
    ecStopped   ## 4: interrupted

proc exitCode*(c: ExitClass): int =
  case c
  of ecOk: 0
  of ecUsage: 1
  of ecOpen: 2
  of ecCopy: 3
  of ecStopped: 4

const errOperationAborted = 995'u32   # ERROR_OPERATION_ABORTED

proc abortedByStop*(e: WinddError; stopRequested: bool): bool =
  ## An operation the stop request itself aborted (CancelIoEx on a read,
  ## CancelSynchronousIo on an open, probe, ioctl, flush or set-end call):
  ## ERROR_OPERATION_ABORTED while the stop flag is set. With the flag clear
  ## the same code is an ordinary failure.
  stopRequested and e.kind == ekIo and e.code == errOperationAborted

proc failureClass*(e: WinddError; stopRequested = false): ExitClass =
  ## The class of an error value, and the one place an abort becomes an
  ## interrupt: an operation the stop request aborted is exit 4 wherever it
  ## happened. A target that changed under the open is a refusal (nothing was
  ## written); an error before the first byte moved (an open, or the transfer
  ## buffers) is a set-up failure; any other is an I/O failure mid-copy.
  if abortedByStop(e, stopRequested): ecStopped
  elif e.kind == ekTargetChanged: ecUsage
  elif e.op in {opOpen, opAlloc}: ecOpen
  else: ecCopy

proc copyClass*(error: Option[WinddError]; stopped, flushFailed: bool;
                stopRequested = false): ExitClass =
  ## The class of a finished copy: its error's class; else a failed final
  ## flush (3), which beats an interrupt (4); else 0. `stopRequested` is the
  ## stop flag as it stands now, so an abort during the copy's set-end is an
  ## interrupt; `stopped` is the engine's report that the copy ended early.
  if error.isSome: failureClass(error.get, stopRequested)
  elif flushFailed: ecCopy
  elif stopped: ecStopped
  else: ecOk

proc interruptedText*(e: WinddError): string =
  ## What an operation aborted by the stop request says: interrupted, and,
  ## where a write may have been in progress, that the target is incomplete.
  ## The first Ctrl+C aborts a blocked call but never a write in flight, so
  ## only a flush or a set-end can have been cut short.
  result = "interrupted"
  case e.op
  of opOpen: result.add " while opening"
  of opRead: result.add " while reading"
  of opWrite: result.add " while writing"
  of opSetEof: result.add " while setting the end of the target"
  of opFlush: result.add " while flushing"
  of opAlloc: discard
  if e.op in {opWrite, opSetEof, opFlush}:
    result.add "; the target may be incomplete or not fully flushed"

const elevationHint* = "run from an elevated prompt"

proc wantsElevationHint*(code: uint32; deviceEndpoint: bool;
                         elevated: proc (): bool): bool =
  ## ERROR_ACCESS_DENIED (5) opening a device endpoint under a token that is
  ## not elevated. `elevated` is asked only once the other two conditions hold,
  ## so no token query is made on any other error.
  code == 5'u32 and deviceEndpoint and not elevated()

const targetChangedMsg = "target changed while opening"
const sourceShorterMsg* = "source shorter than planned (changed during the copy?)"

proc tidyMessage*(raw: string): string =
  ## System message text as one line without the CRLF FormatMessage appends
  ## and without a final period, so "text (error N)" reads the same whichever
  ## message supplied the text. Interior text is left alone.
  result = raw
  while result.len > 0 and result[^1] in {'\r', '\n', ' ', '\t'}:
    result.setLen(result.len - 1)
  if result.len > 0 and result[^1] == '.':
    result.setLen(result.len - 1)
    while result.len > 0 and result[^1] in {' ', '\t'}:
      result.setLen(result.len - 1)

proc `$`*(e: WinddError): string =
  ## The one rendering, called by the CLI: operation, role, endpoint, the
  ## offset where one applies, then the reason and the Win32 code. The
  ## transfer buffers belong to neither endpoint, so an allocation names none.
  if e.kind == ekTargetChanged:
    return targetChangedMsg & (if e.endpoint.len > 0: ": " & e.endpoint else: "") &
           (if e.msg.len > 0: " (" & e.msg & ")" else: "")
  result = case e.op
    of opOpen: "opening"
    of opRead: "reading"
    of opWrite: "writing"
    of opSetEof: "setting the end of"
    of opFlush: "flushing"
    of opAlloc: "allocating the transfer buffers"
  if e.op != opAlloc:
    result.add (if e.role == rSrc: " source" else: " target")
    if e.endpoint.len > 0:
      result.add " " & e.endpoint
  if e.op in {opRead, opWrite, opSetEof}:
    result.add " at offset " & $e.offset
  if e.msg.len > 0:
    result.add ": " & e.msg
  if e.code != 0:
    result.add (if e.msg.len > 0: " " else: ": ") & "(error " & $e.code & ")"
  if e.hint.len > 0:
    result.add "; " & e.hint
