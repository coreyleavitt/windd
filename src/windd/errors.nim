## The error value carried through the copy path. Nothing here raises.

include "warnings.inc"
include "strict.inc"

import std/[options, strutils]
import role, wincodes
export role, wincodes

{.push raises: [], tags: [], noSideEffect.}

type
  IoOp* = enum opOpen, opRead, opWrite, opSetEof, opTruncate, opFlush, opAlloc,
           opLock, opDismount

const
  setupOps* = {opOpen, opAlloc, opTruncate, opLock, opDismount}  ## before the first byte moves: exit 2, not 3
  offsetOps* = {opRead, opWrite, opSetEof, opTruncate}  ## the operations that happen at an offset

type
  Origin* = enum
    oOwn    ## windd's own words, with no OS code
    oWin32   ## a Win32 error code
    oNt      ## an NTSTATUS, which the text already states

  Cause* = object
    ## Why an operation failed. `text` is the reason in every arm: FormatMessageW
    ## text, tidied, resolved once where the code was read; or windd's own words.
    text*: string
    case origin*: Origin
    of oOwn: discard
    of oWin32: code*: Win32Code
    of oNt: status*: NtStatus

  WinddError* = object
    op*: IoOp
    role*: Role
    endpoint*: string   # the spelling the user gave; the CLI fills it when empty
    at*: int64      # the offset of a transfer, or of setting the end
    context*: string  # the caller's words over the cause: what was being done
    cause*: Cause
    hint*: string   # advice appended after the code; empty for most errors
    createRefused*: bool  ## the OS's refusal of the open's own CreateFile call, stamped where it is produced (`deviceOpenFailure`); the write-open's policy hints key on it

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

type
  EndingKind* = enum
    ekEnded     ## the plan ran to its end
    ekStopped   ## the stop flag ended the copy early
    ekFailed    ## a step failed; a stop seen before the failure is not reported

  Ending* = object
    ## How a copy ended, as one fact: an error and a stop cannot both be set.
    ## The final flush is not part of it: it runs in the CLI after `copy`
    ## returns, so the engine cannot know it.
    case kind*: EndingKind
    of ekEnded, ekStopped: discard
    of ekFailed: error*: WinddError

func stoppedEnd*(): Ending = Ending(kind: ekStopped)

func failedEnd*(e: WinddError): Ending = Ending(kind: ekFailed, error: e)

func ownCause*(text: string): Cause =
  Cause(origin: oOwn, text: text)

const replyTruncatedMsg* = "the reply was truncated"

func truncatedReply*(): Cause =
  ## A device answered a fixed-size question with fewer bytes than the structure.
  ownCause(replyTruncatedMsg)

func win32Cause*(code: Win32Code; text = ""): Cause =
  ## A code, with windd's own words or none. `win32error.systemCause` is the one
  ## that resolves the system's text.
  Cause(origin: oWin32, code: code, text: text)

func ntCause*(what: string; status: NtStatus): Cause =
  ## A failed Nt call: its text is the whole reason, the status included.
  Cause(origin: oNt, status: status,
        text: what & " failed (NTSTATUS 0x" & toHex(uint32(status)) & ")")

func isWin32*(c: Cause; code: Win32Code): bool =
  ## This Win32 code, and no other origin.
  case c.origin
  of oWin32: c.code == code
  of oOwn, oNt: false

func withText*(c: Cause; text: string): Cause =
  ## The same origin and code or status, with other words over it.
  result = c
  result.text = text

func exitCode*(c: ExitClass): int =
  case c
  of ecOk: 0
  of ecUsage: 1
  of ecOpen: 2
  of ecCopy: 3
  of ecStopped: 4
  of ecInternal: 6

const allocRemedy* = "use a smaller bs=, --transfer-size= or --queue-depth="
  ## What to do about buffers that could not be allocated: the hint on that error
  ## (engine) and the line help gives the open exit class.

