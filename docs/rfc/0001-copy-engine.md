+++
type       = "rfc"
id         = "0001"
title      = "RFC-0001 \u2014 windd base: the unbuffered copy engine and device reads"
state      = "draft"
profile    = "rfc-flow@6"
wiring     = "unproven"
review     = "unreviewed"
round      = 1
size       = "l"
value      = "high"

[[slice]]
id    = "s0"
title = "Toolchain skeleton: Dockerfile, dev.ps1, static exe with manifest and version resource; windd --version through the real exe"
state = "pending"
gate  = "tests/e2e/t_version.nim"
body  = "Dockerfile FROM ghcr.io/coreyleavitt/nim:2.2.10-windows. dev.ps1: fails fast unless docker reports a windows server OS; passes -m 8g; mounts the repo at C:\\app and a named nimcache volume; `build` writes windd.exe into the mount; `test <path>` builds the exe, then compiles and runs the test with WINDD_EXE set and TEMP pointed at the container's own scratch disk (never C:\\app). Uses `nim c -r`, never `nimble test`. nim.cfg: --mm:orc, static CRT (/MT), embedded manifest (asInvoker, longPathAware, activeCodePage UTF-8) and VERSIONINFO. argv via GetCommandLineW + CommandLineToArgvW. Spike recorded in the handoff: `fsutil fsinfo sectorinfo` and a NO_BUFFERING open+aligned write on both C:\\app and the scratch disk, to establish what the container filesystem does."

[[slice]]
id    = "s1"
title = "Walking skeleton: file-to-file copy of unit-multiple sizes through plan -> transfers -> engine, all I/O unbuffered, proven by kernel readback"
state = "pending"
gate  = "tests/e2e/t_copy_aligned.nim"
body  = "Produces the load-bearing property. Modules: plan (pure), buffer (AlignedBuf over VirtualAlloc), source/sink (Win32File + Mem adapters), engine. E2E with --transfer-size=64K so transfer and unit boundaries are distinct: sizes {unit, 64K, 3*64K}. WINDD_TRACE=1 prints each handle's NtQueryInformationFile(FileModeInformation); the test asserts FILE_NO_INTERMEDIATE_BUFFERING on both handles. Mutation check: removing FILE_FLAG_NO_BUFFERING fails this gate."

[[slice]]
id    = "s2"
title = "Edges: unaligned tail and head by read-modify-write with zeroed pad; target EOF rules; bytes outside the range preserved"
state = "pending"
gate  = "tests/e2e/t_copy_edges.nim"
body  = "Plan emits head/tail edge transfers (merge the existing sector when the target holds data there, zero pad otherwise) and the final EOF (truncate: dstOff+len; notrunc: max(oldEOF, dstOff+len)). Unit tests run the plan over MemSource/MemSink with unit 512 and 4096. E2E vectors: sizes {0, 1, 511, 4095, 64K-1, 64K+1, 3*64K+17}; notrunc onto a longer target with an unaligned end; seek into the middle of a longer target. Asserts exact bytes inside the range, exact preservation outside it, exact final size."

[[slice]]
id    = "s3"
title = "Operand grammar (pure): the accepted / no-op / refused table, GNU units and suffixes, --help, --version"
state = "pending"
gate  = "tests/unit/t_operands.nim"

[[slice]]
id    = "s4"
title = "Operands end to end: skip/seek/count in block and byte units, conv and flag operands, count=0, skip past EOF, of=nul, same-file and overlap refusal"
state = "pending"
gate  = "tests/e2e/t_operands.nim"
body  = "Every accepted operand in the grammar table has a vector here through windd.exe; every refused one asserts exit 1 and that the message names the owning RFC. Same-file detection by FileIdInfo (volume serial + 128-bit file id), so hardlinks and alternate spellings are caught."

[[slice]]
id    = "s5"
title = "Endpoint classification: device spellings, GetFileType after open, nul, refusals for device targets, '-', bare 'X:', pipes and character devices"
state = "pending"
gate  = "tests/e2e/t_endpoints.nim"
body  = "Device targets are refused from the spelling, before any open. Refusals are Refusal values from the planner (exit 1). Runs in the container: no device is opened."

