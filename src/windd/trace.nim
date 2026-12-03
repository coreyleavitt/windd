## WINDD_TRACE: one key=value line per event. The keys and their order are a
## contract that tests parse (RFC-0001 Trace).
##
## `render` is pure. tracewriter.nim is the one place that writes: the CLI makes
## a `Tracer` per run and every event goes through it (faults.nim, a test seam,
## sends its `teFault` lines through the same `render`).

include "warnings.inc"
include "strict.inc"

import std/[options, strutils]
import devdesc, errors, openinfo, plan, probetypes, relaunchwire, shape, stopkind, sysfacts, uac
from win32types import DeviceNumber, CompletionMode, AwakeStep
export CompletionMode

{.push raises: [], tags: [], noSideEffect.}

func hex8(v: uint32): string = "0x" & toHex(BiggestInt(v), 8)

func traceValue*(v: string): string =
  ## A value as it is written after `key=`: bare, unless it holds whitespace or a
  ## double quote (an `endpoint=` spelling can), when it is wrapped in double
  ## quotes with each inner quote doubled. A backslash is never escaped, so a
  ## Windows path is as it always was.
  for c in v:
    if c in Whitespace or c == '"':
      result = "\""
      for d in v:
        if d == '"': result.add "\"\""
        else: result.add d
      result.add '"'
      return
  v

const traceEnv* = "WINDD_TRACE"  ## the environment variable that names the trace file

type
  ElevateLine* = enum
    elDenied         ## the verdict denied the run
    elLaunchDenied   ## the pre-launch check denied the launch
    elOutcome        ## the launch started nothing
    elStopped        ## a stop ended the parent before any child ran
    elRelaunched     ## the child's first line: it was started by a relaunch

  TraceEventKind* = enum teProbe, teOpen, teXfer, teDone, teFlush, teFault, teSystem,
                       teLock, teDismount, teVerify, teUpdate, teUnlock, teHolders, teDrained,
                       teAwake, teElevate, teStop

  Prep* = enum
    ## The xfer line's `prep=`: what the target needs before the loop writes it
    ## (RFC-0003 D-target-prep).
    prExtend = "extend"     ## a new file, or an existing one that grows
    prRewrite = "rewrite"   ## an existing file whose final length does not exceed its length
    prDevice = "device"     ## a disk or volume
    prNull = "null"         ## the null endpoint

  ExecMode* = enum
    ## The xfer line's `exec=`: how the loop runs (RFC-0003 D-completions).
    emPipeline = "pipeline"   ## copy on a session port (RFC-0003 s12)

  TraceEvent* = object
    ## One event of the trace, as data. Each arm has its own field names, so a
    ## read needs only the `case` on `kind`.
    case kind*: TraceEventKind
    of teProbe:
      probeRole*: Role
      probed*: Probed
    of teOpen:
      info*: OpenInfo
    of teXfer:
      size*: int
      rdepth*, wdepth*: int    ## the I/Os in flight per side; the default depth unless asked (RFC-0003 s20)
      asked*: Option[int]      ## `--queue-depth`, none when not given
      slots*: int
      exec*: ExecMode
      prep*: Prep
    of teDone:
      doneIn*, doneOut*: int64   ## the copy loop's bytesIn and bytesOut
      doneNs*: int64             ## the copy call's own nanoseconds
      srcMode*, dstMode*: CompletionMode
    of teFlush:
      flushRole*: Role
      flushNs*: int64            ## the flush call's own nanoseconds
    of teFault:
      fault*: string   ## the seam fault's name, e.g. `hang`
      state*: string   ## what it announces, e.g. `pending`
    of teSystem:
      facts*: SystemFacts
    of teLock:
      lockVol*: string    ## the volume GUID path
      lockDisk*: int      ## the disk number
      attempt*: int       ## 1-based, lockplan's nLock attempt
    of teDismount:
      dismountVol*: string
    of teVerify: discard
    of teUpdate:
      updateDisk*: int
    of teUnlock:
      unlockVol*: string
    of teHolders:
      ## RFC-0002 s14: the handle-table walk after the lock schedule was exhausted
      ## busy, once. `found` holders, `uninspectable` processes that refused to be
      ## opened, `stalled` handles abandoned mid-name, `visited` File handles the
      ## walk reached, `named` disk files among them and `outoftime` (1) when the
      ## walk's total budget ended it early. All zero when the table
      ## could not be read.
      holdersVol*: string   ## the volume GUID path that stayed busy
      found*: int
      uninspectable*: int
      stalled*: int
      visited*: int
      named*: int
      outOfTime*: bool
    of teDrained:
      ## RFC-0003 s18: an error that arrived after the copy's ending was decided
      ## (`Outcome.later`), one line each, after `done`.
      drainedErr*: WinddError
    of teAwake:
      ## RFC-0003 s26: the copy's power request, one line before `done`.
      awakeOk*: bool
      awakeStep*: AwakeStep    ## the failed step; meaningful when not awakeOk
      awakeCode*: uint32       ## its Win32 error code
    of teElevate:
      ## RFC-0009 B8: the elevation line. The parent writes `verdict=denied
      ## why=` (the verdict's reason, or the pre-launch check's) and, after a
      ## launch that started nothing, `outcome=declined|policy-refused|failed code=`.
      elevate*: ElevateLine
      deniedWhy*: Denied           ## elDenied
      launchWhy*: LaunchDenied     ## elLaunchDenied
      outcomeCode*: uint32         ## elOutcome: the launcher's Win32 code
      policyRefused*: bool         ## elOutcome: a 1223 that policy refused with no prompt
      parentPid*: uint32           ## elRelaunched: the parent's pid
      userMatch*: UserMatch        ## elRelaunched: the parent's account against this one's
    of teStop:
      ## RFC-0009 B4: the relaunched child's stop, and where it first came from
      ## (the main thread writes it once, when the run ends).
      stopVia*: StopVia

