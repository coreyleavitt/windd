## The --help text (RFC-0001 "Operand grammar"). Pure. The accepted operands
## live in one table that renders the help, and carry a runnable example so a
## gate can prove that what the help lists is what the parser accepts.

include "warnings.inc"
include "strict.inc"

import std/[algorithm, strutils]
import errors, lockplan, operands, progress, refusal, trace

{.push raises: [], tags: [], noSideEffect.}

type Doc* = tuple[name, example, text: string]
  ## `name` as printed; `example` is one operand that must parse (empty for
  ## `if=` and `of=`, which every copy carries); `text` is the explanation.

func operandDocs(): seq[Doc] =
  ## One line per accepted spelling, in operand order and then the switches': an
  ## operand with its own line gives it, a flag operand gives a line for each
  ## spelling it accepts.
  result = @[]
  for op in Operand:
    let row = operandRows[op]
    if row.name.len > 0: result.add (row.name, row.example, row.text)
    else: result.add flagLines(op)
  for sw in Switch:
    let row = switchRows[sw]
    result.add (row.name, row.example, row.text)

const acceptedOperands* = operandDocs()

const acceptedCommands*: array[1, Doc] = [
  ("list", "list", "list disks and volumes with the disk:N / vol:X spelling to paste (no elevation needed)")]

const documentedEnv*: array[2, tuple[name, text: string]] = [
  (traceEnv & "=FILE", "append one key=value line per event to FILE"),
  (progressIntervalEnv & "=N", "status=progress interval in milliseconds (default " & $defaultProgressIntervalMs & ")")]

func render(d: Doc): string =
  "  " & alignLeft(d.name, 20) & " " & d.text & "\n"

func exitTable*(classes: openArray[ExitClass]): string =
  ## One line per class, the code beside its `exitDoc`, in code order whatever the
  ## order of `classes` or of the enum.
  var order = @classes
  order.sort(func (a, b: ExitClass): int = cmp(exitCode(a), exitCode(b)))
  result = ""
  for c in order:
    result.add "  " & $exitCode(c) & "  " & exitDoc[c] & "\n"

const notSupportedText* = "Not supported (refused with exit 1): conv=noerror, conv=sync (planned:\n" &
  "  " & $rfc0005 & "); conv=sparse (" & $rfc0006 & "); conv=ascii, ebcdic, ibm, block, unblock,\n" &
  "  lcase, ucase, swab and oflag=append (out of scope). Pipes and character\n" &
  "  devices are planned for " & $featureInfo[fPipe].rfc & ".\n"
  ## Hand-wrapped and grouped (`conv=ascii, ebcdic, ...`), so no row renders it;
  ## t_operands holds it to the refused rows of the flag tables, in both directions, and to a
  ## line for every Feature; t_golden pins the rendered help.

const deviceTargetText* = """
Device targets: the disk is probed with no access and refused
  unless it is cleared: never the disk hosting the system, boot, pagefile,
  dump or booted-VHD volume; a fixed disk only with --allow-fixed; never a
  Storage Spaces or dynamic disk; never one the source, the trace file, the
  current directory or windd.exe itself lives on. Then windd shows the disk as
  `list` does and asks for the token printed (--yes skips the question and
  prints the block to stderr; status=none silences it). For a disk target
  every volume on the disk is locked and dismounted for the whole write and
  the partition table is re-read after the flush. A volume target (vol:X) is
  judged by the disk it is on, the same way; only that volume is locked and
  dismounted, on the handle that writes it, and the table is left alone.
  conv=excl is refused; conv=nocreat, conv=notrunc and oflag=direct have no
  effect.
  A volume in use is tried """ & $maxAttempts & """ times over about """ &
  $(backoffTotalMs div 1000) & """ s; if it stays in use the
  exit is 2 and the message names the processes that hold it. Once locked,
  windd says `locked and dismounted E:, F: on disk N` on stderr (not with
  status=none). If the table cannot be re-read after a good flush, exit 0
  with a warning: the data is written; unplug and replug the disk.

GUARD column of `list` (the word is also the refusal's):
  system, boot, pagefile, dump, host   the disk hosts that volume (host: the
                      volume holding the booted VHD); always refused
  unread              a fact that decides the disk could not be read; refused
  pool, spanned       a Storage Spaces or dynamic disk; a volume with extents
                      on another disk; refused
  read-only, offline  refused until the disk is writable and online
  fixed               not removable, USB or SD: needs --allow-fixed
  ok                  may be written
"""
  ## The device-target paragraph; t_golden pins it with the rest of the help.

func buildHelp(): string =
  var every = newSeq[ExitClass]()
  for c in ExitClass: every.add c
  result = usageSynopsis & "\n\nOperands:\n"
  for d in acceptedOperands: result.add render(d)
  result.add "\nCommands:\n"
  for d in acceptedCommands: result.add render(d)
  result.add """

Sizes (N): plain bytes, or with the GNU suffixes c (1) w (2) b (512),
  K or KiB (1024), kB (1000), M MiB, MB, G GiB, GB, T and so on, and products
  such as 2x512. A skip, seek or count that carries a B suffix counts bytes.

Endpoints:
  PATH                a file; `nul` is the null device
  disk:N              \\.\PhysicalDriveN, a source or a target (see Device targets)
  vol:X, vol:X:       \\.\X:, a source or a target
  vol:{GUID}          \\?\Volume{GUID}, a source or a target
  \\.\PhysicalDriveN, \\.\X:, \\?\Volume{GUID}   also accepted
  A bare `X:` is refused (a drive-relative path); use vol:X.
"""
  result.add "  `-` (standard streams) is not supported yet (planned: " & $featureInfo[fStdin].rfc & ").\n"
  result.add "\n" & notSupportedText
  result.add """

The target is truncated to seek*obs unless conv=notrunc. A source and target
that are the same file are refused unless conv=notrunc, and then only when
the ranges overlap with the target ahead of the source. A file and one of its
alternate data streams (f and f:s) are different files.

"""
  result.add deviceTargetText
  result.add """

Exit codes:
"""
  result.add exitTable(every)
  result.add "\nEnvironment:\n"
  for e in documentedEnv:
    result.add "  " & alignLeft(e.name, 27) & " " & e.text & "\n"
  result.add "\n"
  result.add """
Notes:
  Imaging a mounted volume gives a crash-consistent-at-best snapshot.
  Ctrl+C and Ctrl+Break stop the copy cleanly (exit 4). A second press while
  it is stopping terminates the process at once. A process with no console
  (a scheduled task, a service) receives no such events.
  A device run without administrator rights asks for them through the
  elevation prompt. With no console (`no console`) or no visible desktop
  (`no desktop`, as in a service) the prompt cannot be
  approved, so the run is denied with the command that works rather than
  raise a dialog nobody sees. A disconnected or locked session passes that
  check: the prompt then waits until the session returns, or until Ctrl+C
  ends the run. Through an elevation, a second Ctrl+C ends the elevated
  child at once and windd exits with the same status, as a direct run does.
  After an image Windows cannot mount is written to a disk, Explorer offers to
  format it; decline.
"""

const helpText* = buildHelp()