[[slice]]
id    = "s6"
title = "Host fixture builder: fixed-format VHD from a payload (raw pattern, and partitioned + formatted variant), read-only attach, disk-number discovery"
state = "pending"
gate  = "tests/host/fixture_selftest.ps1"
body  = "tests/host/New-FixedVhd.ps1. Footer per the VHD spec (cookie conectix, features 2, version 0x00010000, data offset all-ones, big-endian sizes, CHS from the spec algorithm, disk type 2, one's-complement checksum). Payload >= 3 MiB, a 512 multiple, and sector 0 must not end 0x55AA. Attach with Mount-DiskImage -Access ReadOnly; poll Get-DiskImage until Attached, read .Number. Formatted variant: diskpart creates partition and NTFS volume, then detach; the partition's bytes are read from the .vhd file at the partition offset as the oracle. Self-test: attach, Get-Disk size equals payload, detach in finally. The script refuses to run unelevated with a clear message."

[[slice]]
id    = "s7"
title = "Device reads end to end: disk:N, \\\\.\\PhysicalDriveN, vol:X, \\\\.\\X: imaged byte-exact against the fixture oracles, unbuffered by kernel readback"
state = "pending"
gate  = "tests/host/device_e2e.ps1"
body  = "Opens with FILE_SHARE_READ|FILE_SHARE_WRITE; size from IOCTL_DISK_GET_LENGTH_INFO; unit from StorageAccessAlignmentProperty; transfer capped by StorageAdapterProperty.MaximumTransferLength; volume handles issue FSCTL_ALLOW_EXTENDED_DASD_IO so the last sectors are readable. The last transfer is clamped to the known length; any short read that is not exactly the remainder is an I/O error. Misaligned skip on a device is handled by the head edge (discard), not refused. Also covers skip/count ranges on the disk."

[[slice]]
id    = "s8"
title = "windd list: disks and volumes without elevation (vendor/product, size, bus, removable, sector sizes, max transfer, volume letters)"
state = "pending"
gate  = "tests/host/list_e2e.ps1"
body  = "Zero-access handles only: size from IOCTL_DISK_GET_DRIVE_GEOMETRY_EX.DiskSize (FILE_ANY_ACCESS; GET_LENGTH_INFO needs read access), IOCTL_STORAGE_QUERY_PROPERTY (device, alignment, adapter), IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS. render(seq[DiskInfo]) is pure and unit-tested. Host E2E attaches the fixture elevated, then runs windd list under a basic-user token (runas /trustlevel:0x20000) and asserts the fixture's number, size and volume letter."

[[slice]]
id    = "s9"
title = "Progress and summary: status=progress|noxfer|none, console redraw vs redirected lines, GNU three-line summary"
state = "pending"
gate  = "tests/e2e/t_status.nim"
body  = "Progress math is a pure fold over (bytes, elapsed) samples with an injected clock. \\r redraw only when GetConsoleMode succeeds on stderr; otherwise newline-terminated lines. WINDD_PROGRESS_INTERVAL_MS (documented) makes the line observable on a fast copy. Summary: 'a+b records in', 'c+d records out', 'N bytes (x MB, y MiB) copied, t s, r MB/s'. E2E asserts each status value, records for 3*bs+17, and empty stderr for none."

[[slice]]
id    = "s10"
title = "Error values and exit codes: FormatMessageW text with operation, endpoint, offset; exit 2 on open, exit 3 mid-copy with partial-output summary"
state = "pending"
gate  = "tests/e2e/t_errors.nim"
body  = "WinddError is a value {op, endpoint, offset, code, text} rendered only in cli. Exit 3 producer: the test LockFileEx-locks bytes [2T, 3T) of the source, so ReadFile fails at that offset; asserts exit 3, the offset in the message, and a summary of exactly 2T bytes written."

[[slice]]
id    = "s11"
title = "Elevation hint: ERROR_ACCESS_DENIED opening a device while unelevated says to run elevated (TokenElevation)"
state = "pending"
gate  = "tests/host/unelevated_errors.ps1"

[[slice]]
id    = "s12"
title = "Interrupt: Ctrl+C / Ctrl+Break / console close finish the in-flight transfer and edge fix-up, print the summary, exit 4"
state = "pending"
gate  = "tests/e2e/t_interrupt.nim"
body  = "SetConsoleCtrlHandler. E2E spawns windd.exe in a new process group on a large source with a small transfer size, sends CTRL_BREAK via GenerateConsoleCtrlEvent, asserts exit 4, a summary, and that the target is a byte-exact prefix of the expected output with no garbage past it."