func whyWord(why: Denied): string =
  ## The `why=` of the elevate line; no `else`, so a new reason needs its word.
  case why
  of dnySwitch: "switch"
  of dnyNoConsole: "no-console"
  of dnyNoDesktop: "no-desktop"
  of dnyRelaunched: "relaunched"

func launchWhyWord(why: LaunchDenied): string =
  ## No `else`, so a new pre-launch reason needs its word.
  case why
  of ldTooLong: "too-long"
  of ldDriveRelative: "drive-relative"
  of ldSessionDrive: "session-drive"
  of ldCwdMismatch: "cwd-mismatch"
  of ldCwdTooLong: "cwd-too-long"

func opWord(op: IoOp): string =
  ## The words of an operation in a trace line; no `else`, so a new one needs its word.
  case op
  of opOpen: "open"
  of opRead: "read"
  of opWrite: "write"
  of opSetEof: "seteof"
  of opTruncate: "truncate"
  of opFlush: "flush"
  of opAlloc: "alloc"
  of opLock: "lock"
  of opDismount: "dismount"

func devnumWord(p: Probed): string =
  ## `devnum=` of a device probe: the disk the object is, or sits on; none when
  ## the query was not answered or the object is not a disk's (a CD-ROM).
  if p.deviceNumber.isSome and isDiskType(p.deviceNumber.get.deviceType):
    $p.deviceNumber.get.deviceNumber
  else: "none"

func pipelineXfer*(size: int; rdepth, wdepth, slots: int; prep: Prep;
                   asked = none(Depth)): TraceEvent =
  ## The xfer event of a copy run by the shell: the shape's depths and ring and,
  ## in `asked`, the --queue-depth the user gave (none when not given), so a
  ## reduction shows as asked above rdepth or wdepth; exec=pipeline.
  TraceEvent(kind: teXfer, size: size, rdepth: rdepth, wdepth: wdepth,
             asked: if asked.isSome: some(int(asked.get)) else: none(int),
             slots: slots, exec: emPipeline, prep: prep)

func prepFor*(kind: EndpointKind; eof: EofPolicy; created: bool; finalLen, curLen: int64): Prep =
  ## `prep=` of a target: null and device by kind; a file by what the copy does
  ## to it. A target the engine cuts at the first write (`eofTruncate`) is
  ## extended by every write, whatever it held; a kept one (`eofKeep`) is
  ## `rewrite` when the copy ends within its current length, else `extend`.
  case kind
  of ekNull: prNull
  of ekDisk, ekVolume, ekCdrom: prDevice
  of ekFile:
    if created or eof == eofTruncate or finalLen > curLen: prExtend else: prRewrite

