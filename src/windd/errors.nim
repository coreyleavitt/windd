## The error value carried through the copy path. Nothing here raises.

import std/options

type
  IoOp* = enum opOpen, opRead, opWrite, opSetEof, opFlush, opAlloc
  Role* = enum rSrc, rDst

  ErrorKind* = enum
    ekIo              ## an operation failed; op, code and msg say how
    ekTargetChanged   ## the target was not the object the probe saw: a refusal, not an I/O failure
    ekTargetRefused   ## the target is something windd refuses to write (a dangling link): msg says what; nothing was written
    ekStopped         ## the stop request aborted `op`: an interrupt, not a failure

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
    ecInternal  ## 6: a Defect, or a CatchableError that escaped the shell (5 is RFC-0004's)

proc exitCode*(c: ExitClass): int =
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

proc internalErrorMessage*(msg: string; phase: Phase): string =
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

proc stoppedAt*(role: Role; endpoint = ""): WinddError =
  ## An open-phase call (a probe, an open, a device query) the stop request
  ## aborted, built by the code that observed the abort (it knows: it
  ## cancelled the call, or the call came back cancelled while the stop was
  ## set). Nothing infers it later. Only the pre-copy region has blocking
  ## calls a stop cancels; the copy's own stop is `Outcome.stopped`, and a
  ## write is never cancelled.
  WinddError(kind: ekStopped, op: opOpen, role: role, endpoint: endpoint)

proc failureClass*(e: WinddError): ExitClass =
  ## The class of an error value, a function of the value alone. A stop is an
  ## interrupt; a target that changed under the open, or one windd refuses, is a
  ## refusal (nothing was written); an error before the first byte moved (an open, or the transfer
  ## buffers) is a set-up failure; any other is an I/O failure mid-copy.
  if e.kind == ekStopped: ecStopped
  elif e.kind in {ekTargetChanged, ekTargetRefused}: ecUsage
  elif e.op in {opOpen, opAlloc}: ecOpen
  else: ecCopy

proc copyClass*(copyErr, flushErr: Option[WinddError]; earlyEnd: bool): ExitClass =
  ## The class of a finished copy, each error classified once: the copy's
  ## error; else the final flush's (a failed flush is 3 and beats an interrupt);
  ## else 4 if the engine ended early; else 0.
  if copyErr.isSome: failureClass(copyErr.get)
  elif flushErr.isSome: failureClass(flushErr.get)
  elif earlyEnd: ecStopped
  else: ecOk

const interruptedWhileOpening* = "interrupted while opening"
  ## What a call the stop aborted says (`stoppedAt`: always an open-phase call).

const elevationHint* = "run from an elevated prompt"

proc badArgumentMsg*(position: int): string =
  ## A command-line argument that is not valid UTF-16 (usage error, exit 1).
  "argument " & $position & " is not valid Unicode (unpaired surrogate)"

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
  if e.kind == ekStopped: return interruptedWhileOpening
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
