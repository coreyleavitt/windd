+++
type       = "rfc"
id         = "0001"
title      = "RFC-0001 \u2014 windd base: the unbuffered copy engine and device reads"
state      = "complete"
profile    = "rfc-flow@6"
wiring     = "proven"
review     = "floor"
round      = 2
size       = "l"
value      = "high"

[[slice]]
id    = "s0"
title = "Toolchain skeleton: Dockerfile, dev.ps1, windd --version (a constant) through the real exe"
state = "done"
gate  = "tests/e2e/t_version.nim"
body  = "Preceded by the environment probe recorded in the handoff (not a slice): Docker Desktop in Windows-containers mode, `docker info` OSType windows, image pulled, a hello `nim c` in the container; `fsutil fsinfo sectorinfo` plus a NO_BUFFERING open and aligned write on the scratch disk and on C:\\app; a read-only CreateFileW on \\\\.\\PhysicalDrive0 and \\\\.\\C: inside the container with IOCTL_DISK_GET_LENGTH_INFO. If the scratch disk refuses NO_BUFFERING, stop and escalate: s3 cannot pass in the container. Slice: Dockerfile FROM ghcr.io/coreyleavitt/nim:2.2.10-windows; dev.ps1 fails fast unless docker reports a windows OSType, passes -m 8g, mounts the repo at C:\\app and a named nimcache volume; `build` writes windd.exe into the mount; `test <path>` builds the exe, then compiles and runs the test with WINDD_EXE set and TEMP on the container's scratch disk (never C:\\app). `nim c -r`, never `nimble test`. nim.cfg: --mm:orc, --path:src."

[[slice]]
id    = "s1"
title = "Exe resources: VERSIONINFO and manifest (asInvoker, longPathAware, UTF-8 code page) embedded, static CRT, verified from the built exe"
state = "done"
gate  = "tests/e2e/t_exe_resources.nim"
body  = "windd.rc compiled by rc.exe in dev.ps1 before `nim c`; linked with `--passL:/link <res> /MANIFEST:NO` in tools/container.ps1 (otherwise link.exe embeds a second RT_MANIFEST). Version string from `git describe` passed into the .rc and into --version. Gate reads back VerQueryValueW, FindResource(RT_MANIFEST) containing longPathAware and UTF-8, and asserts the PE import table has no VCRUNTIME140.dll."

[[slice]]
id    = "s2"
title = "Pure aligned engine over memory endpoints: plan, transfers, engine, Mem/Null endpoints, Result and WinddError values"
state = "done"
gate  = "tests/unit/t_engine_aligned.nim"
body  = "Modules: results (vendored), errors, plan (aligned ranges only), engine, memendpoint. Mem and Null are the second and third consumers of the Endpoint interface, so it is exercised by more than Win32File before it freezes; a throwaway test also drives it through an out-of-order start/finish pair to prove the shape RFC-0003 needs. Units 512 and 4096; transfer cap from Geometry.maxTransfer below the requested transfer size."

[[slice]]
id    = "s3"
title = "Walking skeleton: file-to-file copy of unit-multiple sizes through windd.exe, all I/O unbuffered, proven by kernel readback"
state = "done"
gate  = "tests/e2e/t_copy_aligned.nim"
body  = "Produces the load-bearing property for file sources. Modules: AlignedBuf (VirtualAlloc), Win32File endpoint, minimal cli. argv for this slice: if=, of=, --transfer-size=; anything else exits 1; an of= spelled \\\\.\\, \\\\?\\, disk:, vol: or a bare X: is refused from the spelling (the interim guard s6 replaces). WINDD_TRACE=<path> writes one key=value line per handle including the raw FileModeInformation DWORD; the test decodes FILE_NO_INTERMEDIATE_BUFFERING itself. Vectors: --transfer-size=64K, sizes {unit, 64K, 3*64K}. Mutation: removing FILE_FLAG_NO_BUFFERING fails this gate."

[[slice]]
id    = "s4"
title = "Pure edges: target-aligned windows, source skip, head/tail merge counts, zero pad, final EOF on every exit path"
state = "done"
gate  = "tests/unit/t_plan_edges.nim"
body  = "Over MemSource/MemSink (which see whole sectors), units 512 and 4096 and the mixed 512/4096 pair: misaligned srcOff only, dstOff only, both with different shifts, len < unit across a sector boundary, head and tail in one sector, target shorter than dstOff, notrunc onto a longer target with an unaligned end, failure and stop after k transfers (EOF finalised to the confirmed prefix). This is the gate that sees the zero pad."

[[slice]]
id    = "s5"
title = "Edges end to end: unaligned skip and seek, notrunc, truncate-before-write, exact preservation and exact final size through windd.exe"
state = "done"
gate  = "tests/e2e/t_copy_edges.nim"
body  = "Interim argv adds seek=, skip=, count= with iflag=skip_bytes,count_bytes and oflag=seek_bytes, and conv=notrunc. Sizes {0, 1, 511, 4095, 64K-1, 64K+1, 3*64K+17}; skip=17 bytes; seek into the middle of a longer target in both modes (truncate: old bytes below dstOff preserved, file ends at dstOff+len, per GNU's ftruncate(seek)); notrunc onto a longer target with an unaligned end keeps the old length exactly."

[[slice]]
id    = "s6"
title = "Endpoint classification: spellings, zero-access probe of the opened object's device type, refusals for device targets, streams, pipes and character devices"
state = "done"
gate  = "tests/e2e/t_endpoints.nim"
body  = "Replaces s3's spelling guard. Every target is first opened with zero access and classified by NtQueryVolumeInformationFile(FileFsDeviceInformation); a file additionally requires GetFinalPathNameByHandleW to succeed. A device target is refused (exit 1) before any handle with write access exists, whatever the spelling: \\\\.\\GLOBALROOT\\Device\\Harddisk0\\DR0, \\\\.\\Harddisk0Partition1 and a symlink to \\??\\PhysicalDrive0 are vectors. nul is recognised from GetFullPathNameW's \\\\.\\nul, so NUL and C:\\nul match (Windows 11 no longer maps nul.txt to the device). vol:C, vol:C: and vol:{GUID} parse. Runs in the container; no device is opened for write."

[[slice]]
id    = "s7"
title = "Host fixture builder: fixed-format VHD from a payload (raw pattern, and partitioned + formatted variant), read-only attach, disk-number discovery"
state = "done"
gate  = "tests/host/fixture_selftest.ps1"
body  = "tests/host/New-FixedVhd.ps1. Footer per the VHD spec (cookie conectix, features 2, version 0x00010000, data offset all-ones, big-endian sizes, CHS from the spec algorithm, disk type 2, one's-complement checksum). Payload >= 3 MiB, a 512 multiple, and sector 0 must not end 0x55AA. Attach with Mount-DiskImage -Access ReadOnly; poll Get-DiskImage until Attached, read .Number. Formatted variant: diskpart creates partition and NTFS volume, then detach; the partition's bytes are read from the .vhd file at the partition offset as the oracle. Self-test: attach, Get-Disk size equals payload, detach in finally. Refuses to run unelevated."

[[slice]]
id    = "s8"
title = "Device reads end to end: disk:N, \\\\.\\PhysicalDriveN, vol:X, \\\\.\\X: imaged byte-exact against the fixture oracles, unbuffered by kernel readback"
state = "done"
gate  = "tests/host/device_e2e.ps1"
body  = "Completes the load-bearing property. Win32Device endpoint: FILE_SHARE_READ|FILE_SHARE_WRITE; length from IOCTL_DISK_GET_LENGTH_INFO; unit from StorageAccessAlignmentProperty, falling back to IOCTL_DISK_GET_DRIVE_GEOMETRY_EX BytesPerSector when the bridge does not support it; transfer cap min(MaximumTransferLength, MaximumPhysicalPages * page size), 0 and 0xFFFFFFFF meaning unbounded; volume handles issue FSCTL_ALLOW_EXTENDED_DASD_IO. Vectors: whole disk, whole volume, skip/count ranges including skip=17 bytes, --transfer-size=16M (trace shows the clamped size), disk to nul. Short read that is not exactly the remainder is an I/O error."

[[slice]]
id    = "s9"
title = "CI host leg: windows-2025 workflow builds windd.exe in the container and runs every tests/host script elevated; environment probe"
state = "done"
gate  = "tests/host/ci_probe.ps1"
body  = "Delivers decision d2. .github/workflows/host.yml on runs-on: windows-2025 (pinned; the image is servercore ltsc2025 and runners support process isolation only): build job via dev.ps1, then tests/host/*.ps1. ci_probe.ps1 runs locally too and asserts: Mount-DiskImage attaches a fixed VHD, a console exists for ctrl events, and which de-elevation token is available (UAC linked token, else SAFER basic user); it records the result in its output."

[[slice]]
id    = "s10"
title = "Operand grammar (pure): the accepted / no-op / refused table, GNU units and suffixes, bare windd prints usage"
state = "done"
gate  = "tests/unit/t_operands.nim"
body  = "Replaces the interim argv parse of s3 and s5 in place. --version stays from s0; --help text lands with s12."

[[slice]]
id    = "s11"
title = "Summary: GNU three-line summary with records from ibs/obs, rendered pure, written as UTF-16 to a console and UTF-8 when redirected"
state = "done"
gate  = "tests/e2e/t_summary.nim"
body  = "Record math lives in the pure summary renderer, not the plan. Vectors: 3*bs+17 bytes, ibs=512 obs=4096 (in and out record counts differ), status=noxfer, status=none (empty stderr). WriteConsoleW when GetConsoleMode succeeds on stderr."

