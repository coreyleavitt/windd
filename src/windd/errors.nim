## The error value carried through the copy path. Nothing here raises.

type
  IoOp* = enum opOpen, opRead, opWrite, opSetEof, opFlush, opList
  Role* = enum rSrc, rDst

  WinddError* = object
    op*: IoOp
    role*: Role
    offset*: int64
    code*: uint32   # Win32 error code; 0 for windd's own conditions
    msg*: string

type
  Refusal* = object
    ## A pure layer's "no": the message is the whole explanation.
    msg*: string

const targetChangedMsg* = "target changed while opening"
const sourceShorterMsg* = "source shorter than planned (changed during the copy?)"

proc `$`*(e: WinddError): string =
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
  if e.op != opOpen:
    result.add " at offset " & $e.offset
  result.add ": " & e.msg
  if e.code != 0:
    result.add " (error " & $e.code & ")"
