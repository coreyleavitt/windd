## What to tell a user whose unelevated run needs administrator rights: the
## state of sudo for Windows, the advice lines it gives, the words of a denial
## and of a failed launch, and the two errors that carry them. Pure: the
## registry reads and the exe's presence are the host's, passed in as values.
## The carriers return the `WinddError` (op opOpen, so exit 2); cli wraps it
## into a Setback, because setback imports stop, which imports win32.

include "warnings.inc"
include "strict.inc"

import std/strutils
import errors, role, uac

{.push raises: [], tags: [], noSideEffect.}

type
  SudoState* = enum
    ssAbsent        ## no sudo.exe
    ssDisabled      ## installed, mode 0 or no setting
    ssPolicyOff     ## the Policies value is 0, or unreadable
    ssNewWindow     ## mode 1
    ssInputClosed   ## mode 2
    ssInline        ## mode 3
  RegKind* = enum rkAbsent, rkValue, rkFailed
  RegRead* = object
    ## One registry value as read: not there, a DWORD, or any other failure.
    case kind*: RegKind
    of rkAbsent, rkFailed: discard
    of rkValue: v*: uint32

const rrAbsent* = RegRead(kind: rkAbsent)
const rrFailed* = RegRead(kind: rkFailed)
func rrValue*(v: uint32): RegRead = RegRead(kind: rkValue, v: v)

const
  maxMode = 3'u32
  sudoUnavailable = "run windd from an elevated prompt"
  enableOnce = "from an elevated prompt run \"sudo config --enable normal\" once"
  sudoInFront = "run the same command with `sudo` in front"
  needsAdmin = "needs administrator rights"

func sudoStateOf*(exePresent: bool; policy, setting: RegRead): SudoState =
  ## microsoft/sudo `get_allowed_mode`: the mode is the minimum of the setting
  ## and the policy, each clamped to 3. A policy of 0, or one that cannot be
  ## read for a reason other than absence, is disabled by policy; an absent
  ## policy is 3; an absent or unreadable setting is disabled.
  if not exePresent: return ssAbsent
  var cap = maxMode
  case policy.kind
  of rkAbsent: discard
  of rkFailed: return ssPolicyOff
  of rkValue: cap = min(policy.v, maxMode)
  if cap == 0: return ssPolicyOff
  var chosen = 0'u32
  case setting.kind
  of rkAbsent, rkFailed: discard
  of rkValue: chosen = min(setting.v, maxMode)
  case min(chosen, cap)
  of 0: ssDisabled
  of 1: ssNewWindow
  of 2: ssInputClosed
  else: ssInline

func pasteable(invocation: string): bool =
  ## The allowlist: letters, digits, `- _ . : \ / = +` and space. A quote or any
  ## shell metacharacter is off it, so no quoting function is needed.
  if invocation.len == 0: return false
  for c in invocation:
    if c notin {'a'..'z', 'A'..'Z', '0'..'9', '-', '_', '.', ':', '\\', '/',
                '=', '+', ' '}:
      return false
  true

func sudoAdvice*(s: SudoState; invocation: string): seq[string] =
  ## The lines to print, computed once per run by the caller. The command is
  ## printed only when the invocation is pasteable as it stands.
  let ok = pasteable(invocation)
  case s
  of ssInline:
    if ok: @["run: sudo " & invocation] else: @[sudoInFront]
  of ssNewWindow, ssInputClosed:
    let tail = if ok: "\"sudo " & invocation & "\"" else: sudoInFront
    @["sudo for Windows is on, but its mode cannot take the confirmation",
      enableOnce & ", then " & tail & ", or pass --yes"]
  of ssDisabled:
    @["sudo for Windows is installed but off", enableOnce]
  of ssPolicyOff:
    @["sudo for Windows is disabled by policy; " & sudoUnavailable]
  of ssAbsent:
    @[sudoUnavailable]

func denialWords*(why: Denied): string =
  case why
  of dnySwitch: "elevation is turned off for this run"
  of dnyNoConsole: "this session has no console to approve the prompt at"
  of dnyNoDesktop:
    "this session has no visible desktop to show the approval prompt on"
  of dnyRelaunched: "the elevated run did not receive administrator rights"

func launchFailureWords*(code: uint32; policyRefused = false): string =
  ## `policyRefused` is meaningful for 1223 only: the launch was cancelled with no
  ## prompt shown, because policy auto-denies a standard user's requests.
  case code
  of 1223:
    if policyRefused:
      "the elevation was refused by policy without a prompt " &
        "(ConsentPromptBehaviorUser=0 denies a standard user's elevation requests)"
    else: "the elevation prompt was declined"
  of 1260: "a software restriction or AppLocker policy blocked the elevation"
  of 225: "an antivirus program blocked the file"
  of 8235:
    "the policy that elevates only signed and validated executables blocked " &
    "it; windd.exe is unsigned"
  else: "the elevation could not start (error " & $code & ")"

func hintOf(lines: openArray[string]): string =
  lines.join("\n")

func deniedError*(about: Role; why: Denied; advice: seq[string]): WinddError =
  ## The run needs administrator rights and may not ask for them: the reason,
  ## then the advice lines, as the hint. The endpoint is the CLI's to fill.
  WinddError(op: opOpen, role: about, cause: ownCause(needsAdmin),
             hint: hintOf(@[denialWords(why)] & advice))

func launchError*(about: Role; code: uint32; advice: seq[string];
                  policyRefused = false): WinddError =
  ## The elevation was asked for and did not start. The four known codes keep
  ## their Win32 code beside the words; any other code is stated by the words
  ## themselves, so it is printed once.
  let words = launchFailureWords(code, policyRefused)
  let cause = case code
    of 1223, 1260, 225, 8235: win32Cause(Win32Code(code), words)
    else: ownCause(words)
  WinddError(op: opOpen, role: about, cause: cause, hint: hintOf(advice))