[[slice]]
id    = "s12"
title = "Operands end to end: every accepted operand through windd.exe, refusals, open dispositions, same-file and overlap, argv by CommandLineToArgvW, --help"
state = "done"
gate  = "tests/e2e/t_operands.nim"
body  = "Every accepted operand in the grammar table has a vector; every refused one asserts exit 1 and a message naming the owning RFC. conv=excl/nocreat give exit 2 from the open. conv=fsync/fdatasync and oflag=sync/dsync are asserted through the trace (flush line; FILE_WRITE_THROUGH in the mode DWORD). Same-file: hardlink, alternate spelling, 8.3 name refused; f and f:stream allowed. Overlap with dstOff > srcOff refused under notrunc. argv: a Unicode path, and of=\"D:\\dir\\\" matching CommandLineToArgvW's rule. Directory and read-only targets get their own messages."

[[slice]]
id    = "s13"
title = "Progress: status=progress, console redraw vs redirected lines, clipped to console width, observable on a fast copy"
state = "done"
gate  = "tests/e2e/t_status.nim"
body  = "Progress math is a pure fold over (bytes, elapsed) samples with an injected clock. WINDD_PROGRESS_INTERVAL_MS (documented) makes the line observable. \\r redraw only on a console."

[[slice]]
id    = "s14"
title = "Disk inventory model and render (pure): DiskInfo and VolumeInfo, pasteable disk:N / vol:X spellings"
state = "done"
gate  = "tests/unit/t_inventory_render.nim"

[[slice]]
id    = "s15"
title = "windd list on the host under a de-elevated token: disks and volumes with size, bus, removable, sector sizes, max transfer, mount points"
state = "done"
gate  = "tests/host/list_e2e.ps1"
body  = "Zero-access handles only: size from IOCTL_DISK_GET_DRIVE_GEOMETRY_EX.DiskSize, IOCTL_STORAGE_QUERY_PROPERTY (device, alignment, adapter), volumes by FindFirstVolumeW with the two-call IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS pattern (spanned volumes) and GetVolumePathNamesForVolumeNameW. The script runs elevated, attaches the fixture, then runs windd list under the token s9's probe selected and asserts the fixture's number, size and mount point."

[[slice]]
id    = "s16"
title = "Error values and exit codes: FormatMessageW text with operation, endpoint, offset; exit 2 on open, exit 3 mid-copy with the confirmed prefix"
state = "done"
gate  = "tests/e2e/t_errors.nim"
body  = "Exit 3 producer: the test opens the source with FILE_SHARE_READ|FILE_SHARE_WRITE and LockFileEx-locks bytes [2T, 3T), so windd's read fails with ERROR_LOCK_VIOLATION at that offset; asserts exit 3, the offset in the message, a summary of exactly 2T bytes and a target of exactly dstOff+2T bytes. A sharing violation on open is exit 2. A source shorter than planned reports that in words (code 0)."

[[slice]]
id    = "s17"
title = "Elevation hint: ERROR_ACCESS_DENIED opening a device under a non-elevated token says to run elevated"
state = "done"
gate  = "tests/host/unelevated_errors.ps1"
body  = "Like every host script it runs elevated, and demotes itself to the token s9's probe selected to run windd against \\\\.\\PhysicalDriveN; asserts exit 2 and the hint. TokenElevation decides whether the hint is added."

[[slice]]
id    = "s18"
title = "Interrupt: Ctrl+C and Ctrl+Break finish the in-flight transfer and edge fix-up, finalise EOF, print the summary, exit 4"
state = "done"
gate  = "tests/e2e/t_interrupt.nim"
body  = "SetConsoleCtrlHandler; windd also calls SetConsoleCtrlHandler(nil, FALSE) at startup so Ctrl+C works when started in a new process group. The handler sets an atomic stop flag and blocks until the main thread has finished (bounded for CTRL_CLOSE_EVENT). Harness spawns windd.exe with CREATE_NEW_PROCESS_GROUP via raw CreateProcessW, on a large source with a small transfer size, onto a pre-existing longer target; sends CTRL_BREAK and CTRL_C in two vectors; asserts exit 4, a summary, and a target that is exactly the confirmed prefix. Asserts a console exists and goes red, not skipped, if not."

[[slice]]
id    = "s19"
title = "Filesystems that refuse unbuffered I/O: a positively identified endpoint is opened buffered and named in the summary and trace"
state = "done"
gate  = "tests/e2e/t_nobuf_fallback.nim"
body  = "Fallback only when the NO_BUFFERING open fails, or a one-sector aligned probe at open fails, with ERROR_INVALID_PARAMETER or ERROR_NOT_SUPPORTED; never on a mid-range transfer failure, which stays exit 3 (an alignment bug must not be absorbed). Producer: the real filesystem the probe found (for example C:\\app), else the compile-time seam -d:winddNobufSeam on Win32File (a test build, the one stated exception to testing the release exe). Asserts byte-exact output, the summary line naming the buffered endpoint, the mode DWORD without the flag on exactly that handle; s3's gate also asserts no endpoint is reported buffered."

[[slice]]
id    = "s20"
title = "Wiring W1: an access-denied zero-access probe of a device spelling carries the elevation hint"
state = "done"
gate  = "tests/host/unelevated_errors.ps1"
body  = "Wiring audit W1 (kind 2). wantsElevationHint is consumed by openDevice (src/windd/win32device.nim#L121) but not by the probe (src/windd/probe.nim#L128), which runs first (src/windd/cli.nim#L76-L78). A volume carrying an admin-only DACL (the s15 fixture's vol:E, demoted) is refused at the probe with error 5 and no hint. Wire the hint for a probe failure on a device spelling (classify hint != hkPath, or a \\\\.\\ / \\\\?\\ device path); add a demoted vol:E (and \\\\.\\E:) vector to unelevated_errors.ps1 asserting exit 2 and the hint."

[[slice]]
id    = "s21"
title = "Wiring W2: the device gate proves the target handle unbuffered, takes the transfer cap from its own oracle, and measures the extended-DASD mutation"
state = "done"
gate  = "tests/host/device_e2e.ps1"
body  = "Wiring audit W2 (kind 2 on the load-bearing property; kind 7 on two mutation rows). device_e2e.ps1 decodes only `open role=src` (tests/host/device_e2e.ps1#L78-L83); the definition of done requires the mode bit on every handle. Add a dst assertion (kind=file, mode band 8, buffered=0, no 'opened buffered' notice) to every image vector. The --transfer-size=16M vector derives its expected size from windd's own maxxfer (device_e2e.ps1#L137): read the adapter limit independently (IOCTL_STORAGE_QUERY_PROPERTY StorageAdapterProperty via P/Invoke) and compare. Measure the extended-DASD mutation red once on a throwaway branch (remove the FSCTL at src/windd/win32device.nim#L141, run host.yml, record the run id, delete the branch)."

[[slice]]
id    = "s22"
title = "Wiring W3: iflag=direct / oflag=direct forbid the buffered fallback for that endpoint"
state = "done"
gate  = "tests/e2e/t_nobuf_fallback.nim"
body  = "Wiring audit W3 (kind 7 + 5). help.nim and the RFC grammar say direct has no effect because I/O is always unbuffered; s19 made that false, and ifDirect/ofDirect are read only by the combination check (src/windd/operands.nim#L324). GNU fails an O_DIRECT open the filesystem refuses. Carry direct per role in PolicyBits into openFile; when set, a refusal that would fall back is exit 2 naming the refusal. Seam vectors: marked source with iflag=direct, marked target with oflag=direct (exit 2, nothing written), unmarked with direct copies unbuffered. Amend help and the RFC grammar cell. Also correct help's exit-1 line ('nothing was opened for write' is false on the target-changed path, src/windd/cli.nim#L141; nothing was written is true)."

[[slice]]
id    = "s23"
title = "Wiring W4: a target shorter than one unit is probed too, so the fallback serves new targets"
state = "done"
gate  = "tests/e2e/t_nobuf_fallback.nim"
body  = "Wiring audit W4 (kind 6). openOnce probes only when size >= unit (src/windd/win32file.nim#L97), so a new or empty target, the common case, never reaches the fallback; a filesystem that refuses unbuffered I/O at the first transfer gives exit 3. Probe a target with 0 < size < unit by the same aligned one-unit read (a short read at EOF is the answer), and an empty target by an aligned one-unit write of zeros at offset 0 followed by setEof(0), which leaves it exactly as found. Extend the seam with a marker that refuses the first unbuffered write (and read) at offset 0 with 87; vectors: absent target, empty target, 100-byte target under conv=notrunc (bytes preserved) all fall back, exit 0, notice and buffered=1."

[[slice]]
id    = "s24"
title = "Wiring W5: a device opened by path is told volume from disk by the volume-extents ioctl, not by its partition offset"
state = "done"
gate  = "tests/host/device_e2e.ps1"
body  = "Wiring audit W5 (kind 1). openDevice classifies an unhinted path with isWholeDisk (src/windd/win32device.nim#L102, #L134): partition info starting at 0 and spanning the length. A superfloppy volume (no partition table) spelled \\\\.\\X: satisfies it, is labelled disk and skips FSCTL_ALLOW_EXTENDED_DASD_IO, so its trailing sectors are unreadable. Decide as a pure decision over (hint, cdrom, extentsAnswered, wholeDiskLayout) with a unit truth table, calling a device a disk only on positive evidence because the mistakes cost differently (a disk taken for a volume costs one FSCTL that fails harmlessly; a volume taken for a disk loses its trailing sectors, exit 3): a hint wins; else cdrom; else IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS answered (by the volume stack, refused by a disk) is a volume; else a whole-disk partition layout (partition info starting at 0 and spanning the length) is a disk; else, with neither signal (a container's overlay C:), a volume; host vectors: the fixture volume via \\\\?\\GLOBALROOT\\Device\\HarddiskVolumeN traces kind=volume, the fixture disk via \\\\?\\GLOBALROOT\\Device\\HarddiskN\\Partition0 traces kind=disk, both byte-exact."

