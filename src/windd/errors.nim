## The error value carried through the copy path. Nothing here raises.

import std/options

type
  IoOp* = enum opOpen, opRead, opWrite, opSetEof, opFlush, opAlloc
  Role* = enum rSrc, rDst

  WinddError* = object
    op*: IoOp
    role*: Role
    endpoint*: string   # the spelling the user gave; the CLI fills it when empty
    offset*: int64
    code*: uint32   # Win32 error code; 0 for windd's own conditions
    msg*: string    # the reason: FormatMessageW text, tidied, or windd's own words
    hint*: string   # advice appended after the code; empty for most errors

type
  Refusal* = object
    ## A pure layer's "no": the message is the whole explanation.
    msg*: string

proc exitCode*(error: Option[WinddError]; stopped, flushFailed: bool): int =
  ## The process exit code of a copy. An error before the first byte moved (an
  ## open refused, or the transfer buffers not allocatable) is 2, the table's
  ## open-class failure; any other copy error, or a failed final flush, is 3,
  ## which beats an interrupt (4); otherwise 0.
  if error.isSome and error.get.op in {opOpen, opAlloc}: 2
  elif error.isSome or flushFailed: 3
  elif stopped: 4
  else: 0

const elevationHint* = "run from an elevated prompt"

proc wantsElevationHint*(code: uint32; deviceEndpoint: bool;
                         elevated: proc (): bool): bool =
  ## ERROR_ACCESS_DENIED (5) opening a device endpoint under a token that is
  ## not elevated. `elevated` is asked only once the other two conditions hold,
  ## so no token query is made on any other error.
  code == 5'u32 and deviceEndpoint and not elevated()

const targetChangedMsg* = "target changed while opening"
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