[[slice]]
id    = "s13"
title = "Filesystems that refuse unbuffered I/O: reopen that endpoint buffered, report it in the summary and trace"
state = "pending"
gate  = "tests/e2e/t_nobuf_fallback.nim"
body  = "Triggered only by ERROR_INVALID_PARAMETER / ERROR_NOT_SUPPORTED on the NO_BUFFERING open or first aligned transfer. Producer: the real filesystem s0's spike found (for example the container's mapped C:\\app), else a compile-time fault seam (-d:winddNobufSeam, compiled out of release) on the Win32File adapter. Asserts byte-exact output, the summary line naming the buffered endpoint, and FileModeInformation without the flag on exactly that handle."

[[decision]]
id       = "d1"
title    = "Command-line surface: dd operands, windd-only --flags, subcommands for non-copy actions"
state    = "settled"
date     = 2026-10-26
reason   = "Round 1 found no trade-off left: dd operands keep muscle memory for every switch dd has; windd-only switches (--transfer-size now, --yes and --allow-fixed in 0002) are neither operands nor actions, so they take --flags; non-copy actions (list) are subcommands. A first word with no '=' and no leading '--' is a subcommand. Recorded at drafting as a fork; the review's design lens showed the alternatives strictly worse, so it is settled here rather than escalated."

[[decision]]
id       = "d2"
title    = "Host gates run the same scripts locally elevated and on GitHub windows-latest"
state    = "settled"
date     = 2026-10-26
owner    = "corey"
resolves = ["device-e2e-home"]
reason   = "Corey picked option C. Consequence: windd needs a GitHub remote and a windows-latest workflow running tests/host/*.ps1 before the host gates (s6, s7, s8, s11) count as green; creating the remote is an outward step taken with Corey's go-ahead when s6 starts."

[[item]]
id       = "device-e2e-home"
title    = "Where does the elevated device E2E run?"
question = "Device reads need administrator rights and an attached virtual disk, which the Windows container cannot provide. Where do the host gates (s6, s7, s8, s11) run?"
state    = "resolved"
owner    = "corey"
kind     = "design"
recommendation = "device-e2e-home.C"
lean     = "After round 1 the host scripts certify only the Win32 adapters, probing and inventory; everything else runs in the container. Running the same scripts on a GitHub windows-latest runner (admin by default, can mount VHDs) makes that evidence reproducible without an elevated shell here each time."
choice = "device-e2e-home.C"
reason = "Corey 2026-10-26: same host scripts run locally elevated and on GitHub windows-latest"

[[option]]
id    = "device-e2e-home.A"
of    = "device-e2e-home"
title = "Local elevated host scripts only"
cost  = "Every host gate run needs an elevated shell on this machine; no independent evidence."

[[option]]
id    = "device-e2e-home.B"
of    = "device-e2e-home"
title = "GitHub Actions windows-latest only"
cost  = "Needs a GitHub remote and CI before s6 can go green; no local way to iterate on device code."

[[option]]
id    = "device-e2e-home.C"
of    = "device-e2e-home"
title = "Same scripts, run locally elevated and on windows-latest"
cost  = "Requires creating a GitHub remote for windd (outward-facing) and keeping two environments green."

[[claim]]
id    = "device-e2e-home.c1"
of    = "device-e2e-home"
text  = "A Hyper-V-isolated container sees its utility VM's own PhysicalDrive0 but none of the host's disks, and ContainerAdministrator has no UAC split, so neither device imaging nor the unelevated access-denied path can be exercised in the build container."
basis = "inferred"
+++

# RFC-0001 — windd base: the unbuffered copy engine and device reads

**Followed by:** RFC-0002 (safe device writes), RFC-0003 (throughput
pipeline), RFC-0004 (hashing and verify), RFC-0005 (rescue reads), RFC-0006
(streams and image formats)

## Summary

windd is a native Windows replacement for `dd`, written in Nim against the
Win32 API directly. This base RFC delivers the engine every later RFC builds
on:

- a pure copy planner that turns operands and endpoint geometry into a
  byte-exact transfer schedule;
- positional, aligned `Source`/`Sink` interfaces with Win32 and in-memory
  implementations;
- always-unbuffered I/O, with misaligned edges handled by read-modify-write
  instead of a second I/O mode;
- files, volumes and physical disks as sources;
- a disk listing that works without elevation;
- dd-compatible operands, honest progress, and errors that name what failed
  and where.

Writing to devices is out of scope here (RFC-0002). Device targets are refused
by the planner with an error naming that RFC.

## Why not the existing options

- **Git for Windows `dd`** is an MSYS2 build. It reaches devices through the
  Cygwin POSIX layer, does not know the alignment rules for unbuffered I/O,
  cannot lock or dismount volumes, and reports Win32 failures as translated
  errno values.