[[slice]]
id    = "s25"
title = "Wiring W6: skip past EOF warns; the flush trace follows the real flush and runs on exit 3; the source open line survives a target open failure"
state = "done"
gate  = "tests/e2e/t_operands.nim"
body  = "Wiring audit W6. (a) Kind 3: the grammar says skip past EOF warns; no warning exists (src/windd/plan.nim#L55, src/windd/cli.nim after plan). Warn under GNU's condition (past the end, not at it) with exit 0 and `0+0 records`, in windd's own wording naming the skip, the source and its length (compat for what scripts parse, windd's style for human-facing text), and assert it in the s12 vector at tests/e2e/t_operands.nim#L217. (b) Kind 7: `flush role=dst` is traced before dst.flush() (src/windd/cli.nim#L188-L189), so removing the flush keeps the s12 gate green; emit the line from Win32File.flush after FlushFileBuffers succeeds and amend the mutation row to what the gate observes. (c) Kind 2: conv=fsync/fdatasync is skipped on exit 3 (src/windd/cli.nim#L186 elif); flush whenever the target was opened (GNU synchronize_output runs after dd_copy whatever its status; verify against coreutils src/dd.c). (d) Kind 2: trace(srcOpen) runs after the target open's exit-2 returns (src/windd/cli.nim#L142-L152); write it as soon as the source is open and assert it on an exit-2 target vector in t_errors.nim."

[[slice]]
id    = "s26"
title = "Wiring W7: endpoint caps are enforced, the exit-code policy is a pure function, list names a failed device-descriptor query, and the Modules sketch matches the code"
state = "done"
gate  = "tests/unit/t_engine_aligned.nim"
body  = "Wiring audit W7. (a) Kind 5: cRead/cWrite are produced by every endpoint (src/windd/win32file.nim#L135, src/windd/win32device.nim#L166, src/windd/memendpoint.nim#L29) and read by nothing (only cResize, src/windd/engine.nim#L37); the engine refuses a source without cRead and a target without cWrite as error values (unit vectors: Null as source, a read-only Mem as target). (b) Kind 3: errors.exitCode(outcome) is declared in the RFC Modules block and missing; the policy is inline at src/windd/cli.nim#L190-L204. Make it pure with a unit truth table (3 beats 4, flush failure is 3) and have cli use it. (c) Kind 2: describeDisk records the failing step for open and geometry but not for the device-descriptor query (src/windd/win32inventory.nim#L98); set problem there. (d) Kind 7: amend the RFC Modules block to the landed shape (Observer closure in engine.nim, classify in spelling.nim with cli dispatching openFile/openDevice, enumerate in win32inventory.nim, plan(PlanRequest, ...), buffered state on Win32File) and the s1 row (--passL, not {.link.})."

[[slice]]
id    = "s27"
title = "Re-audit follow-ups, container side: a flush failure reaches exit 3 end to end, the file-path probe denial carries no hint, list keeps size beside a problem, and the mutation table and Trace contract match the code"
state = "done"
gate  = "tests/e2e/t_operands.nim"
body  = "Wiring re-audit at bf9981e (lenses A and B). (a) The s12 mutation row is half false: deleting the flushFileBuffers call (src/windd/win32file.nim#L215-L216) keeps the `flush role=dst` trace (#L217) and the gate green, and errors.exitCode's flushFailed arm (src/windd/errors.nim#L23-L28) is proven only by the unit truth table. Add a `.flushfail.` target marker to the winddNobufSeam build that makes Win32File.flush fail as FlushFileBuffers would; an e2e vector asserts exit 3, the flush error message and no `flush role=dst`; and a vector that combines a stop with an error proves 3 beats 4 if one can be produced, otherwise say why not. (b) isDeviceEndpoint's false side (src/windd/cli.nim#L31) is unasserted: tests/e2e/t_errors.nim#L270 denies RD, which the zero-access probe survives. Add a vector whose file-path probe fails with error 5 and assert `(error 5)`, `opening source` and no elevation hint. (c) No render vector has a disk with size > 0 and a problem (tests/unit/t_inventory_render.nim#L266-L274); add one pinning that size and sectors survive beside the `!` line (the state s26 made reachable at src/windd/win32inventory.nim#L105-L109). (d) The mutation table (docs/rfc/0001-copy-engine.md, Mutation table) lacks rows for s20, s22, s23, s24, s25 and s26 though each measured or names a gate; add them, and reword the flush row to what (a) makes true. (e) Kind 7 doc: Geometry.maxTransfer is commented `int.high for files` in the Modules block but files cap at the DWORD bound rounded to the unit (src/windd/win32file.nim#L145-L146); the Trace contract omits the `probe role= kind= devtype=` line (src/windd/trace.nim#L11-L22) and `kind=null` (src/windd/cli.nim#L148). (f) Nits: elevationHint's spacing (src/windd/errors.nim#L30), the `accepted no-ops` suite name at tests/e2e/t_operands.nim#L336 now that s22 made direct flags meaningful, MemEndpoint.flush not tracing while NullEndpoint.flush does (src/windd/memendpoint.nim#L97)."

[[slice]]
id    = "s28"
title = "Re-audit follow-ups, host side: the device open line names its classification evidence, and a denied device target probe carries the hint"
state = "done"
gate  = "tests/host/device_e2e.ps1"
body  = "Wiring re-audit at bf9981e (lens A). (a) Removing the extents signal alone stays green on the host because the layout test covers for it; only the unit superfloppy row (tests/unit/t_devicecap.nim#L43) catches it. Record which signal decided the kind on the device open line (`evidence=hint|cdrom|extents|layout|none`, from deviceKind's inputs at src/windd/win32device.nim#L156-L159) and assert `extents` on the GLOBALROOT volume vector (tests/host/device_e2e.ps1#L270) and `layout` on Partition0 (#L277), so the s24 mutation is a standing assertion. Add the key to the RFC Trace contract. (b) The target-side complainProbe (src/windd/cli.nim#L103) has no host vector: tests/host/unelevated_errors.ps1 runs only `if=` spellings. Add a demoted `of=` device vector asserting exit 2 and the hint, distinct from the exit-1 RFC-0002 refusal that a successful probe produces. (c) isDeviceEndpoint's false side (src/windd/cli.nim#L31) cannot be killed in the container, whose token is elevated so the hint is suppressed whatever the spelling (s27, tests/e2e/t_errors.nim): in unelevated_errors.ps1, a demoted copy from a file whose ACL denies SYNCHRONIZE (S) to the demoted user fails the zero-access probe with error 5; assert exit 2, `(error 5)` and no hint, and measure it red with `true` passed for isDeviceEndpoint."

[[task]]
id    = "t1"
title = "Run tests/host/*.ps1 once on a local elevated shell against the container-built windd.exe"
owner = "corey"
state = "done"
body  = "The definition of done names a local elevated run as well as the windows-2025 workflow. The host shell this work ran in is not elevated and Windows sudo is disabled."
reason = "Local elevated run at 1c19fd0 on 2026-10-31 (UAC approved by Corey): all 10 host gates passed against the container-built windd.exe, demoted vectors under token=localuser."

[[task]]
id    = "t2"
title = "Review the s15 amendment to the Listing section (6bbaee4)"
owner = "corey"
state = "done"
body  = "Volumes whose zero-access open is denied are mapped through the object namespace; the RFC Listing section was amended to say so during s15."
reason = "Reviewed and accepted by Corey on 2026-10-31, with the Listing text tightened; spanned and dynamic coverage is tracked in a GitHub issue."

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
reason   = "Corey picked option C. Consequence: windd needs a GitHub remote and a windows-latest workflow running tests/host/*.ps1 before the host gates count as green; remote created 2026-10-26 (github.com/coreyleavitt/windd, private, Apache-2.0). Round 2 pins the runner to windows-2025 (the image is ltsc2025; hosted runners have process isolation only) and puts the workflow on slice s9."

[[decision]]
id       = "d3"
title    = "Round 2: one Endpoint type with start/finish I/O, target-aligned transfers, GNU truncate-before-write, device sources before the operand grammar"
state    = "settled"
date     = 2026-10-26
reason   = "Round 2 (depth, breadth, design, feasibility, liveness) found each of these to have a clear best answer: the Source/Sink split could not serve RMW merge or 0004 verify without a second object per handle; a blocking readAt froze out 0003; a single-offset Transfer could not express a shifted copy; deferring EOF to the end left stale bytes after exit 3/4; and the device half of the load-bearing property sat behind four slices that do not feed it. Rejected: preallocating the target (a throughput concern for 0003), a range-list plan for 0005 (no 0001 producer), an Observer that carries bytes before 0004 reads them."

[[item]]
id       = "device-e2e-home"
title    = "Where does the elevated device E2E run?"
question = "Device reads need administrator rights and an attached virtual disk, which the Windows container cannot provide. Where do the host gates run?"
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

[[audit]]
id = "wiring-1"
closes = "wiring"
verdict = "proven"
at = "fc4a7d98469dc1eae9576b4dfdf0702329e92cf6"
owner = "corey"
date = 2026-10-27
reason = "Re-audit at bf9981e (two lenses): W1-W7 closed, each with an assertion that goes red without its wiring; follow-ups s27 (flush-failure seam to exit 3, mutation rows, Trace/Modules doc) and s28 (evidence= on the device open line pinned by device_e2e, demoted of= hint and S-denied no-hint vectors) landed. Load-bearing property traced from windd.exe: file->file in the container (t_copy_aligned, mode bit 0x8 on both handles), vol:X and disk:N->file on the host (device_e2e SHA-256 vs VHD bytes, both handles decoded). Host run 40478175416 green at fc4a7d9: 24 container files, all seven host gates."

[[audit]]
id = "review-1"
closes = "review"
verdict = "pending"
at = "b4d3c91759d2dedc5abd74871c82842f779555d6"
owner = "corey"
date = 2026-10-27
reason = "stage 4 opens after wiring proven at fc4a7d9: s0-s28 landed, surface cb82218..b4d3c91"
ledger = "0001-review"

[[audit]]
id = "review-2"
closes = "review"
verdict = "floor"
at = "b0ff1a7ba4be9290d6e7e943fcaa93ea381170fa"
owner = "corey"
date = 2026-10-31
reason = "Five rounds. No open Critical, High or Medium. F95-F98 design findings deferred to RFC-0007 by Corey at the round 4 checkpoint; Lows deferred. Round 5 verify-only clean; container 44/44 and host run 41176011838 at b0ff1a7."
ledger = "0001-review"