func render*(ev: TraceEvent): string =
  ## The event's line. No `else`: a new arm without a line does not compile.
  case ev.kind
  of teProbe:
    # Always precedes the `open` line of the same role.
    "probe role=" & $ev.probeRole & " kind=" & $ev.probed.kind & " devtype=0x" &
      toHex(BiggestInt(ev.probed.deviceType), 2) &
      (if ev.probed.kind == obStorageDevice: " devnum=" & devnumWord(ev.probed) else: "")
  of teOpen:
    # `buffered` is 1 for a handle opened without FILE_FLAG_NO_BUFFERING (s19).
    # `id` names where the identity came from: fileid, index or none.
    # `place` (the source only) is where it lives: a volume device, disk:N, none
    # or unread; it comes before `bus`.
    # `bus` is the transport the device sits on; `unknown` until RFC-0003 s24.
    # It comes before `evidence`.
    # `evidence` (device endpoints only) names the signal that decided the
    # device kind; it is the last key, absent on file and nul lines.
    "open role=" & $ev.info.role & " endpoint=" & traceValue(ev.info.spelling) &
      " kind=" & $ev.info.kind & " unit=" & $int(ev.info.geo.unit) &
      " maxxfer=" & $ev.info.geo.maxTransfer &
      " mode=" & hex8(ev.info.mode) & " attrs=" & hex8(ev.info.attrs) &
      " buffered=" & (if ev.info.buffered: "1" else: "0") &
      " id=" & sourceName(ev.info.identity) &
      (if ev.info.role == rSrc: " place=" & $ev.info.place else: "") &
      " bus=unknown" &
      (if ev.info.evidence.isSome: " evidence=" & $ev.info.evidence.get else: "")
  of teXfer:
    "xfer size=" & $ev.size & " rdepth=" & $ev.rdepth & " wdepth=" & $ev.wdepth &
      " asked=" & (if ev.asked.isSome: $ev.asked.get else: "none") &
      " slots=" & $ev.slots & " exec=" & $ev.exec & " prep=" & $ev.prep
  of teDone:
    # The closing line: its first word is not `xfer`, which the host scripts count.
    "done bytesIn=" & $ev.doneIn & " bytesOut=" & $ev.doneOut & " ns=" & $ev.doneNs &
      " srcmode=" & $ev.srcMode & " dstmode=" & $ev.dstMode
  of teFlush: "flush role=" & $ev.flushRole & " ns=" & $ev.flushNs
  of teFault:
    # A seam's announcement, which a test waits on instead of sleeping.
    "fault " & ev.fault & " " & ev.state
  of teSystem:
    # RFC-0002 s1b: one line per `windd list`, each key a device, `none` or `unread`.
    "system " & factWords(ev.facts)
  of teLock:
    # RFC-0002 s7a: the lock sequence; the session (s8b) writes these.
    "lock vol=" & traceValue(ev.lockVol) & " disk=" & $ev.lockDisk &
      " attempt=" & $ev.attempt
  of teDismount: "dismount vol=" & traceValue(ev.dismountVol)
  of teVerify: "verify"
  of teUpdate: "update disk=" & $ev.updateDisk
  of teUnlock: "unlock vol=" & traceValue(ev.unlockVol)
  of teHolders:
    "holders vol=" & traceValue(ev.holdersVol) & " found=" & $ev.found &
      " uninspectable=" & $ev.uninspectable & " stalled=" & $ev.stalled &
      " visited=" & $ev.visited & " named=" & $ev.named &
      " outoftime=" & (if ev.outOfTime: "1" else: "0")
  of teAwake:
    # `awake ok`, or the first step that failed and its Win32 code (s26).
    if ev.awakeOk: "awake ok"
    else: "awake err=" & $ev.awakeCode & " step=" & $ev.awakeStep
  of teDrained:
    # After `done`: `at` is the offset of the failed transfer (0 where none applies).
    "drained op=" & opWord(ev.drainedErr.op) & " role=" & $ev.drainedErr.role &
      " at=" & $ev.drainedErr.at & " why=" & traceValue($ev.drainedErr.cause)
  of teElevate:
    case ev.elevate
    of elDenied: "elevate verdict=denied why=" & whyWord(ev.deniedWhy)
    of elLaunchDenied: "elevate verdict=denied why=" & launchWhyWord(ev.launchWhy)
    of elOutcome:
      "elevate outcome=" & (if ev.outcomeCode == 1223:
                                    (if ev.policyRefused: "policy-refused" else: "declined")
                                  else: "failed") &
        " code=" & $ev.outcomeCode
    of elStopped: "elevate outcome=stopped"
    of elRelaunched:
      "elevate via=relaunch parent=" & $ev.parentPid & " user=" &
        (case ev.userMatch
         of umSame: "same"
         of umOther: "other"
         of umUnknown: "unknown")
  of teStop:
    # `console` is a press that reached this process itself; the other two are
    # the parent's: its stop event, or its death. Never `none`: the line is
    # written only when a stop was raised, so a source is recorded.
    "stop via=" & (case ev.stopVia
                   of svNone: "none"
                   of svConsole: "console"
                   of svParentEvent: "parent-event"
                   of svParentDeath: "parent-death")
