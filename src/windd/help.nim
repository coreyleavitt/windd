## The --help text (RFC-0001 "Operand grammar"). Pure. The accepted operands
## live in one table that renders the help, and carry a runnable example so a
## gate can prove that what the help lists is what the parser accepts.

include "warnings.inc"
include "strict.inc"

import std/strutils
import errors, operands, progress, refusal, trace

{.push raises: [], tags: [].}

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

let acceptedOperands* = operandDocs()

const acceptedCommands*: array[1, Doc] = [
  ("list", "list", "list disks and volumes with the disk:N / vol:X spelling to paste (no elevation needed)")]

const documentedEnv*: array[2, tuple[name, text: string]] = [
  (traceEnv & "=FILE", "append one key=value line per event to FILE"),
  (progressIntervalEnv & "=N", "status=progress interval in milliseconds (default " & $defaultProgressIntervalMs & ")")]

func render(d: Doc): string =
  "  " & alignLeft(d.name, 20) & " " & d.text & "\n"

func exitTable*(classes: openArray[ExitClass]): string =
  ## One line per class, the code beside its `exitDoc`, in code order whatever the
  ## order of `classes` or of the enum. An insertion sort: `sort` with a comparator
  ## is generic over effects this module does not allow.
  var order = @classes
  for i in 1 ..< order.len:
    let c = order[i]
    var j = i
    while j > 0 and exitCode(order[j - 1]) > exitCode(c):
      order[j] = order[j - 1]
      dec j
    order[j] = c
  result = ""
  for c in order:
    result.add "  " & $exitCode(c) & "  " & exitDoc[c] & "\n"

const notSupportedText* = "Not supported (refused with exit 1): conv=noerror, conv=sync (planned:\n" &
  "  " & $rfc0005 & "); conv=sparse (" & $rfc0006 & "); conv=ascii, ebcdic, ibm, block, unblock,\n" &
  "  lcase, ucase, swab and oflag=append (out of scope). Writing to a disk or\n" &
  "  volume is planned for " & $rfc0002 & ". Pipes and character devices are planned for\n" &
  "  " & $rfc0006 & ".\n"
  ## Hand-wrapped and grouped (`conv=ascii, ebcdic, ...`), so no row renders it;
  ## t_operands holds it to the refused rows of the flag tables, in both directions, and to a
  ## line for every Feature; t_golden pins the rendered help.

proc buildHelp(): string =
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
  disk:N              \\.\PhysicalDriveN, a source only
  vol:X, vol:X:       \\.\X:, a source only
  vol:{GUID}          \\?\Volume{GUID}, a source only
  \\.\PhysicalDriveN, \\.\X:, \\?\Volume{GUID}   also accepted as sources
  A bare `X:` is refused (a drive-relative path); use vol:X.
"""
  result.add "  `-` (standard streams) is not supported yet (planned: " & $featureInfo[fStdin].rfc & ").\n"
  result.add "\n" & notSupportedText
  result.add """

The target is truncated to seek*obs unless conv=notrunc. A source and target
that are the same file are refused unless conv=notrunc, and then only when
the ranges overlap with the target ahead of the source. A file and one of its
alternate data streams (f and f:s) are different files.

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
"""

let helpText* = buildHelp()
