## The error value carried through the copy path. Nothing here raises.

type
  IoOp* = enum opOpen, opRead, opWrite, opSetEof, opFlush, opList
  Role* = enum rSrc, rDst

  WinddError* = object
    op*: IoOp
    role*: Role
    endpoint*: string   # the spelling the user gave; the CLI fills it when empty
    offset*: int64
    code*: uint32   # Win32 error code; 0 for windd's own conditions
    msg*: string    # the reason: FormatMessageW text, tidied, or windd's own words

type
  Refusal* = object
    ## A pure layer's "no": the message is the whole explanation.
    msg*: string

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
  ## offset where one applies, then the reason and the Win32 code.
  if e.op == opList:
    # Listing has no source or target: the message is the whole account.
    result = "listing disks: " & e.msg
    if e.code != 0:
      result.add " (error " & $e.code & ")"
    return
  let opName = case e.op
    of opOpen: "opening"
    of opRead: "reading"
    of opWrite: "writing"
    of opSetEof: "setting the end of"
    of opFlush: "flushing"
    of opList: "listing"
  let roleName = if e.role == rSrc: "source" else: "target"
  result = opName & " " & roleName
  if e.endpoint.len > 0:
    result.add " " & e.endpoint
  if e.op in {opRead, opWrite, opSetEof}:
    result.add " at offset " & $e.offset
  if e.msg.len > 0:
    result.add ": " & e.msg
  if e.code != 0:
    result.add (if e.msg.len > 0: " " else: ": ") & "(error " & $e.code & ")"