[[audit]]
id = "review-3"
closes = "review"
verdict = "floor"
at = "1c19fd01c6ec35a33351828cc5ba030200a273d0"
owner = "corey"
date = 2026-10-31
reason = "Six rounds. No finding open: 105 fixed, F31 and F95-F98 deferred to RFC-0007, F49 to RFC-0005, 3 refuted, F37 and F84 wontfix. Container 53/53 and host run 41232301636 at 1c19fd0."
ledger = "0001-review"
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
  byte-exact schedule of self-describing, sector-aligned transfers;
- one `Endpoint` interface with positional, aligned, start/finish I/O, and
  Win32 file, Win32 device, memory and null implementations;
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
GNU dd would (preserved under `conv=notrunc`; otherwise bytes below `dstOff`
preserved and the file ending at `dstOff + len`). Every transfer on an
endpoint whose filesystem supports it is unbuffered, verified by reading the
handle's mode back from the kernel, not by windd's own report.**

s3 produces this end to end for aligned file-to-file copies and s5 extends it
to unaligned edges. s8 completes it for device sources. The slices are
ordered so the device half arrives as soon as its prerequisites exist (the
classifier, s6, and the fixture, s7), ahead of the operand grammar, progress
and inventory, which do not feed it. Each step is proven through the real
executable.

## Modules

Decisions live in a pure planner. The engine executes a schedule and has no
policy of its own. Errors are values throughout (`results`, vendored from
status-im/nim-results under `src/vendor/`, since the build container has no
nimble); nothing in the copy path raises.

```nim
# operands.nim  pure: argv -> Operands, or a usage error
proc parse(args: openArray[string]): Result[Operands, UsageError]

# endpoint.nim  one interface for every endpoint
type
  Cap = enum cRead, cWrite, cResize      # cResize: setEof is meaningful
  Geometry = object
    length: Option[int64]                # none for nul
    unit: int                            # logical sector size, power of two
    maxTransfer: int                     # adapter limit; files: largest unit multiple within a DWORD; Null: int.high
  Identity = object                      # identity.nim; which data an endpoint is
    case kind: IdKind                    # idNotApplicable (device, nul; the default),
    of idUnverifiable: discard           #   idUnverifiable (a file no query could identify),
    of idKnown: file: FileIdentity       #   idKnown (volume serial, file id, stream, source)
  EndpointInfo = object                  # what the planner is given for each side
    geo: Geometry
    caps: set[Cap]
    identity: Identity
  Waitable = distinct pointer            # what an executor waits on: an event handle
  Started = enum stDone, stPending       # stDone: settled inside start
  IoState = enum ioIdle, ioPending, ioSettled
  Io = ref object of RootObj             # a reusable record; adapters add OVERLAPPED and event
    off: int64                           # set by every start
    len: int
    buf: ptr UncheckedArray[byte]  # into an AlignedBuf the caller owns
    kind: IoKind
    state: IoState
    wake: Waitable                       # consulted only when start returned stPending
    res: Result[int, WinddError]         # valid once settled
  OpenInfo = object                      # everything an endpoint is: ONE value, set once at open
    role: Role
    spelling: string                     # the operand as typed; what `open` traces
    kind: EndpointKind                   # ekFile, ekDisk, ekVolume, ekCdrom, ekNull
    geo: Geometry
    caps: set[Cap]
    identity: Identity                   # its source names `id=`
    mode, attrs: uint32
    buffered: bool
    bufferedWhy: string
    evidence: Option[Evidence]           # devices only
  Endpoint = ref object of RootObj
    facts: OpenInfo                      # the only home of those facts; role, spelling, geo,
                                         # caps, identity are accessor templates over it
proc info(e: Endpoint): EndpointInfo
# The interface is total: Nim cannot force an override at compile time, so no
# base method crashes. newIo returns a plain Io, start settles the record with
# a typed "not implemented" WinddError, and setEof and flush return one; a
# forgotten override is a reported error, and the planner's cap check refuses
# first. Every base method is {.base, raises: [], gcsafe.} (an override that
# raises is a compile error), and a decorator never subclasses Io: it returns
# inner.newIo() and keeps its own per-record state beside it.
method newIo(e: Endpoint): Result[Io, WinddError] {.base.}   # a record, made once; failing (the event) is opAlloc, exit 2
method start(e: Endpoint; io: Io; kind: IoKind; off: int64; len: int;
             buf: ptr UncheckedArray[byte]): Started {.base.}  # re-arms io and issues; never blocks
method poll(e: Endpoint; io: Io): bool {.base.}         # completed? never blocks; true for stDone
method finish(e: Endpoint; io: Io): Result[int, WinddError] {.base.}  # waits, settles; idempotent once settled
method cancel(e: Endpoint; io: Io) {.base.}             # abandon; the record still needs its finish (995)
method setEof(e: Endpoint; n: int64): Result[void, WinddError] {.base.}
method flush(e: Endpoint): Result[void, WinddError] {.base.}
# baseMethods (endpoint.nim) lists the methods above; a decorator must override each
# (t_faultmethods.nim pins it). There is no `describe`: the trace line is openLine(e.facts).
# win32io.nim   waitAny(wakes: openArray[Waitable]; ms): int   WaitForMultipleObjects, at most 64
# trace.nim: pure line formatters (openLine formats an OpenInfo) and a Tracer,
# made once per run by cli, which reads WINDD_TRACE once and owns every trace
# line: probe, open (from the endpoint's facts), xfer and flush. Endpoints never trace.
# win32file.openOnce composes small steps (open the handle, verify it is a
# file and the probed one, read handle info, choose the unit, probe unbuffered
# I/O), each failing with a typed OpenFailure (error plus phase) that the open
# reads to decide the buffered fallback.
# OverlappedEndpoint (win32io.nim) owns the overlapped handle and implements
# newIo/start/poll/finish/cancel once; Win32File (in win32file.nim) and
# Win32Device (win32device.nim; cRead only in 0001) inherit it and add only
# open (which builds the endpoint once, with its facts) and (file) setEof/flush.
# NullEndpoint ({cWrite})
# (nullendpoint.nim). MemEndpoint is a test fixture (tests/support), not
# linked into the exe.
# Test-build faults: seam.nim wires faults.nim, which exists only under
# -d:winddNobufSeam (built to bin\seam\windd.exe). The markers in an operand
# are parsed once into a FaultSpec; open-time faults go through win32file's
# OpenHooks, run-time faults (mid-copy, flush, ioref) are a FaultEndpoint
# decorator, and allocation failure is the engine's BufAlloc. The decorator
# shares the wrapped endpoint's one facts value (nothing to list, so nothing
# can be dropped), overrides every base method, and settles an injected error
# into the record, keeping finish idempotent.
# spelling.nim  pure
proc classify(spelling: string): Result[EndpointSpec, Refusal]
# admit.nim     pure: which opener runs for an operand, or the one canonical refusal
type SrcRoute = enum srFile, srDevice    # one route type per role: no impossible arm
type DstRoute = enum dsFile, dsNull
proc admitSource(spelling: string; probed: ObjectKind): Result[SrcRoute, Refusal]
proc admitTarget(spelling: string; probed: ObjectKind): Result[DstRoute, Refusal]
proc refusedBySpelling(hint: Hint): bool  # disk:/vol: target: refused by deviceTargetRefusal(spelling), no probe result consulted
# admitTarget and deviceTargetRefusal are the only places a device target is refused. Ordering contract
# (pinned by t_endpoints): a disk:/vol: target is refused before the source is
# probed, so a device-target refusal (exit 1) precedes any source error; the
# target is still probed with zero access for its `probe role=dst` trace line.
# cli.nim probes each operand once, admits, then dispatches; there is no single open()
# openplan.nim (pure) decides how a file is opened: sourcePlan(), and
# targetPlan(disposition, pin) with pin a TargetPin = absent | identified(id) |
# unidentified, built from the probe by targetPin; targetPlan refuses an
# unidentified file (a refusal, sbRefused) unless the disposition is conv=excl.
proc openSourceFile(path, spelling: string; ...): Result[Win32File, Setback]
proc openTargetFile(path, spelling: string; pin: TargetPin; ...): Result[Win32File, Setback]
proc openDevice(path, spelling: string; ...): Result[Win32Device, WinddError]

# plan.nim  the deep pure core
type
  Transfer = object                # self-describing; no state between transfers
    dstOff: int64                  # aligned target window
    len: int
    srcOff: int64                  # aligned source window
    srcLen: int                    # covers srcSkip + payload; a multiple of the source
                                   # unit; never past the source's own unit-rounded end
    srcSkip: int                   # payload starts at buf[srcSkip]
    dstSkip: int                   # payload starts at window byte dstSkip (first window only)
    headMerge, tailMerge: int      # bytes kept from the target's existing sectors
    payload: int                   # bytes copied; the rest of the window is zero
    targetReads: seq[TargetRead]   # 0-2 reads of kept target sectors (one when head and tail share a unit)
  TargetRead = object
    at, len: int                   # window offset and length (one unit)
    need: int                      # the least that must come back
  PlanRequest = object             # operands.toPlanRequest(Operands)
    srcOff, dstOff: int64
    count: Option[int64]
    transferSize: int              # 0 = the default (1 MiB)
    notrunc: bool
  CopyPlan = object
    srcOff, dstOff, len: int64     # byte-exact
    oldLen: int64                  # the target's length at plan time
    unit: int                      # max(src.unit, dst.unit)
    srcEnd: int64                  # source length rounded up to its own unit (int64.high: none)
    needsTargetRead: bool          # some transfer keeps target bytes; from three windows
    needsStage: bool               # some source read is staged; the engine allocates the stage only then
    transfer: int                  # multiple of unit, <= both maxTransfers
    notrunc: bool
    truncateTo: Option[int64]      # applied before the first write
proc plan(r: PlanRequest; src, dst: EndpointInfo): Result[CopyPlan, Refusal]
# plan is the single decision point for every refusal (exit 1, nothing written):
# a file whose identity is unverifiable (either side), the source without
# cRead, the target without cWrite, a geometry that cannot carry the copy, the
# same file and overlap, and the target without cRead when a transfer merges.
# Role-specific refusals set Refusal.role so cli can append the spelling.
# identity.nim  pure: FileIdentity, Identity, sameFile (the common denominator of
#               the two providers: same source -> exact; mixed -> low 32 bits of
#               the serial and the index against the zero-extended FileId)
iterator transfers(p: CopyPlan): Transfer   # ascending srcOff and dstOff
proc compose(t: Transfer; window, stage: ptr UncheckedArray[byte])
# compose: pure window assembly after the reads (kept bytes, payload, zeros);
# the engine issues t.targetReads and the source read and does no merge arithmetic
proc finalEof(p: CopyPlan; confirmed: int64): int64

# outcome.nim   leaf: what a copy did, so summary.nim does not import the executor
type
  Outcome = object
    bytesIn, bytesOut: int64       # bytesOut = confirmed payload prefix
    stopped: bool                  # exit 4
    error: Option[WinddError]      # exit 3; takes precedence over stopped
# engine.nim  synchronous executor: start; finish; per transfer (re-exports Outcome)
type
  Observer = proc (dstOff: int64; payload: openArray[byte])
                  {.closure, raises: [], gcsafe.}
    # blockDone: once per transfer, in plan order, after the write is confirmed
    # and before the slot is reused; payload is window[dstSkip ..< dstSkip +
    # payload] as written, valid only during the call
proc copy(p: CopyPlan; src, dst: Endpoint; obs: Observer;
          stop: StopSignal; alloc: BufAlloc): Outcome
# StopSignal (stop.nim) is one value: the flag the loop polls and the event the
# read wait also wakes on; noStop() is the value for a caller with no interrupt.
# The drain rule: the engine makes its slots (window, stage, one record per
# endpoint) once, before any I/O, and has one exit. The transfer loop runs in a
# try/finally, so a normal end, an error, a stop and a Defect all pass through
# it: every pending record is cancelled (reads) or finished (writes are never
# cancelled) before any buffer or record is released, because the kernel holds
# pointers into both until the completion is consumed. After a stop (the flag,
# or the stop event waking the wait) nothing more is started: an issued write
# completes, an in-flight read is cancelled and finished, and its
# settlement is a stop, not an error (the engine cancelled it, so it knows). A record that cannot be made
# is an opAlloc error before any I/O.
# copy trusts its plan and checks no capability: plan() has refused a source
# without cRead, a target without cWrite, and a target without cRead when a
# transfer merges (NullEndpoint's oldLen is 0, so nothing merges on it).
# The window and stage come from an injected `alloc: BufAlloc = newAlignedBuf`
# (alignedbuf.nim; AlignedBuf is a ref, newAlignedBuf returns Result[AlignedBuf,
# uint32] carrying the VirtualAlloc code). A failure is an error value of op
# opAlloc, before any I/O: nothing written, the target not even truncated.
# progress.nim  pure fold over samples; injected clock
# summary.nim   pure: Outcome + ibs/obs -> GNU three-line summary (record math here)
# inventory.nim pure model and render(...): string
# win32inventory.nim  enumerate(): Result[Inventory, ListFailure] (I/O; a listing
#               has no source, target or offset, so its failure is inventory.nim's
#               ListFailure, not a WinddError). It does not import win32device.
# devdesc.nim   pure: the kernel descriptor decoders and the one device-type
#               table. Each parser takes (buf, returned) and reports a field the
#               driver did not return as absent (Option), never 0; an absent
#               transfer limit is unknown, as for a failed query (the DWORD
#               bound). deviceTypeClass: pipe, null, cdrom, storage, char.
# win32error.nim  Win32 code -> WinddError (win32Error), processIsElevated, and
#               openFailure (the open error plus the elevation hint decision)
# win32handle.nim  what the kernel says about an open handle, asked once per
#               handle for both adapters: queryHandleInfo(h, role, spelling,
#               kind) -> mode (FileModeInformation), attrs, size (files),
#               identity (files; idNotApplicable for a device); queryIdentity
#               (FileIdInfo else the by-handle index, plus the stream). The
#               decoding that can be pure is identity.nim's (streamOf,
#               indexIdentity). probe.nim classifies with them; it holds no
#               identity helpers.
# devquery.nim  I/O: ioctl (Result[int, uint32]: the bytes returned, or the
#               code at the call), sectorSize, adapterMaxTransfer. Shared by
#               win32device, win32inventory.
# win32device.nim  DeviceKind (what the device is: disk, volume, cdrom) is
#               distinct from spelling.Hint (what the operand claimed, hkPath
#               claiming nothing); deviceKind(hint, ...) takes the Hint.
# errors.nim    WinddError value (the copy path's only error type);
type ExitClass = enum ecOk, ecUsage, ecOpen, ecCopy, ecStopped
proc exitCode(c: ExitClass): int          # the only place an exit number appears
proc failureClass(e: WinddError): ExitClass
#               opOpen or opAlloc -> ecOpen (2); any other -> ecCopy (3).
#               A function of the value: no stop flag is read. A stop or a
#               refusal is not an error value: setback.classOf gives
#               sbStopped -> ecStopped (4) and sbRefused -> ecUsage (1).
proc copyClass(copyErr, flushErr: Option[WinddError]; earlyEnd: bool): ExitClass
#               the copy error's class; else the flush error's (a failed flush
#               -> ecCopy beats an interrupt); else earlyEnd -> ecStopped (4);
#               else ecOk
# cli.nim       the only module that prints or exits
```