const fitRemedy* = "use a smaller bs= or --transfer-size="
  ## The hint when one slot at depth 1 does not fit the budget: a depth cannot
  ## help there, only a smaller window.

func allocFailure*(size: int; why: Cause; remedy = allocRemedy): WinddError =
  ## The window or stage could not be allocated: before any I/O, so an
  ## open-class failure (exit 2), with the way out in the hint. The code stays
  ## beside windd's words; the system's text is already in `why`. The engine
  ## makes it when the allocator refuses, and the shape's fit when one slot
  ## does not fit the budget (with `fitRemedy`: only the window can shrink).
  let words = $size & " bytes requested" &
              (if why.text.len > 0: ": " & why.text else: "")
  WinddError(op: opAlloc, cause: why.withText(words),
             hint: remedy)

# What help says of each exit code. A class without a line is a compile error, as
# one without an `exitCode` arm is; a continuation line is indented to the text column.
const exitDoc*: array[ExitClass, string] = [
  ecOk: "success",
  ecUsage: "usage error or refusal (a disk the guard refuses, a confirmation not\n" &
           "     given); nothing was written",
  ecOpen: "open, permission, sharing, excl or nocreat failure, a failed truncate\n" &
          "     before the copy, a volume that could not be locked or dismounted\n" &
          "     (one in use is retried, then its holders are named; see Device\n" &
          "     targets),\n" &
          "     an elevation the user declined or that could not start, or a run\n" &
          "     denied for want of administrator rights,\n" &
          "     or no memory for the transfer buffers (" & allocRemedy & ")",
  ecCopy: "I/O failure mid-copy; the target is exactly the confirmed prefix",
  ecStopped: "interrupted; the target is exactly the confirmed prefix",
  ecInternal: "internal error (a bug in windd); the target may be partial"]

type
  Phase* = enum
    ## How far a run got, for the one message that needs to know: the shell owns
    ## the value and runCli advances it, so an internal error claims only what
    ## had happened to the target.
    phNoCopy        ## not a copy, or not known to be one yet: nothing to say about a target
    phBeforeCopy    ## a copy, before its first transfer: an open may have created the target
    phDuringCopy    ## inside the engine
    phAfterCopy     ## the engine returned; the final flush and the summary are still ahead
    phAfterDeviceCopy ## a device write's engine returned; its flush, its partition-table update and its unlock are still ahead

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
  of phAfterDeviceCopy:
    "windd: internal error after the copy: " & msg &
      "; the copy loop had finished, but the flush, the partition-table update or " &
      "the unlock may not have run: replug the device (or detach and reattach it) " &
      "before using it"

func failureClass*(e: WinddError): ExitClass =
  ## The class of an error value, a function of the value alone. An error before
  ## the first byte moved (an open, the transfer buffers, or the truncate of
  ## the target ahead of the first transfer, `opTruncate`) is a set-up failure; any other is an I/O failure mid-copy. A refusal is not an
  ## error value, so it has no class here: see `setback.classOf`.
  if e.op in setupOps: ecOpen
  else: ecCopy

func copyClass*(ending: Ending; flushErr: Option[WinddError]): ExitClass =
  ## The class of a finished copy, each error classified once: the copy's
  ## error; else the final flush's (a failed flush is 3 and beats an interrupt);
  ## else 4 if the engine stopped; else 0. The CLI flushes whatever the copy's
  ## status, so a stop and a flush error can meet, and the answer is 3.
  case ending.kind
  of ekFailed: failureClass(ending.error)
  of ekStopped:
    if flushErr.isSome: failureClass(flushErr.get) else: ecStopped
  of ekEnded:
    if flushErr.isSome: failureClass(flushErr.get) else: ecOk

const interruptedWhileOpening* = "interrupted while opening"
  ## What a call the stop aborted says: only the pre-copy phase has calls a stop
  ## cancels, and the copy's own stop is `ekStopped`.