- **chrysocome dd** is native but unmaintained since roughly 2010.
- **Rufus / Win32 Disk Imager / Etcher** are GUI-only and not scriptable.
- **PowerShell / .NET streams** are buffered, slow, and have no device
  geometry handling.
- **robocopy** copies files and trees (attributes, ACLs, retries), not raw
  byte ranges. It cannot open a disk or volume, so it is a different tool
  rather than a competitor.

## Load-bearing property

**For every supported source (file, volume, physical disk) and a file target,
`windd.exe` makes target bytes `[dstOff, dstOff + len)` equal to source bytes
`[srcOff, srcOff + len)`. It leaves every target byte outside that range as
the operands say (preserved under `conv=notrunc`, truncated at
`dstOff + len` otherwise). Every transfer on an endpoint whose filesystem
supports it is unbuffered, verified by reading the handle's mode back from
the kernel, not by windd's own report.**

s1 produces this end to end for aligned file-to-file copies. s2 extends it to
unaligned edges, and s7 to device sources. Each is proven through the real
executable.

## Modules

Decisions live in a pure planner. The engine executes a schedule and has no
policy of its own.

```nim
# operands.nim  pure: argv -> Operands, or a usage error
proc parse(args: openArray[string]): Result[Operands, UsageError]

# endpoint.nim  spelling -> EndpointSpec (pure); open + probe (I/O)
type EndpointKind = enum ekFile, ekVolume, ekDisk, ekNull
type Geometry = object
  length: int64              # known for every 0001 endpoint
  unit: int                  # logical sector size, power of two
  maxTransfer: int           # adapter limit; int.high for files
  fileId: FileIdInfo         # same-file detection
proc classify(spelling: string): Result[EndpointSpec, Refusal]
proc open(spec: EndpointSpec; mode: OpenMode): Result[Endpoint, WinddError]

# plan.nim  the deep pure core
type Transfer = object
  srcOff, dstOff: int64      # both multiples of plan.unit
  len: int                   # multiple of plan.unit
  edge: set[Edge]            # {eHead, eTail}: merge or discard partial sectors
type CopyPlan = object
  srcOff, dstOff, len: int64 # byte-exact
  unit: int                  # max(src.unit, dst.unit)
  transfer: int              # independent of bs; multiple of unit, <= maxTransfer
  finalEof: Option[int64]    # none = leave target length alone
  records: RecordMath        # ibs/obs accounting for the summary only
proc plan(o: Operands; src, dst: Geometry): Result[CopyPlan, Refusal]
iterator transfers(p: CopyPlan): Transfer

# source.nim / sink.nim  positional and aligned
type Source = ref object of RootObj
method readAt(s: Source; off: int64; buf: AlignedBuf; len: int): int
type Sink = ref object of RootObj
method readAt(k: Sink; off: int64; buf: AlignedBuf; len: int): int   # edge merge
method writeAt(k: Sink; off: int64; buf: AlignedBuf; len: int)
method setEof(k: Sink; n: int64)
method flush(k: Sink)
# Win32File, Win32Device (source only in 0001), MemSource/MemSink, NullSink

# engine.nim
proc copy(p: CopyPlan; src: Source; dst: Sink; obs: Observer;
          stop: StopToken): Outcome
# observe.nim  Observer receives blockDone(dstOff, view) in source order
# progress.nim pure fold over samples; injected clock
# inventory.nim enumerate(): seq[DiskInfo] (I/O); render(...): string (pure)
# errors.nim   WinddError value; exitCode(e)
# cli.nim      the only module that prints or exits
```

Why this shape serves the series without reshaping:

- **0002** adds a locking `Win32Device` sink and deletes one planner refusal.
- **0003** replaces only the executor: `transfers(p)` is already a schedule
  that can be issued N-deep.
- **0004** is an `Observer` (the view carries bytes in source order from day
  one), and verify is a plan over the target into `NullSink`.
- **0005** wraps `Source` and re-issues a failed transfer as `len/unit`
  sector transfers at known offsets.
- **0006** adds sequential sources and sinks with `unit = 1`, where all the
  edge arithmetic degenerates correctly.

## Design

### Toolchain

Builds and every non-device gate run in a Windows container built
`FROM ghcr.io/coreyleavitt/nim:2.2.10-windows` (patched Nim 2.2.10, MSVC),
driven by `dev.ps1`. Windows containers need Docker Desktop in
Windows-containers mode; podman cannot run them. Container tests put their
temp files on the container's own scratch disk, never the `C:\app` bind
mount. Under Hyper-V isolation that mount is served over VSMB, whose
unbuffered-I/O behaviour differs from NTFS, so tests there would not be
representative. s0 records what each filesystem actually does.