Every data handle is opened `FILE_FLAG_OVERLAPPED`, and each `Io` record owns
a manual-reset event (auto-reset would be consumed by a multi-wait and hang
`GetOverlappedResult`). `Win32File.start` re-arms the record and issues
`ReadFile`/`WriteFile` with its `OVERLAPPED` (`stPending` on
`ERROR_IO_PENDING`, `stDone` otherwise), `poll` reads the status word,
`finish` is `GetOverlappedResult(bWait = TRUE)`, and `cancel` is `CancelIoEx`.
This RFC's engine runs one transfer at a time (depth 1: one slot plus the
stage; a staged source read overlaps the target's merge reads), `start` then `finish`;
RFC-0003's executor keeps N records in flight and waits with `waitAny` on
their `wake` handles, over the same adapter. Mem and Null complete inside
`start` (`stDone`, `wake` nil).

Why this shape serves the series without reshaping:

- **0002** gives `Win32Device` `cWrite` behind its locks and deletes one
  refusal: the device-target refusal in `admit.nim`, whose guard until then is
  the planner's cWrite check (a device endpoint without `cWrite` is refused as
  a target by `plan`, exit 1). No engine code changes.
- **0003** replaces only the executor: it keeps N `Io` records in flight
  over the same `transfers(p)` schedule, waits on their handles, and issues
  writes in plan order. A transfer with a merge is a barrier for its sector.
  s2's throwaway out-of-order test proves the interface carries this before
  it freezes.
- **0004** reads the payload view `blockDone` already carries (exactly
  `window[dstSkip ..< dstSkip + payload]`: no discarded head, no merged or
  zeroed bytes) as its hash's first reader. Verify is a plan over the
  target into `NullEndpoint`, reading through the same `Win32File`.
- **0005** wraps an `Endpoint`: `finish` that sees a read error re-issues
  the transfer as `len / unit` sector reads on the inner endpoint, at QD 1.
  Resuming from a map widens `plan` to a range list then, not now.
- **0006** adds sequential endpoints with `unit = 1` and `length = none`,
  where the edge arithmetic degenerates to plain copies.

## Design

### Toolchain

Builds and every non-device gate run in a Windows container built
`FROM ghcr.io/coreyleavitt/nim:2.2.10-windows` (patched Nim 2.2.10, MSVC),
driven by `dev.ps1`. Windows containers need Docker Desktop in
Windows-containers mode; podman cannot run them. Container tests put their
temp files on the container's own scratch disk, never the `C:\app` bind
mount. Under Hyper-V isolation that mount is served over VSMB, whose
unbuffered-I/O behaviour differs from NTFS, so tests there would not be
representative. The environment probe before s0 records what each
filesystem actually does.