const elevationHint* = "run from an elevated prompt"

func badArgumentMsg*(position: int): string =
  ## A command-line argument that is not valid UTF-16 (usage error, exit 1).
  "argument " & $position & " is not valid Unicode (unpaired surrogate)"

func elevationHintApplies*(c: Cause; deviceEndpoint: bool): bool =
  ## Access denied opening a device endpoint, in either spelling:
  ## ERROR_ACCESS_DENIED from a Win32 call, STATUS_ACCESS_DENIED from an Nt one.
  ## Whether the token is elevated is the caller's question
  ## (`elevation.elevationHintFor` asks it only once this holds, so no token
  ## query is made on any other error).
  if not deviceEndpoint: return false
  case c.origin
  of oOwn: false
  of oWin32: c.code == errAccessDenied
  of oNt: c.status == STATUS_ACCESS_DENIED

const
  removableWritePolicyHint* =
    "a Group Policy may deny writes to removable media: Computer Configuration > " &
    "Administrative Templates > System > Removable Storage Access > " &
    "\"Removable Disks: Deny write access\""
  controlledFolderAccessHint* =
    "Controlled Folder Access in Windows Security may be blocking writes to the disk; " &
    "allow windd.exe through it, or turn it off for this run"
  writeProtectHint* =
    "the medium is write-protected; check its write-protect switch"

func writeFailureHint*(e: WinddError; deviceTarget, elevated, nothingWritten: bool
                      ): Option[string] =
  ## The advice for a device target's write that something other than the user's
  ## token refused. Three rows, each over the error and the facts:
  ## - the write-open refused with ERROR_ACCESS_DENIED while elevated: the
  ##   removable-storage write policy (not elevated is `elevationHint`'s);
  ## - the first write refused with ERROR_ACCESS_DENIED: Controlled Folder Access.
  ##   "First" means nothing confirmed yet (`nothingWritten`, the outcome's
  ##   confirmed prefix being empty), not offset 0, since seek= starts elsewhere;
  ##   a denial after bytes landed is not a policy that was in force at the start;
  ## - ERROR_WRITE_PROTECT on the target, opening or writing: the switch.
  ## Win32 origin only: an Nt status or windd's own words never match.
  if not deviceTarget or e.role != rDst: return none(string)
  if e.cause.isWin32(errWriteProtect) and e.op in {opOpen, opWrite}:
    return some(writeProtectHint)
  if e.cause.isWin32(errAccessDenied):
    if e.op == opOpen and elevated: return some(removableWritePolicyHint)
    if e.op == opWrite and nothingWritten: return some(controlledFolderAccessHint)
  none(string)

const sourceShorterMsg* = "source shorter than planned (changed during the copy?)"
const targetShorterMsg* = "target shorter than planned (changed during the copy?)"
const shortWriteMsg* = "short write"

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
    if uint32(c.code) != 0:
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
  ## A hint of one line follows the code after "; ". A hint of several lines
  ## (separated by "\n") puts its first line there; each further line is its own
  ## stderr line, indented two spaces, and the text ends with no newline.
  result = case e.op
    of opOpen: "opening"
    of opRead: "reading"
    of opWrite: "writing"
    of opSetEof: "setting the end of"
    of opTruncate: "truncating"
    of opFlush: "flushing"
    of opAlloc: "allocating the transfer buffers"
    of opLock: "locking"
    of opDismount: "dismounting"
  if e.op != opAlloc:
    result.add " " & roleNoun[e.role]
    if e.endpoint.len > 0:
      result.add " " & e.endpoint
  if e.op in offsetOps:
    result.add " at offset " & $e.at
  let stated = withCode(reason(e), e.cause)
  if stated.len > 0:
    result.add ": " & stated
  if e.hint.len > 0:
    let lines = e.hint.splitLines
    result.add "; " & lines[0]
    for i in 1 ..< lines.len:
      result.add "\n  " & lines[i]
