## The --help text (RFC-0001 "Operand grammar"). Pure. The accepted operands
## live in one table that renders the help, and carry a runnable example so a
## gate can prove that what the help lists is what the parser accepts.

include "warnings.inc"
include "strict.inc"

import std/strutils
import errors, operands

{.push raises: [], tags: [].}

type Doc* = tuple[name, example, text: string]
  ## `name` as printed; `example` is one operand that must parse (empty for
  ## `if=` and `of=`, which every copy carries); `text` is the explanation.

const
  acceptedOperands*: array[29, Doc] = [
    ("if=SOURCE", "", "source: a file, or an endpoint spelling (below)"),
    ("of=TARGET", "", "target: a file, or nul"),
    ("bs=N", "bs=512", "block size for input and output (default 512)"),
    ("ibs=N", "ibs=512", "input block size (bs= overrides)"),
    ("obs=N", "obs=512", "output block size (bs= overrides)"),
    ("count=N", "count=1", "copy N input blocks"),
    ("skip=N", "skip=0", "skip N input blocks"),
    ("seek=N", "seek=0", "seek N output blocks into the target"),
    ("iflag=skip_bytes", "iflag=skip_bytes", "skip= counts bytes"),
    ("iflag=count_bytes", "iflag=count_bytes", "count= counts bytes"),
    ("iflag=direct", "iflag=direct", "require unbuffered I/O on the source (fail rather than fall back)"),
    ("iflag=fullblock", "iflag=fullblock", "accepted, no effect (reads are always full)"),
    ("iflag=nocache", "iflag=nocache", "accepted, no effect"),
    ("oflag=seek_bytes", "oflag=seek_bytes", "seek= counts bytes"),
    ("oflag=sync", "oflag=sync", "open the target write-through"),
    ("oflag=dsync", "oflag=dsync", "open the target write-through"),
    ("oflag=direct", "oflag=direct", "require unbuffered I/O on the target (fail rather than fall back)"),
    ("oflag=nocache", "oflag=nocache", "accepted, no effect"),
    ("conv=notrunc", "conv=notrunc", "do not shorten the target"),
    ("conv=excl", "conv=excl", "fail if the target exists"),
    ("conv=nocreat", "conv=nocreat", "fail if the target does not exist"),
    ("conv=fsync", "conv=fsync", "flush the target once, at the end"),
    ("conv=fdatasync", "conv=fdatasync", "same as fsync"),
    ("status=progress", "status=progress", "show progress on stderr"),
    ("status=noxfer", "status=noxfer", "omit the final transfer line"),
    ("status=none", "status=none", "print nothing but errors"),
    ("--transfer-size=N", "--transfer-size=65536", "I/O transfer size in bytes (a multiple of the sector size)"),
    ("--help", "--help", "show this text"),
    ("--version", "--version", "show the version")]

const acceptedCommands*: array[1, Doc] = [
  ("list", "list", "list disks and volumes with the disk:N / vol:X spelling to paste (no elevation needed)")]

const documentedEnv*: array[2, tuple[name, text: string]] = [
  ("WINDD_TRACE=FILE", "append one key=value line per event to FILE"),
  ("WINDD_PROGRESS_INTERVAL_MS=N", "status=progress interval in milliseconds (default 1000)")]

proc render(d: Doc): string =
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
  `-` (standard streams) is not supported yet (planned: RFC-0006).

Not supported (refused with exit 1): conv=noerror, conv=sync (planned:
  RFC-0005); conv=sparse (RFC-0006); conv=ascii, ebcdic, ibm, block, unblock,
  lcase, ucase, swab and oflag=append (out of scope). Writing to a disk or
  volume is planned for RFC-0002.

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