The exe links the CRT statically (`/MT`) and embeds a manifest (`asInvoker`,
`longPathAware`, UTF-8 active code page) and a `VERSIONINFO`. Arguments come
from `GetCommandLineW` + `CommandLineToArgvW`, so Windows quoting rules
(`of="D:\dir\"`) and Unicode paths are exact. Win32 declarations are direct
`importc` in `src/windd/win32.nim`.

Supported: Windows 10 1809+ / Server 2019+, x64. ARM64 and signed
distribution are out of scope for this RFC.

### Endpoints

| Spelling | Kind | Notes |
|---|---|---|
| `\\.\PhysicalDriveN`, `disk:N` | physical disk | source only in 0001 |
| `\\.\X:`, `vol:X`, `\\?\Volume{GUID}` | volume | source only in 0001 |
| `nul` | null sink | the read-benchmark idiom |
| `-` | stream | refused, names RFC-0006 |
| bare `X:` | refused | drive-relative path on Win32; message suggests `vol:X` |
| anything else | file | `GetFileType` after open must be DISK; CHAR/PIPE refused (RFC-0006) |

Paths are made absolute with `GetFullPathNameW` and given the `\\?\` prefix
when long.

Devices open with `FILE_SHARE_READ | FILE_SHARE_WRITE`. Length comes from
`IOCTL_DISK_GET_LENGTH_INFO`, unit from `StorageAccessAlignmentProperty`, and
the transfer cap from `StorageAdapterProperty.MaximumTransferLength`. Volume
handles issue `FSCTL_ALLOW_EXTENDED_DASD_IO` so the trailing sectors are
readable. Imaging a mounted volume gives a crash-consistent-at-best snapshot.
That is stated in `--help`; VSS snapshots are out of scope.

File units come from `FileFsSectorSizeInformation` on the opened handle, not
from a root path, so mount points and UNC paths work.

### The plan

`plan` works in bytes. `bs`/`ibs`/`obs` set the *units* of
`skip`/`seek`/`count` and the records reported in the summary. They never set
the transfer size, which is a multiple of `unit` (default 1 MiB, capped by
`maxTransfer`, overridable with `--transfer-size`; RFC-0003 tunes it).
`unit = max(src.unit, dst.unit)` covers 512e-to-4Kn copies.

Edges:

- A **head** that is not unit-aligned on the source is an aligned read whose
  first `srcOff mod unit` bytes are discarded. This works on devices too, so
  a misaligned device `skip` is not refused.
- A head that is not unit-aligned on the target is a read-modify-write of
  that sector.
- A **tail** is a read-modify-write when the target already holds data past
  `dstOff + len`. Otherwise the pad is zeroed, never left holding the previous
  buffer's bytes.
- **Final EOF:** `dstOff + len` when truncating, and unchanged under
  `conv=notrunc` unless the copy extends the file. GNU truncates to
  `seek * obs` even when `count=0`, and windd matches that.

A different offset shift on source and target (`srcOff mod unit` differs from
`dstOff mod unit`) stages through a second aligned buffer. A memory copy
costs nothing next to device I/O.

The last transfer is clamped to the known length. A short read is accepted
only when it is exactly the remaining byte count; otherwise it is an I/O
error, because devices fail past their end instead of returning short.

**Same file and overlap.** Identity is decided by `FileIdInfo`, so hardlinks
and alternate spellings count. The same file is refused unless
`conv=notrunc`. With `notrunc`, overlapping ranges are refused when
`dstOff > srcOff`, because a forward copy would overwrite bytes not yet read.
The source is always opened before the target is created or truncated.

**Unbuffered I/O everywhere it is supported.** When a filesystem refuses
unbuffered I/O (some redirectors and third-party filesystems), that endpoint
is reopened buffered, and the summary and trace say so (s13). Compressed and
EFS NTFS files may silently take the cached path. The trace's kernel readback
makes that visible, and RFC-0004 must account for it.

Seeking far past EOF on NTFS makes the filesystem zero `[VDL, offset)`
synchronously. GNU produces a hole there; sparse output is RFC-0006.

### Operand grammar

| Accepted | Accepted, no effect (always true) | Refused, with the owning RFC |
|---|---|---|
| `if of bs ibs obs count skip seek` | `iflag=direct`, `oflag=direct` | `conv=noerror`, `conv=sync` (0005) |
| `iflag=skip_bytes,count_bytes`, `oflag=seek_bytes` | `iflag=fullblock` | `conv=sparse`, `if=-`/`of=-` (0006) |
| `conv=notrunc,excl,nocreat,fsync,fdatasync` | | `conv=ascii,ebcdic,ibm,block,unblock,lcase,ucase,swab` (out of scope) |
| `status=progress,noxfer,none` | | anything else: usage error |
| `--help`, `--version`, `--transfer-size=` | | |

GNU semantics apply throughout. `bs` defaults to 512, like GNU, so
`count`/`skip` mean the same thing in existing scripts; throughput comes from
the transfer size, which is separate. Size suffixes follow GNU (`c w b`,
`K`/`KiB`=1024, `kB`=1000, `M MB G GB T`, `2x512`). `skip` past EOF warns,
reports `0+0 records`, and exits 0. `ibs != obs` changes only the record
accounting, because the transfer size is independent.

### Listing

`windd list` uses zero-access handles, so it needs no elevation. Size comes
from `IOCTL_DISK_GET_DRIVE_GEOMETRY_EX.DiskSize`, because `GET_LENGTH_INFO`
needs read access. Properties come from `IOCTL_STORAGE_QUERY_PROPERTY`
(device, alignment, adapter), and volume letters from
`IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS`. RFC-0002's guards reuse this
inventory.

### Progress, errors, exit codes

Progress goes to stderr at most once per interval. It redraws with `\r` only
when stderr is a console, and prints whole lines otherwise. The final summary
uses GNU's three-line form.

Errors are values carrying operation, endpoint, byte offset, Win32 code, and
`FormatMessageW` text (neutral language, trailing CRLF stripped), rendered
only by `cli`. An access-denied device open while unelevated adds "run from
an elevated prompt".

| Exit | Meaning |
|---|---|
| 0 | success (including GNU's skip-past-EOF case) |
| 1 | usage error or planner refusal |
| 2 | open, permission, or sharing failure |
| 3 | I/O failure mid-copy; summary printed with the bytes actually written |
| 4 | interrupted; summary printed, target a clean prefix |

Ctrl+C, Ctrl+Break and console close finish the in-flight transfer and its
edge fix-up, print the summary, and exit 4. RFC-0004 will take exit 5 for a
verify mismatch.

## Testing

- **`tests/unit/`** covers the pure modules: operands, plan (over
  `MemSource`/`MemSink`, with units 512 and 4096, so the 4Kn arithmetic is
  covered even though VHDs are 512-byte only), progress, and `render`. These
  run in the container.
- **`tests/e2e/`** spawns the built `windd.exe` against files on the
  container's scratch disk. These run in the container.
- **`tests/host/`** holds the elevated scripts: the fixed-VHD fixture builder,
  device reads, the listing, and the unelevated error path. A fixed-format
  `.vhd` is a raw payload followed by a 512-byte footer, so the fixture has
  known contents without windd writing to a device. It is attached read-only
  so Windows mounts nothing on it. A formatted variant gives a real volume,
  whose oracle is the `.vhd` file's bytes at the partition offset. Each
  script refuses to run unelevated, except `unelevated_errors.ps1`, which
  requires the opposite.

## Definition of done

Every slice gate passes against the container-built `windd.exe`, the host
scripts included. The following mutation checks each turn a gate red:

| Mutation | Gate that fails |
|---|---|
| remove `FILE_FLAG_NO_BUFFERING` | s1, s7 (kernel readback) |
| remove the tail read-modify-write | s2 (notrunc-onto-longer vector) |
| remove the zeroing of the pad | s2 (bytes past EOF in the last sector) |
| remove the device-target refusal | s5 |
| remove the extended-DASD FSCTL | s7 (last sectors of `vol:X`) |
| remove the ctrl handler | s12 |

`wiring` moves to `proven` only through `/wiring-audit`.

## Out of scope (owned elsewhere)

| Concern | RFC |
|---|---|
| Writing to volumes and physical disks; lock, dismount, guards | 0002 |
| Overlapped I/O, queue depth, transfer-size tuning | 0003 |
| Inline hashing, verify-after-write | 0004 |
| `conv=noerror,sync`, bad-sector maps | 0005 |
| stdin/stdout, compressed images, sparse output | 0006 |
| ARM64, Authenticode signing, winget/scoop packaging | not yet assigned |