The exe links the CRT statically (`/MT`, Nim's MSVC default) and embeds a
manifest (`asInvoker`, `longPathAware`, UTF-8 active code page) and a
`VERSIONINFO` built by `rc.exe`, linked with `/MANIFEST:NO` so the linker
does not add a second manifest (s1). Arguments come from `GetCommandLineW` +
`CommandLineToArgvW`, so Unicode paths are exact and quoting follows the
Windows rule (s12). Win32 declarations are direct `importc` in
`src/windd/win32.nim`; `ntdll` functions are imported with `dynlib`.

Supported: Windows 10 1809+ / Server 2019+, x64. ARM64 and signed
distribution are out of scope for this RFC. Host gates run on a local
elevated shell and on GitHub `windows-2025` (s9).

### Endpoints

| Spelling | Kind | Notes |
|---|---|---|
| `\\.\PhysicalDriveN`, `disk:N` | physical disk | source only in 0001 |
| `\\.\X:`, `vol:X`, `vol:X:`, `vol:{GUID}`, `\\?\Volume{GUID}` | volume | source only in 0001 |
| `nul` (any form `GetFullPathNameW` maps to `\\.\nul`) | null | the read-benchmark idiom |
| `-` | stream | refused, names RFC-0006 |
| bare `X:` | refused | drive-relative path on Win32; message suggests `vol:X` |
| anything else | probed | see below |

Classification of a target never relies on the spelling alone. Every target
is first opened with zero access and its device type read with
`NtQueryVolumeInformationFile(FileFsDeviceInformation)`; a file must also
answer `GetFinalPathNameByHandleW`. A disk, volume or CD-ROM device is
refused before any handle with write access exists, so
`\\.\GLOBALROOT\Device\Harddisk0\DR0` and a symlink to `\??\PhysicalDrive0`
are refused like `disk:0`. The rule and its evidence are in
`docs/research/0001-endpoint-classification.md`. Character devices and pipes
are refused (0006).
Sources go through the same probe, so `\\.\CdRom0` is a read-only device
source with its own unit, not an accidental file.

Paths are made absolute with `GetFullPathNameW` and always given the `\\?\`
(or `\\?\UNC\`) prefix, so behaviour does not depend on path length and
`con.img` or `com1` are ordinary files.

**Opening.** `open` never truncates. Truncation happens only after the plan
succeeded (see "The plan"), so a refusal (same file, overlap, device target)
leaves the target's contents untouched. The open itself still happens before
the plan, as the plan needs the opened target's length and identity: a missing
target is created empty (as GNU dd does before it fails), and the write probe
of an empty target may update its modification time, never its
contents. A device target is refused by its probe, before any write handle
exists. The source is opened before the target.

| Operand | Target disposition |
|---|---|
| (default), `conv=notrunc` | `CREATE_NEW` where the probe saw the target absent, `OPEN_EXISTING` where it saw a file |
| `conv=excl` | `CREATE_NEW` (exists: exit 2) |
| `conv=nocreat` | `OPEN_EXISTING` (absent: exit 2) |

The open is pinned to what the probe saw. A target the probe found absent
is opened `CREATE_NEW` without following a reparse point at the leaf, so
anything that has appeared since (a file, a junction, a symlink) is "target
changed" (exit 1) and nothing is written through it. A target the probe found
as a file is opened `OPEN_EXISTING` (a deletion since is "target changed", not
a silent recreation) and must be the very file the probe saw (the identity
compare also catches a symlink swapped in at the leaf); a probe that saw a file but could not read its
identity leaves nothing to check the open against, so that target is refused
(exit 1, nothing written) with the reason, as a refusal and not as "target
changed", since nothing changed; `conv=excl` is exempt, because `CREATE_NEW`
never adopts an existing file and so collides with it (exit 2) whatever its
identity, and creates the file if the probed one was deleted since. A new
stream named through a symbolic link or junction (`of=link:s`) is refused
(exit 1) rather than made on the link object itself. A provider that answers neither identity query (some SMB and WebDAV
shares) therefore cannot be a copy's target at all: an existing file is refused
at the open, and a file created there is refused by the planner (same-file
cannot be checked). The refusal is deliberate and there is no flag to waive it. The buffered reopen of a target this run opened or created is pinned
to the identity of the handle this run opened, so a swap between the two
opens is still "target changed". The decision is a pure function of the role,
the conv= disposition and what the probe saw (`openPlan`), which the file
endpoint executes. A symbolic link or junction at an `of=` leaf whose target
does not exist is refused by design, not created through: the probe sees the
target absent, and the message says the target is a link to nothing (exit 1,
as for any refused target).

Sharing: a file source opens with `FILE_SHARE_READ | FILE_SHARE_WRITE |
FILE_SHARE_DELETE`, like dd, which never blocks other processes; a file
target with `FILE_SHARE_READ` only, so no other writer can interleave.
Devices open with `FILE_SHARE_READ | FILE_SHARE_WRITE`. Directory and
read-only targets are refused with their own messages rather than the
access-denied text that would suggest elevation.

**Devices.** Length comes from `IOCTL_DISK_GET_LENGTH_INFO`; unit from
`StorageAccessAlignmentProperty`, falling back to the geometry's
`BytesPerSector` where a USB bridge does not implement it; the transfer cap
from `min(MaximumTransferLength, MaximumPhysicalPages * page size)`. Volume
handles issue `FSCTL_ALLOW_EXTENDED_DASD_IO` so the trailing sectors are
readable. Imaging a mounted volume gives a crash-consistent-at-best snapshot.
That is stated in `--help`; VSS snapshots are out of scope.

**Files.** The unit comes from `FILE_STORAGE_INFO.LogicalBytesPerSector`
(`FileStorageInfo`) on the opened handle, not from a root path, so mount points
and UNC paths work. It is validated like a device's unit (a power of two from
512 to 64 KiB). A filesystem that rejects the query or reports no usable unit
has given no unit for unbuffered I/O: that is a refusal of the unbuffered path
and takes the same fallback (s19) or, under `iflag=direct` / `oflag=direct`,
the same exit 2 (s22). A buffered handle has no alignment requirement, so it
does not depend on the query: where the query failed it uses unit 512, the
smallest logical sector any device reports, which keeps `bs=` multiples and
the planner's arithmetic the same whichever path a filesystem took. The size
and basic-information queries do not depend on buffering, so their failure is
an ordinary open failure and never a fallback. Each handle is asked its
mode, attributes, size and identity once (`queryHandleInfo`), and the
target-changed check compares the full identity with `sameFile`: the probe
and the write handle are two opens of one path, and `sameFile` is exact for
ids of one source and compares only what both sources can say across
sources, stream included. Identity is
`FileIdInfo` (volume serial and 128-bit id), falling back to
`GetFileInformationByHandle` on filesystems without it (FAT, exFAT), plus the
stream name, so `f` and `f:backup` are different files.

### The plan

`plan` works in bytes. `skip` and `count` are in `ibs` units and `seek` in
`obs` units (`bs` sets both), unless the `_bytes` flags say otherwise. The
transfer size is a multiple of `unit`: `max(ibs, obs, 1 MiB)` rounded up,
capped by both endpoints' `maxTransfer`, overridable with `--transfer-size`
(also capped; the trace records the size used). So `bs=4M` gets 4 MiB I/O as
muscle memory expects, while the default `bs=512` still copies in 1 MiB
transfers. RFC-0003 tunes it. `unit = max(src.unit, dst.unit)` covers
512e-to-4Kn copies.

**Transfers are target-aligned windows.** Each `Transfer` names an aligned
target window and the aligned source window that covers its payload. When
`srcOff mod unit` and `dstOff mod unit` differ, the source window is one unit
longer and `srcSkip` says where the payload starts; the engine stages through
a second aligned buffer. The source read never extends past the source's own
unit-rounded end (a device of 512-byte sectors copied to a 4K-unit target is
not read past its last sector); the window beyond the bytes read is zero. Every transfer carries everything needed to execute
it, so none depends on state left by another. That is what lets RFC-0003
issue them N deep and RFC-0005 re-issue one alone.

Edges are decided by `plan`, which knows the target's current length:

- A source head that is not aligned is covered by the source window and
  skipped by `srcSkip`. This works on devices too, so a misaligned device
  `skip` is not refused.
- `headMerge` and `tailMerge` count the bytes of the first and last target
  sector that already hold data the operands keep. `targetReads` lists those
  reads (offset, one unit, and the minimum bytes that must come back); the
  engine issues them before the window is written and `compose` assembles the
  window, so the engine does no merge arithmetic. Every other byte of the window that is
  not payload is zero, never the previous buffer's contents. A target
  shorter than `dstOff` yields a smaller merge, not a short-read special
  case.
- One rule for every read: it must return exactly the bytes requested. A
  source read that returns fewer is the error "source shorter than planned
  (changed during the copy?)".

**Length of the target**, matching GNU dd (`ftruncate(seek * obs)` at open,
writes extend the file):

- Truncate mode (the default): after planning and before the first write,
  `setEof(dstOff)`. Bytes below `dstOff` are kept; a shorter target is
  extended with zeros. GNU truncates to `seek * obs` even when `count=0`.
- `conv=notrunc`: no truncation.
- On every exit path (0, 3, 4) the engine sets the final length from the
  confirmed prefix: `dstOff + bytesOut` when truncating,
  `max(oldLen, dstOff + bytesOut)` under notrunc. This undoes the extension a
  full-sector tail write causes, and it makes the target after an error or an
  interrupt exactly the confirmed prefix. The failed transfer is not
  confirmed even if part of it reached the disk.

**Same file and overlap.** Identity is decided by `Identity` (the endpoint's
volume serial, file id and stream), so hardlinks and alternate spellings
count. `plan` compares by the common denominator of the two providers: ids of
one source are equal exactly; a `FileIdInfo` id and a file-index id are equal
when the low 32 bits of the serials match and the 64-bit index equals the
128-bit id with its upper half zero, so one file reached through providers
that answer differently is still refused. A device or `nul` is not
applicable, and is never the same file; a file whose identity no query could
establish is unverifiable and is refused (exit 1), because an unverifiable
same-file check must not silently pass. The same file is refused
unless `conv=notrunc`. With `notrunc`, overlapping ranges are refused when
`dstOff > srcOff`, because a forward copy would overwrite bytes not yet read.

**Unbuffered I/O everywhere it is supported.** Some redirectors and
third-party filesystems refuse `FILE_FLAG_NO_BUFFERING`. windd falls back to
buffered I/O for an endpoint only when the unbuffered open, or a one-sector
aligned probe right after it, fails with `ERROR_INVALID_PARAMETER` or
`ERROR_NOT_SUPPORTED`. A failure in the middle of the copy is never treated
as "unbuffered unsupported", because that is also what a wrong alignment
looks like, and absorbing it would hide the bug. The summary and the trace
name the buffered endpoint (s19). `iflag=direct` and `oflag=direct` forbid the
fallback for their endpoint, as GNU fails an O_DIRECT open the filesystem
refuses: the refusal is an open failure (exit 2) and nothing is written (s22).
The probe is a one-unit read for any endpoint holding data (a short read at
EOF is the answer), and for an empty or new target a one-unit write of zeros
followed by `setEof(0)`, which leaves it exactly as found (s23).
NTFS still routes compressed and EFS files
through the cache with the flag set, and `FileModeInformation` cannot show
that, so the trace also reports `FILE_ATTRIBUTE_COMPRESSED` and
`FILE_ATTRIBUTE_ENCRYPTED`; RFC-0004 must refuse to verify such files.

Seeking far past EOF on NTFS makes the filesystem zero `[VDL, offset)`
synchronously before the first byte is copied. GNU produces a hole there;
sparse output is RFC-0006.

### Operand grammar

| Accepted | Accepted, no effect (always true) | Refused, with the owning RFC |
|---|---|---|
| `if of bs ibs obs count skip seek` | `iflag=fullblock` | `conv=noerror`, `conv=sync` (0005) |
| `iflag=skip_bytes,count_bytes`, `oflag=seek_bytes` | `iflag=nocache`, `oflag=nocache` | `conv=sparse`, `if=-`/`of=-` (0006) |
| `conv=notrunc,excl,nocreat,fsync,fdatasync` | | `conv=ascii,ebcdic,ibm,block,unblock,lcase,ucase,swab` (out of scope) |
| `oflag=sync,dsync` (`FILE_FLAG_WRITE_THROUGH`) | | `oflag=append` (out of scope) |
| `iflag=direct`, `oflag=direct` (no buffered fallback for that endpoint, s22) | | |
| `status=progress,noxfer,none` | | anything else: usage error |
| `--help`, `--version`, `--transfer-size=` | | |

GNU semantics apply throughout: what a script can observe (exit codes, the summary and its record counts, when a warning fires) follows GNU, while diagnostic wording is windd's own and names what, where and the values. `bs` defaults to 512, like GNU, so
`count`/`skip` mean the same thing in existing scripts. `fsync` and
`fdatasync` both call `FlushFileBuffers` once at the end. Size suffixes
follow GNU (`c w b`, `K`/`KiB`=1024, `kB`=1000, `M MB G GB T`, `2x512`).
`skip` past EOF warns, reports `0+0 records`, and exits 0. `ibs != obs`
changes only the record accounting. Bare `windd` prints usage. A refusal says
what is unsupported in plain words and names the RFC that plans it, for
example "conv=noerror is not supported yet (planned: RFC-0005, rescue reads)".

### Listing

`windd list` uses zero-access handles, so it needs no elevation for disks and
for volumes with the default descriptor (see below for the rest). Size comes
from `IOCTL_DISK_GET_DRIVE_GEOMETRY_EX.DiskSize`, because `GET_LENGTH_INFO`
needs read access. A copy of a disk reads its length with
`GET_LENGTH_INFO` instead (it holds a read handle), so the two sources differ
by access, not by intent; they agree for disks (`DiskSize` is the disk's
whole length; the host list gate asserts the fixture's exact byte size, the
size the device copy gates image). Properties come from `IOCTL_STORAGE_QUERY_PROPERTY`
(device, alignment, adapter). Volumes are enumerated with `FindFirstVolumeW`,
mapped to disks with the two-call `IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS`
pattern (spanned volumes have several extents), and named by all their mount
points, so volumes without a letter appear too. Each row prints the exact
`disk:N` / `vol:X` spelling to paste into a copy.

Zero access is not quite zero: `CreateFileW` with `dwDesiredAccess = 0` asks
the kernel for `SYNCHRONIZE | FILE_READ_ATTRIBUTES`, which the I/O manager
checks against the volume device object's security descriptor. Fixed disks
and their volumes carry the default descriptor (World: execute, which grants
both), but a VHD attached without an explicit descriptor gives its volumes
the image file's ACL, so the volumes of a VHD an administrator mounted from
a protected folder refuse a standard user with error 5 (found by s15's CI
gate; the disk itself still opens). A volume that refuses the open, with this
or any other error, is mapped without opening it: `QueryDosDeviceW` of its `Volume{GUID}` link gives its device object, the
disk's `IOCTL_DISK_GET_DRIVE_LAYOUT_EX` gives every partition's offset and
length, and the `\Device\HarddiskN\PartitionM` links name the device object
of the volume on each partition; the join is pure (`extentsByPartition`).
That covers basic MBR and GPT volumes; a volume neither route maps is listed
in the unmapped section with the open error as its reason.

The two-call extents path (`ERROR_MORE_DATA`, then the sized buffer) is proven
only over injected replies: an implausible count, a count that keeps changing,
and the fallback's read failures are vectors in `t_inventory_render`. It stays
unproven on a real span, because a spanned volume needs a dynamic disk and
`convert dynamic` is refused on a file-backed VHD (Windows 11 build 26100 and
the windows-2025 runner: "The operation is not supported by the object").

```nim
type
  VolumeInfo = object
    guidPath: string
    mountPoints: seq[string]
    extents: seq[tuple[disk: int, off, len: int64]]
    problem: string              # the failing step, rendered ("" when none)
  Unreadable = object            # a disk interface with no number to list under
    name: string                 # the interface path
    problem: string
  DiskInfo = object
    number: int
    vendor, product, serial: string
    size: int64
    bus: BusType
    removable: bool
    logicalSector, physicalSector: Option[Unit]   # none when the device did not say
    maxTransfer: Option[TransferLimit]            # none when not read
    volumes: seq[VolumeInfo]
    problem: string              # the failing step, rendered ("" when none)
  Inventory = object
    disks: seq[DiskInfo]
    unmapped: seq[VolumeInfo]    # volumes with no known disk (failed or not on a disk)
    unreadable: seq[Unreadable]
```

RFC-0002's guards and self-destruct check reuse this inventory.

### Progress, errors, exit codes

Progress goes to stderr at most once per interval. It redraws with `\r` only
when stderr is a console, clipped to the console width, and prints whole
lines otherwise. Console output is written with `WriteConsoleW`; redirected
output is UTF-8. The final summary uses GNU's three-line form.

Errors are values carrying operation, endpoint, byte offset, Win32 code, and
`FormatMessageW` text (neutral language, trailing CRLF stripped), rendered
only by `cli`. An access-denied device open under a non-elevated token adds
"run from an elevated prompt".

| Exit | Meaning |
|---|---|
| 0 | success (including GNU's skip-past-EOF case) |
| 1 | usage error or planner refusal (unverifiable identity, same file, overlap, a missing capability, an unusable geometry); nothing was written |
| 2 | open, permission, sharing, `excl` or `nocreat` failure, a failed truncate of the target before the first transfer, or the transfer buffers cannot be allocated (`bs=4G` on a commit-limited machine): a failure to set up, before any byte moves (the truncate is `opTruncate`, in `setupOps`, so class 2; the final set-end after the loop is `opSetEof`, class 3) |
| 3 | I/O failure mid-copy; target is exactly the confirmed prefix |
| 4 | interrupted; target is exactly the confirmed prefix |

The handler is installed for a copy only (`runCli` asks for it in the copy
arm): `--help`, `--version` and `windd list` start no work a stop could cut
short, so they run, with the system's default Ctrl+C, even where the install
fails; a copy that cannot install it does not start (exit 2, nothing touched).
`SetConsoleCtrlHandler` needs no console, so a detached or redirected run
installs it.

Ctrl+C and Ctrl+Break set an atomic stop flag and a manual-reset stop event
(together one `StopSignal`). Ctrl+C stops opening and reading: while the main
thread is inside the cancellable region, the handler also calls
`CancelSynchronousIo` on it. The region is each blocking call of the pre-copy
phase on its own (a probe, the source open, the target open, a device query;
the write probe's unit write and restoring set-end are a shielded step inside
it); a report, a usage failure or a trace line is never inside it, so a press
cannot cancel a diagnostic. The CLI checks the stop before each such call and,
once it is set, makes no further call (exit 4, "interrupted before the copy
started; nothing was copied"), so a stop seen before the target open never
creates the target. One refusal is exempt: a device target by spelling
(`of=disk:N`, `of=vol:X`) is refused (exit 1) whenever the press lands, since
the spelling alone decides it; the trace-only probe of such a target is not made
once the stop is set and is not what the exit follows. The cancel is made under a lock the main thread takes to
leave the region, so it can never land after the region closed, and it is
repeated every 50 ms while the handler waits for the main thread, which
reaches a call that started after an earlier cancel (between a check and its
call, or after a shielded step ended). A blocked open, probe or query, the source open's read probe (an overlapped
read, waited on the stop event as well: a stop cancels it and the open ends as
"interrupted while opening"; the write probe stays shielded), the engine's read
wait, `devquery.ioctl`'s wait and an Nt query's wait on an overlapped handle
are released; a stop seen where the region closes ends the run before the
target is truncated or the first byte moves (exit 4, "nothing was copied"; a
target the open created is left empty and the message says so, also when the
stop aborted the open itself after it had created the file, in either the
unbuffered or the buffered reopen: "the empty target ... was created"; a planner refusal after the open created the target says it too, and the file is reported, not deleted). An issued
write, the final length fix and the flush complete, and the report is printed:
none is ever cancelled. The engine finishes the in-flight transfer and its
edge fix-up, sets the final length, prints the summary and exits 4. An
operation the stop aborted is recorded where the abort is observed: the
engine's cancelled read, a probe, open or device query that came back cancelled
while the flag is set, each an `ekStopped` error (or `Outcome.stopped` for the
engine's read) that is an interrupt wherever it happened. A write, an
allocation, the final length fix and the flush are never cancelled, so an
`ERROR_OPERATION_ABORTED` there, with or without a stop pressed, is an ordinary
I/O error (exit 3). The
handler runs on its own thread and blocks until the main thread is done, which
for `CTRL_CLOSE_EVENT` is bounded by the system's roughly five-second limit (the
handler waits at most 4.5 s and then returns, after which the system ends the
process, so a flush still running then is cut off: the orderly stop holds for a
close only if it finishes in time). A
second press while the first is still being handled returns FALSE at once, so
the default handler terminates the process: the operator's explicit override of
an orderly stop that is taking too long. If the finishing write fails, exit 3
wins: the data is suspect. A process with no console (a scheduled task, a service)
receives no ctrl events; `--help` says so. RFC-0004 will take exit 5 for a
verify mismatch.

### Trace

`WINDD_TRACE=<path>` appends one `key=value` line per event to that file, so
progress redraws cannot interleave with it. The variable is read once per run
and the file opened once (a path that opens nothing a trace may be appended to,\nsuch as a device, a directory or an unwritable location, silences the trace for\nthe run: the open is not retried on a later line); the CLI writes every line, `flush` included, and an
`open` line is formatted from the endpoint's own description of itself. Tests
parse it, so its keys are a contract:

```
probe role=src kind=file|directory|device|null|pipe|char|absent devtype=0x07
open role=src endpoint=<spelling> kind=file|disk|volume|cdrom|null unit=512 maxxfer=4294966784 mode=0x00000008 attrs=0x00000020 buffered=0 id=fileid
open role=src endpoint=<spelling> kind=disk|volume|cdrom unit=512 maxxfer=4294966784 mode=0x00000008 attrs=0x00000000 buffered=0 id=none evidence=hint|cdrom|extents|layout|none
xfer size=1048576 rdepth=1 wdepth=1 asked=none slots=1 exec=step prep=extend|rewrite|device|null
done bytesIn=262144 bytesOut=262144 ns=1234567 srcmode=none dstmode=none
flush role=dst
```

RFC-0003 s1 declares the fields of its throughput work at today's values; later
slices change values only. Every `open` line ends, before `evidence`, with
`bus=unknown` (the transport the device sits on). The `xfer` line, written once
after the plan, adds `rdepth` and `wdepth` (I/Os in flight per side, 1), `asked`
(the user's `--queue-depth`, `none` when not given), `slots` (1), `exec` (the
loop, `step`) and `prep`: `null` for a nul target, `device` for a disk or
volume, `rewrite` for an existing file whose final length as planned does not
exceed its current length, `extend` otherwise (a new file, or one that grows).
The `done` line closes the copy call: its first word is not `xfer`, so a count
of `xfer ` lines stays one. It is written when the engine's `copy` returns, so
the lock, the dismount, the flush and the progress meter lie outside it, and
before the `flush` line. `bytesIn` and `bytesOut` are the outcome's counts, `ns`
the copy call's own nanoseconds (a volatile value: the trace goldens hold `*`
for it), and `srcmode` and `dstmode` each side's completion mode, `none` until
RFC-0003 s12. A refused plan or a failed lock writes no `done` line. Tests read
these lines as fields, never as whole lines, so a later field does not break them.

The `probe` line is written after a successful zero-access probe and always
precedes the `open` line of the same role; `devtype` is the device type the
probe read, as two hex digits. A nul target's `open` line has `kind=null`.

A value that holds whitespace or a double quote (an `endpoint=` spelling with a
space) is written in double quotes with each inner quote doubled, so `endpoint="my
file.bin"` reads back as one value; a value without either is written bare, as
before, and a backslash is never escaped. A reader that splits a line at
whitespace outside quotes and strips them, undoing the doubling, recovers the
spelling exactly (RFC-0007 w10; `tests/support/trace_parse.nim` is the reader
tests use).

`evidence` appears only on device `open` lines, as the last key; file and nul
lines have no classification to explain, so a fixed placeholder there would be
noise that a test could mistake for a decision. It names the signal that
decided the device's kind: `hint` (the spelling said: `disk:N`, `vol:X`),
`cdrom` (the probe's device type), `extents` (the volume stack answered
`IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS`), `layout` (partition-zero info spans
the whole device) or `none` (neither signal: a volume by default). It lets a
host vector pin which signal fired, so removing one signal that another covers
for turns a vector red.

`mode` is the raw `FileModeInformation` value; tests decode the flags
themselves, so a hard-coded string cannot satisfy them. Data handles are opened
`FILE_FLAG_OVERLAPPED`, so `mode` never carries `FILE_SYNCHRONOUS_IO_NONALERT`
(0x20); a unit test asserts that bit is absent. `id` is where the
endpoint's identity came from: `fileid` (`FileIdInfo`), `index`
(`GetFileInformationByHandle`, on FAT and exFAT), or `none` (a device or nul,
or a file whose identity could not be established, which is refused with exit
1 because the same-file check could not run). The `open` lines are written
before the plan runs, so a copy refused for any identity reason still has them.

## Testing

- **`tests/unit/`** covers the pure modules: the engine and plan over
  `MemEndpoint` (units 512 and 4096 and the mixed pair, so the 4Kn arithmetic
  is covered although VHDs are 512-byte only), operands, summary, progress,
  and `render`. These run in the container.
- **`tests/e2e/`** spawns the built `windd.exe` against files on the
  container's scratch disk. These run in the container.
- **`tests/host/`** holds the host scripts: the CI probe, the fixed-VHD
  fixture builder, device reads, the listing, and the unelevated error path.
  Every one requires elevation, so one elevated shell runs them all; the two
  that need a non-elevated token (s15, s17) start windd under the token s9's
  probe selected. A fixed-format `.vhd` is a raw payload followed by a
  512-byte footer, so the fixture has known contents without windd writing
  to a device. It is attached read-only so Windows mounts nothing on it. A
  formatted variant gives a real volume, whose oracle is the `.vhd` file's
  bytes at the partition offset. The same scripts run on GitHub
  `windows-2025` (s9).

## Definition of done

`windd.exe`, built in the container, run on a local elevated shell and on the
`windows-2025` workflow, images a file, a `vol:X` and a `disk:N` into a file
target, byte-exact against an independent oracle, with the trace showing
`FILE_NO_INTERMEDIATE_BUFFERING` on every handle. That end-to-end run is the
completion claim; the slice gates are how it is reached. The following
mutation checks each turn a gate red:

| Mutation | Gate that fails |
|---|---|
| remove `FILE_FLAG_NO_BUFFERING` | s3, s8 (kernel readback), with s19's assertion that nothing fell back |
| remove the tail merge | s4, s5 (notrunc onto a longer target) |
| remove the zeroing of the pad | s4 (the memory sink sees whole sectors; a file's EOF hides the pad) |
| remove the source head skip | s4, s5 (`skip=17`) |
| remove the final-length rule | s5 (the aligned tail window's pad past the payload) |
| replace the final length with `dstOff + bytesOut` under notrunc | s16 (notrunc lock vector: the longer target keeps its length) |
| remove the zero-access device probe | s6 (`GLOBALROOT` and symlink spellings) |
| remove the `maxTransfer` cap | s2, s8 (trace size) |
| remove the extended-DASD FSCTL | s8 (whole-volume copies and last sectors of `vol:X`; measured red in run 40458888728) |
| accept any short read | s16 (source shorter than planned) |
| remove the same-file check | s12 (hardlink vector) |
| remove the cli flush branch | s12 (no `flush role=dst` line, which cli writes only after `flush()` returned) |
| delete only the `FlushFileBuffers` call, keeping the trace | NOT caught (measured green: the trace is windd's own report, not proof the OS flushed). Caught: the error path, by s27's `.flushfail.` seam vector (exit 3, `flushing target`, `(error 1117)`, no `flush` line), which pins the exit-3 policy and the message, not the call |
| elevation hint emitted only from `openDevice` (s20) | the demoted volume vectors in `tests/host/unelevated_errors.ps1` (measured red, run 40458781674) |
| ignore `srcDirect`/`dstDirect` (s22) | the direct vectors in `t_nobuf_fallback.nim` (measured red) |
| probe a target only when its size >= unit (s23) | the `.ioref.` absent-target vector in `t_nobuf_fallback.nim` (measured red, exit 3) |
| `wholeDiskLayout` always true and extents never answered (s24) | `device_e2e.ps1` GLOBALROOT volume vector (measured red, run 40468031495). Removing the extents signal alone is caught only by the `t_devicecap.nim` superfloppy row: the host layout test covers for it |
| remove the skip-past-EOF warning (s25) | `t_operands.nim` skip warning vector (measured red). The exit-3 flush and the source-open-before-target-error vectors (`t_errors.nim`) are by inspection, not measured |
| remove the `cRead` source check in the engine (s26) | `t_engine_aligned.nim` Null-source unit vector (measured red) |
| pass `true` for `isDeviceEndpoint` at the source `complainProbe` in `cli.nim` (s27, s28c) | `unelevated_errors.ps1` S-denied file vector, `demoted if=<S-denied file> carries no hint` (measured: run 40554957233). NOT caught in the container: the `t_errors.nim` no-hint vectors (the denied-file open, the S-denied probe, the device spellings) run under an elevated token, where `wantsElevationHint` is false whatever the endpoint kind, so they pin the exit code, `(error 5)`, `opening source` and the absent probe line, and nothing about the hint's false side |
| drop the hint from the target-side `complainProbe` (s28b) | `unelevated_errors.ps1` demoted `of=` vectors, `demoted of=<spelling> carries the hint`, both the `\\.\X:` and `\\?\Volume{GUID}` spellings (measured: run 40555066288); the `if=` vectors stay green, and the container cannot see it (a successful elevated probe yields the exit-1 RFC-0002 refusal) |
| a wrong or dropped BUS, REM, LOG, PHYS or MAXXFER cell, or `diskExtents` mapping a volume to the wrong disk or none (s15) | `list_e2e.ps1` column vectors (Get-Disk and raw-IOCTL oracles for the fixture disks) and the elevated `vol:C` placement vector (Get-Partition oracle); by inspection, not measured |
| remove the ctrl handler | s18 |
| fall back on a mid-copy failure | s19 |

`wiring` moves to `proven` only through `/wiring-audit`.

## Out of scope (owned elsewhere)

| Concern | RFC |
|---|---|
| Writing to volumes and physical disks; lock, dismount, guards | 0002 |
| Overlapped I/O, queue depth, transfer-size tuning, preallocation | 0003 |
| Inline hashing, verify-after-write | 0004 |
| `conv=noerror,sync`, bad-sector maps, range-list plans | 0005 |
| stdin/stdout, compressed images, sparse output | 0006 |
| ARM64, Authenticode signing, winget/scoop packaging, `list --json` | not yet assigned |
