## The error value carried through the copy path. Nothing here raises.

include "warnings.inc"
include "strict.inc"

import std/[options, strutils]
import win32types

{.push raises: [], tags: [].}

type
  IoOp* = enum opOpen, opRead, opWrite, opSetEof, opFlush, opAlloc
  Role* = enum rSrc, rDst

  ErrorKind* = enum
    ekIo              ## an operation failed; op and cause say how
    ekTargetChanged   ## the target was not the object the probe saw: a refusal, not an I/O failure
    ekTargetRefused   ## the target is something windd refuses to write (a dangling link): the cause says what; nothing was written

  Origin* = enum
    oOwn     ## windd's own words, with no OS code
    oWin32   ## a Win32 error code
    oNt      ## an NTSTATUS, which the text already states

  Cause* = object
    ## Why an operation failed. `text` is the reason in every arm: FormatMessageW
    ## text, tidied, resolved once where the code was read; or windd's own words.
    text*: string
    case origin*: Origin
    of oOwn: discard
    of oWin32: code*: uint32
    of oNt: status*: int32

  WinddError* = object
    kind*: ErrorKind
    op*: IoOp
    role*: Role
    endpoint*: string   # the spelling the user gave; the CLI fills it when empty
    at*: int64      # the offset of a transfer, or of setting the end
    context*: string  # the caller's words over the cause: what was being done
    cause*: Cause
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
    ecInternal  ## 6: a Defect, or a CatchableError that escaped the shell (5 is RFC-0004's)

func ownCause*(text: string): Cause =
  Cause(origin: oOwn, text: text)

func win32Cause*(code: uint32; text = ""): Cause =
  ## A code, with windd's own words or none. `win32error.systemCause` is the one
  ## that resolves the system's text.
  Cause(origin: oWin32, code: code, text: text)

func ntCause*(what: string; status: int32): Cause =
  ## A failed Nt call: its text is the whole reason, the status included.
  Cause(origin: oNt, status: status,
        text: what & " failed (NTSTATUS 0x" & toHex(cast[uint32](status)) & ")")

func isWin32*(c: Cause; code: uint32): bool =
  ## This Win32 code, and no other origin.
  case c.origin
  of oWin32: c.code == code
  of oOwn, oNt: false

func exitCode*(c: ExitClass): int =
  case c
  of ecOk: 0
  of ecUsage: 1
  of ecOpen: 2
  of ecCopy: 3
  of ecStopped: 4
  of ecInternal: 6

type
  Phase* = enum
    ## How far a run got, for the one message that needs to know: the shell owns
    ## the value and runCli advances it, so an internal error claims only what
    ## had happened to the target.
    phNoCopy        ## not a copy, or not known to be one yet: nothing to say about a target
    phBeforeCopy    ## a copy, before its first transfer: an open may have created the target
    phDuringCopy    ## inside the engine
    phAfterCopy     ## the engine returned; the final flush and the summary are still ahead

func internalErrorMessage*(msg: string; phase: Phase): string =
  ## What exit 6 prints: the Defect's own text and what it means for the target.
  ## Never a stack: this is a tool's message, and the release build has none.
  case phase
  of phNoCopy:
    "windd: internal error: " & msg
  of phBeforeCopy:
    "windd: internal error before the copy started: " & msg &
      "; nothing was copied, but an empty target may have been created"
  of phDuringCopy:
    "windd: internal error during the copy: " & msg & "; the target may be partial"
  of phAfterCopy:
    "windd: internal error after the copy: " & msg &
      "; the copy loop had finished, the final flush or the summary did not"

func failureClass*(e: WinddError): ExitClass =
  ## The class of an error value, a function of the value alone. A target that
  ## changed under the open, or one windd refuses, is a refusal (nothing was
  ## written); an error before the first byte moved (an open, or the transfer
  ## buffers) is a set-up failure; any other is an I/O failure mid-copy.
  if e.kind in {ekTargetChanged, ekTargetRefused}: ecUsage
  elif e.op in {opOpen, opAlloc}: ecOpen
  else: ecCopy

func copyClass*(copyErr, flushErr: Option[WinddError]; earlyEnd: bool): ExitClass =
  ## The class of a finished copy, each error classified once: the copy's
  ## error; else the final flush's (a failed flush is 3 and beats an interrupt);
  ## else 4 if the engine ended early; else 0.
  if copyErr.isSome: failureClass(copyErr.get)
  elif flushErr.isSome: failureClass(flushErr.get)
  elif earlyEnd: ecStopped
  else: ecOk

const interruptedWhileOpening* = "interrupted while opening"
  ## What a call the stop aborted says: only the pre-copy phase has calls a stop
  ## cancels, and the copy's own stop is `Outcome.stopped`.

const elevationHint* = "run from an elevated prompt"

func badArgumentMsg*(position: int): string =
  ## A command-line argument that is not valid UTF-16 (usage error, exit 1).
  "argument " & $position & " is not valid Unicode (unpaired surrogate)"

func elevationHintApplies*(c: Cause; deviceEndpoint: bool): bool =
  ## Access denied opening a device endpoint, in either spelling:
  ## ERROR_ACCESS_DENIED from a Win32 call, STATUS_ACCESS_DENIED from an Nt one.
  ## Whether the token is elevated is the caller's question
  ## (`win32error.elevationHintFor` asks it only once this holds, so no token
  ## query is made on any other error).
  if not deviceEndpoint: return false
  case c.origin
  of oOwn: false
  of oWin32: c.code == ERROR_ACCESS_DENIED
  of oNt: c.status == STATUS_ACCESS_DENIED

const targetChangedMsg = "target changed while opening"
const sourceShorterMsg* = "source shorter than planned (changed during the copy?)"

func tidyMessage*(raw: string): string =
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

func withCode(reason: string; c: Cause): string =
  ## The reason and what the origin adds to it: the code of a Win32 failure. A
  ## failed call that left no code has none to state.
  result = reason
  case c.origin
  of oOwn, oNt: discard
  of oWin32:
    if c.code != 0:
      if result.len > 0: result.add " "
      result.add "(error " & $c.code & ")"

func `$`*(c: Cause): string =
  ## The reason and the code: "Access is denied (error 5)".
  withCode(c.text, c)

func stepFailed*(step: string; c: Cause): string =
  ## "step: text (error N)", the shape of a failure with no operation or role;
  ## with no system text, "step (error N)".
  step & (if c.text.len > 0: ": " elif ($c).len > 0: " " else: "") & $c

func reason*(e: WinddError): string =
  ## The caller's context over the cause's text, without the code.
  if e.context.len > 0 and e.cause.text.len > 0: e.context & ": " & e.cause.text
  elif e.context.len > 0: e.context
  else: e.cause.text

func `$`*(e: WinddError): string =
  ## The one rendering, called by the CLI: operation, role, endpoint, the
  ## offset where one applies, then the reason and the code. The transfer
  ## buffers belong to neither endpoint, so an allocation names none.
  if e.kind == ekTargetChanged:
    let why = reason(e)
    return targetChangedMsg & (if e.endpoint.len > 0: ": " & e.endpoint else: "") &
           (if why.len > 0: " (" & why & ")" else: "")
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
    result.add " at offset " & $e.at
  let stated = withCode(reason(e), e.cause)
  if stated.len > 0:
    result.add ": " & stated
  if e.hint.len > 0:
    result.add "; " & e.hint
