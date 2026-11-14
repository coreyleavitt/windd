+++
type       = "rfc"
id         = "0002"
title      = "RFC-0002 — Safe device writes: lock, dismount, guard"
state      = "complete"
profile    = "rfc-flow@6"
wiring     = "proven"
review     = "floor"
size       = "l"
value      = "high"
blocked_by = ["0001", "0007"]

[[slice]]
id    = "s0a"
title = "nelli as a test-only dependency: properties for plan and for operand parsing"
state = "done"
gate  = "tests/unit/t_plan_props.nim"
body  = "Decided by Corey, 2026-11-02: coreyleavitt/nelli joins as a test-only dependency, pinned, reachable in the container, and never imported from src/. Properties before real disk writes: a plan's windows stay aligned and cover exactly the bytes asked for, whatever the offsets, count and unit; operands either parse or refuse, including at suffix and int64 limits. This slice does not import nelli's Z3 layer. The load-bearing property is still s11's: this slice hardens the logic it relies on and does not stand in for it. The container has no network fetch step (dev.ps1 bind-mounts the repo, and vendor/results.nim is checked in), so nelli is vendored under vendor/ at a pinned commit, the same way."

[[slice]]
id    = "s0b"
title = "Fuzz the engine under injected faults: the target is exactly the confirmed prefix"
state = "done"
gate  = "tests/unit/t_engine_fuzz.nim"
body  = "Decided by Corey, 2026-11-02. A nelli coverage-guided target chooses short reads, errors at chosen offsets, stops and odd alignments on the in-memory test endpoints, and asserts the confirmed-prefix promise and the exit class after each run. Faults come from test endpoints: RFC-0005 s1 owns the product's fault site table. Only in-memory endpoints and temporary files, never a physical disk: the harness cannot name a device path, by construction. Long runs stay outside the gate; the gate replays the saved corpus, and each crash found becomes a permanent test. Off the critical path: after s0a, it runs in its own worktree beside the product slices."

[[slice]]
id    = "s0c"
title = "Differential against GNU dd on ordinary files"
state = "done"
gate  = "tests/e2e/t_dd_differential.nim"
body  = "Decided by Corey, 2026-11-02. The same operands go through windd and GNU dd on temporary files; the output bytes and whether each succeeded are compared. Each difference is a bug or a deviation the docs state. The servercore image has no dd, and Git for Windows ships one on the host and on the windows-2025 runner, so the slice has two halves: a host script that runs both tools and writes the cases and their outcomes to a corpus file, and the container gate, which replays that corpus against windd alone. Off the critical path: after s0a, it runs in its own worktree beside the product slices."

[[slice]]
id    = "s0d"
title = "Timeboxed Z3 spike: can symbolic execution crash plan or break its invariants?"
state = "done"
gate  = "tests/unit/t_plan_props.nim"
body  = "Decided by Corey, 2026-11-02: half a day, after s0b and s0c, run outside the gate. Asks nelli's symbolic execution for accepted operands that overflow int64 in plan and offset arithmetic. nelli's symex CI is mingw and windd builds with MSVC, so whether pure plan compiles there is part of the question. Any witness is kept as a seed in t_plan_props, so the gate needs no Z3. Kept as an occasional check if it finds a real bug or runs reliably, dropped otherwise. The guards are not a target: their inputs are few enough for s2a to try every combination.\n\nSpike result (2026-11-08): dropped. The toolchain runs on the host without any install: the patched Nim 2.2.10 OCI artifact (21 MB), Z3 4.13.4 x64-win (62 MB), a portable winlibs mingw-w64 gcc 16.2 (276 MB) and nelli's full source with nim-z3 and softlink at its milpa.lock SHAs, all under the job's tmp dir; plan.nim and operands.nim compile under gcc in 2 s each, and nelli's symex_simple example proves SAT in 112 s compile-and-run. The probe (three SUTs over units.ceilTo/floorTo, operands.mulBytes and plan with symbolic operands held to the accepted space by symexAssume) returned sxUnknown on every target: nelli's walker declines every windd routine with feCheckOption, because it cannot place the `include \"warnings.inc\"` that opens each src/windd module and so cannot read the routine's check options; `Result[T, E]` (vendor/results, a generic object) is outside its parameter fragment, so plan and mulBytes are uninterpreted even past that; and the one query it did pose, the ceilTo assertion, was cancelled at a 30 s solver timeout. No witness, no bug. The complement by hand and by enumeration: every int64 sum in plan is bounded by 2^62 (offsets, count) plus 2^61 (maxCopyBytes) plus 2^40 (a window) plus a unit, far from int64's top; the target length (up to high(int64)) is only ever compared or subtracted from; mulBytes divides by a unit parseNumber holds at 1 or more. t_plan_props gains an enumerated boundary suite (57,600 corner cases through plan and its first three windows, and bs at high(int64) and 2^62 through parse), green under mingw on the host. Rerun recipe, should the include and Result gaps close in nelli: the job tmp dir's work/fetch.ps1, env.ps1, build.ps1 and s0d_symex.nim; not kept in the repo."

[[slice]]
id    = "s1a"
title = "Disk pin and attributes in the inventory"
state = "done"
gate  = "tests/unit/t_disk_pin.nim"
body  = "DiskInfo (inventory.nim) gains pin*: Option[DiskPin] and attrs*: Option[DiskAttrs]. DiskPin is the layout identity (the MBR signature, the GPT disk GUID, or 'raw: no signature' for a blank disk, which is allowed), the serial, and the length. The length is DISK_GEOMETRY_EX.DiskSize, which describeDisk already reads with caAny, because the probe and the inventory open with no access and IOCTL_DISK_GET_LENGTH_INFO needs read access. describeDisk reads IOCTL_DISK_GET_DRIVE_LAYOUT_EX eagerly for every disk (today it is read only after a volume refuses its open) and IOCTL_DISK_GET_DISK_ATTRIBUTES (read-only, offline). The pin parser is pure and lives in layout.nim. win32types adds the attributes IOCTL and its layout assert. Container gate: the pin parser on MBR, GPT and raw layout bytes, and the attributes parser."

[[slice]]
id    = "s1b"
title = "System facts: the system, boot, pagefile and dump volumes"
state = "done"
gate  = "tests/unit/t_system_facts.nim"
body  = "New I/O module win32system.nim (a raises row in rules.list) produces SystemFacts. Each fact is an Option, and an unread fact is recorded as unread, never as absent. The facts:\n- System volume: the volume of GetSystemWindowsDirectoryW, through GetVolumePathNameW, GetVolumeNameForVolumeMountPointW and QueryDosDeviceW (no handle). hiberfil.sys and swapfile.sys only ever live there, so they need no separate probe; swapfile.sys is not in the live pagefile list.\n- Boot disk: HKLM\\SYSTEM\\Setup\\SystemPartition, a \\Device\\HarddiskVolumeN the kernel rewrites at every boot and bcdboot reads, resolved to a disk through the volume's NT device name (s3a). It works unelevated, on BIOS and on UEFI. When it is missing, FirmwareBootDevice's ARC name is resolved through \\ArcName with the existing NtQuerySymbolicLinkObject; otherwise unread.\n- Pagefile volumes: from the live list (NtQuerySystemInformation SystemPageFileInformation, class 18, in the existing ntdll block; unelevated), falling back to Memory Management ExistingPageFiles, then PagingFiles, where '?:' means the system volume. Each path maps to its volume by GetVolumePathNameW, never by its letter.\n- Dump volume: the CrashControl DedicatedDumpFile volume; an absent value is 'no dedicated dump', distinct from unread. DumpFile is not a fact: the crash writes go to the system volume's pagefile.\n- VHD host volume: when the system volume's disk is file-backed (native VHD boot), the volume holding the booted VHD, from GetStorageDependencyInformation (virtdisk.dll); unread when that query fails, which refuses every disk.\nEvery fact is keyed by NT volume device name, never by disk number; s2a joins it to the inventory. The registry reads join the existing advapi32 block. Container gate: the container's own system volume is found, and each other fact is read or recorded unread."

[[slice]]
id    = "s3a"
title = "Volume set: the volumes to lock, and the disks that cannot be written"
state = "done"
gate  = "tests/unit/t_volumeset.nim"
body  = "No new module. VolumeInfo gains device*: string, the NT device name, which enumerateVolumes reads for every volume with QueryDosDeviceW (today it is read only in mapRefused); an empty name is unread and makes that volume unknown. VolumeSet holds the disk number and its members (GUID path, NT device, letter) in the inventory's order, with a sorted GUID list for s8b's re-check.\nvolumeSet*(d: DiskInfo; unmapped: openArray[VolumeInfo]): Result[VolumeSet, Refusal]\nIt refuses, sided rDst: an unknown volume on the disk, and any unmapped volume (one whose extents could not be read, which could be on any disk), as unread; then a volume with extents on another disk (wSpannedVolume, owned here; s2a reuses the exported predicate). Storage Spaces and LDM membership come from the partition types already in the layout reply (PARTITION_INFORMATION_EX: MBR type 0x42, the LDM and Spaces GPT type GUIDs): devdesc decodes them and DiskInfo gains pool*: Option[PoolKind], filled by describeDisk; s2a refuses on it. GuardKind and guardWord start here in refusal.nim with the members this slice raises (unread, spanned, ok); s2a adds the rest."

[[slice]]
id    = "s3b"
title = "Where the source lives: the places that must not be on the target"
state = "done"
gate  = "tests/unit/t_volumeset.nim"
body  = "Place is a variant per handle: unread (the default, ordinal 0, which refuses, so a forgotten place fails closed), a file by its NT volume device, a disk by its number, and none for a non-file source such as RFC-0006's stdin or decoder. SourcePlace = array[What, Place] over the source, the WINDD_TRACE file, the current directory and windd.exe's image; each holds a handle that would defeat the lock. sourceOnTarget*(src: SourcePlace; s: VolumeSet): Option[What] returns the first hit; a hit is wSourceOnTarget(what), sided rDst (the target is what is refused), exit 1. One mechanism fills every file place: GetFinalPathNameByHandleW with VOLUME_NAME_NT on the held handle (the source's, the trace writer's), and for the current directory (GetCurrentDirectoryW) and the image (GetModuleFileNameW) a zero-access backup-semantics open of the path; a device source reads IOCTL_STORAGE_GET_DEVICE_NUMBER. The importcs go in win32.nim, the wrappers in win32file. OpenInfo carries the source's place. Never keyed on the volume serial, which clones share."

[[slice]]
id    = "s2a"
title = "Guard: one pure decision over the target, the source place, the system facts and the flags"
state = "done"
gate  = "tests/unit/t_guards.nim"
body  = "New pure module guard.nim (the pure rules.list set: raises, tags, effect, poison, strict).\nverdict*(t: DiskInfo; unmapped: openArray[VolumeInfo]; sys: SystemFacts; flags: GuardFlags): GuardVerdict is the pure classification that `windd list` (s2b) and guard share, so the column and the refusal cannot drift.\nguard*(t: DiskInfo; unmapped: openArray[VolumeInfo]; probe: DiskPin; src: SourcePlace; sys: SystemFacts; flags: GuardFlags): Result[Clearance, Refusal] adds the pin compare and the source places, and mints Clearance. Clearance is requiresInit with private fields; it is read through exported accessors (disk, pin, volumes) and is never minted outside this module.\nOne Why arm, wGuard(verdict), sided rDst, carries the verdict (hosts: set[SystemRole]; what was unread), so the GUARD column and the refusal read one value. Refused, in this order:\n- a probe pin that differs from the inventory row's (wTargetChanged);\n- s3b's source-place hit, or an unread place;\n- a disk hosting the system, boot, pagefile, dump or VHD host volume (GuardKind system, boot, pagefile, dump, host);\n- a disk with an unread fact that decides it: its descriptor (which carries the bus), its pool membership, or one of its volumes' devices (unread). An unread global fact refuses only the disks it could be about: an unread pagefile list or VHD host refuses every disk, an unread system volume refuses every disk, and an unread boot partition refuses every disk (the firmware system partition may be on another disk);\n- a Storage Spaces pool member or an LDM dynamic disk (pool), which --allow-fixed does not override;\n- a volume with extents on another disk (spanned, s3a's predicate);\n- a read-only or offline disk, with its remedy (read-only, offline);\n- a fixed disk without --allow-fixed (fixed). Under d1, removable media, BusTypeUsb and BusTypeSd pass.\nOne table in refusal.nim, guardWord: array[GuardKind, string], gives both the refusal words and the GUARD column's word, so the two cannot drift. Every combination of the inputs is tested in the container."

[[slice]]
id    = "s2b"
title = "`windd list` shows the guard's verdict: the GUARD column"
state = "done"
gate  = "tests/unit/t_inventory_render.nim"
body  = "render(inv, width, guards: openArray[string]) takes the words as a parallel column, so inventory does not import guard. cli's list action reads SystemFacts, runs the guard for each disk (no source, no flags) and passes the words.\nWords:\n- system, boot, pagefile, dump;\n- unread, pool, spanned, read-only, offline;\n- fixed: help says --allow-fixed;\n- ok.\nThe column is placed where right-clipping keeps it, ahead of the free text. The six list goldens move with it. Unelevated, a disk whose properties cannot be read renders 'unread', never 'ok'.\nGates:\n- t_list: in the container, its unmapped C: still renders with no disk row.\n- list_e2e.ps1: Get-DiskColumns is updated, and a vector asserts the Get-Disk IsSystem disk reading 'system' (the fixture VHDs are attached read-only, so s2c supersedes the original 'fixed' on the fixture: they read 'read-only').\nFrom this slice the guard runs live through windd.exe list."

[[slice]]
id    = "s2c"
title = "A write-protected medium is read-only to the guard: IOCTL_DISK_IS_WRITABLE"
state = "done"
gate  = "tests/unit/t_guards.nim"
body  = "Found by the first host run (2026-11-08): the guard's read-only fact was only partmgr's DISK_ATTRIBUTE_READ_ONLY, so a medium write-protected without the attribute (a VHD attached read-only, a locked SD card, a write-protected USB stick) read 'fixed' or 'ok', and the write failed at its first transfer with error 19 instead of being refused up front. IOCTL_DISK_IS_WRITABLE (FILE_ANY_ACCESS, answers ERROR_WRITE_PROTECT on a zero-access handle) becomes a second source of gkReadOnly in DiskInfo, read beside the attributes; an unread answer is unread, never writable. The words say which: the disk attribute, or the medium is write-protected. Gates: t_guards and t_inventory_render for the facts and words; list_e2e.ps1's GUARD vectors, whose fixtures are attached read-only, then read 'read-only', and the oracle becomes the attribute word or Get-Disk IsReadOnly (IS_WRITABLE's view), then offline, then fixed."

[[slice]]
id    = "s4"
title = "Plan refuses a target too small for the write, and a device target keeps its tail"
state = "done"
gate  = "tests/unit/t_plan_edges.nim"
body  = "wTargetTooSmall, a new unsided WhyKind arm:\n- It sits inside the UnsidedKind span and is named in unsidedKinds.\n- It is made by its own constructor, since it carries both sizes.\n- plan refuses when cResize is not in the target's caps and the target offset (seek) plus the length, rounded up to the unit, exceeds the target's length.\n- Exit 1, after the write-open and before any lock or byte.\nEOF mode:\n- Today eofKeep is set only by conv=notrunc (operands.nim), and without it compose zero-fills the last sector's tail.\n- So plan treats a target without cResize as eofKeep. The tail merge keeps the disk's old bytes, as GNU dd does on a device.\n- A vector: an image 4095 bytes short of a 4 KiB unit, written onto an in-memory device-like target, leaves the old tail."

[[slice]]
id    = "s5"
title = "Confirmation: the token, the answer, --yes, and the console read"
state = "done"
gate  = "tests/unit/t_confirm.nim"
body  = "Pure half in guard.nim, beside Clearance, so no fields are exported between the two steps:\n- token(c: Clearance): string. Under d3 it is the last four characters of the SERIAL cell as inventory prints it (inventory exports its unclipped cell text, so the token is cut from the same function render uses), or the whole serial when it is shorter; when the serial is '-', it is the SIZE cell's text. So the user repeats exactly what windd printed.\n- promptText(c: Clearance; width: int): string is the disk's list block with its volumes, then 'Type <token> to write disk N:'.\n- answer(c: Clearance; yes: bool; typed: Option[string]): Result[Confirmed, Refusal], with three arms. --yes gives Confirmed. No console and no --yes gives wNoTerminal. A wrong or empty answer gives wNotConfirmed. Matching is case-insensitive, trims whitespace and collapses inner runs of it (a SIZE token such as '64 MiB' has a space).\n- Confirmed is requiresInit, minted only here, and read through accessors.\nI/O half in output.nim (a raises row): the console reader. GetConsoleMode on STD_INPUT_HANDLE decides whether stdin is a console; ReadConsoleW reads the answer as one blockingStep, so a press at the prompt exits 4.\nUnder --yes the prompt block goes to stderr unless status=none."

[[slice]]
id    = "s6"
title = "Lock plan: the lock, retry and dismount sequence as a pure Need/answer machine"
state = "done"
gate  = "tests/unit/t_lockplan.nim"
body  = "New pure module lockplan.nim, shaped like openplan.nim: start(n), afterLock(n, i, attempt, outcome), afterWait(i, attempt, stopped), afterDismount(n, i, outcome), with Needs nLock(i), nDismount(i), nWait(ms) and a Verdict of vHeld, vBusy(i), vFailed(i, cause) or vStopped. The backoff schedule is a const table whose total is stated and kept under 30 s, so the contention script fits its 300 s cap. Every path, including a stop between attempts, is tested in the container."

[[slice]]
id    = "s7a"
title = "The new operations named: IoOp and trace arms, and the control codes"
state = "done"
gate  = "tests/unit/t_trace.nim"
body  = "errors.nim adds IoOp arms opLock and opDismount, both in setupOps, so their failures exit 2. Only those two: the update and the unlock never become a WinddError (see s8b).\ntrace.nim adds the event arms:\n- lock vol=<guid path> disk=N attempt=K;\n- dismount vol=;\n- verify;\n- update disk=N;\n- unlock vol=.\nThey use the existing key=value grammar and have golden vectors.\nwin32types adds FSCTL_LOCK_VOLUME, FSCTL_DISMOUNT_VOLUME, FSCTL_UNLOCK_VOLUME and IOCTL_DISK_UPDATE_PROPERTIES.\nThe producers are s7b and s8b, which follow directly."

[[slice]]
id    = "s7b"
title = "Volume lock adapter: lock, dismount, hold, release"
state = "done"
gate  = "tests/unit/t_win32lock.nim"
body  = "New I/O module win32lock.nim drives lockplan:\n- Opens each volume of the set with GENERIC_READ and GENERIC_WRITE, sharing read and write.\n- Sends FSCTL_LOCK_VOLUME, then FSCTL_DISMOUNT_VOLUME.\n- Holds the handles in Held, an object holding seq[Owned[WinFileHandle]], so =copy is an error by construction.\n- release(h: var Held) sends FSCTL_UNLOCK_VOLUME to each volume and closes it. It is idempotent; a failed unlock is ignored (its result is discarded; the unlock event is traced either way) and is never an error, because IOCTL_DISK_UPDATE_PROPERTIES may have removed the device.\n- It returns its events as data; the session (s8b) traces them, since the trace is written by its owner.\nContainer gate: a failed lock, of any cause, maps to an exit-2 failure that names the volume. The container's volume is wcifs-backed, so the cause is not asserted. The success path is s11's."

[[slice]]
id    = "s8a"
title = "The one plan that opens a device for write is built from a Confirmed"
state = "done"
gate  = "tests/unit/t_open_plan.nim"
body  = "openplan adds deviceWritePlan(c: Confirmed): OpenPlan:\n- GENERIC_READ and GENERIC_WRITE, FILE_SHARE_READ only;\n- no forced FILE_FLAG_WRITE_THROUGH (oflag=sync stays the user's choice).\nIt is the only producer of a device plan with GENERIC_WRITE, and the type holds that: openplan imports guard, both pure.\nwin32device takes the role and caps from the plan instead of hard-coding rSrc and {cRead}. A device target is rDst with {cRead, cWrite} and no cResize.\nThe claim is narrowed to what a type can hold. Endpoint.init is exported and the test endpoints mint cWrite, so the claim is about the device open plan, not every endpoint.\nGates: t_open_plan and t_devicecap."

[[slice]]
id    = "s8b"
title = "Device write session: the one scope that opens, pins, plans, locks, copies, flushes and releases"
state = "done"
gate  = "tests/unit/t_device_write_session.nim"
body  = "New module devicewrite.nim (a raises row):\nproc writeSession*(c: Confirmed; spelling: string; writeThrough: bool; req: PlanRequest; src: Ended[rSrc]; obs: Observer; stop: StopSignal; tr: Tracer; status: Option[Status]; phase: var Phase; afterFlush: AfterFlush = nil; open: DeviceOpener = realOpener; locks: LockPort = realPort; notice: Notice = sayErr; alloc: BufAlloc = newAlignedBuf; walk: HolderWalk = findHolders): Result[Finished, Setback]\nFinished is (outcome: Outcome, flush: Option[WinddError], updateFailed: Option[Cause]).\nIn order:\n1. Open (s8a).\n2. Re-read the pin on the write handle and compare it with the Clearance's: wTargetChanged.\n3. Plan (s4).\n4. Lock (s7b).\n5. Enumerate the volumes again by the write handle's device number and compare the GUID set: wVolumesChanged, a new arm with its own words.\n6. Print to stderr, unless status=none, 'locked and dismounted E:, F: on disk N'.\n7. Copy.\nThen, in one finally that runs on every exit:\n8. Flush. It is unconditional for a device target; its error goes back in Finished for cli's copyClass to class, so exit 3 still beats a stop.\n9. afterFlush, RFC-0004's verify seam: it runs while the locks are held and is traced as a verify line. cli passes none today, so windd.exe never writes that line.\n10. IOCTL_DISK_UPDATE_PROPERTIES on the disk handle, for a disk target only (a volume target skips it). A failure is a warning, never an exit class.\n11. release(held).\n12. Close the disk handle explicitly. The session owns it, not a ref endpoint's destructor (RFC-0007: cleanup lives in a finally).\nA Defect (exit 6) skips the finally's ioctls; process exit closes the handles, and that releases the file-object-scoped locks.\nContainer gate: an in-memory target and a fake opener and locker. It asserts the call order on every path, the failed-update warning with exit 0, a failed unlock that is harmless, and the stop order."

[[slice]]
id    = "s9a"
title = "--allow-fixed and --yes as windd switches"
state = "done"
gate  = "tests/unit/t_operands.nim"
body  = "Two Switch rows in operands.nim, as RFC-0001 d1 planned. Each has a help line that says it applies to device targets. With a file target both are accepted and have no effect, so a wrapper script can pass them always. They are consumed in s9c, two slices later; the help golden moves now."

[[slice]]
id    = "s9b"
title = "The probe reads the device number and the pin"
state = "done"
gate  = "tests/e2e/t_endpoints.nim"
body  = "For obStorageDevice, Probed gains deviceNumber: Option[DeviceNumber] (IOCTL_STORAGE_GET_DEVICE_NUMBER) and pin: Option[DiskPin], both read with caAny on the zero-access probe handle. The guard joins the probe to the inventory row by device number and compares the two pins, so a renumber between the inventory and the probe is caught there. The probe trace line gains devnum=. Asserted in t_endpoints and in device_e2e.ps1's Test-Refused."

[[slice]]
id    = "s9c"
title = "Disk targets through windd.exe: wire the chain into cli and retire the disk-target refusal"
state = "done"
gate  = "tests/e2e/t_endpoints.nim"
body  = "One commit, as RFC-0007 w12 required.\ncli's device branch, in order:\n1. Open the source.\n2. Probe the target.\n3. Read the inventory and SystemFacts.\n4. Guard (with SourcePlace). A probe device number with no inventory row goes to the guard as a DiskInfo whose descriptor is unread, so it is refused, never accepted.\n5. answer (the console reader).\n6. writeSession.\n7. Report through copyClass.\nconv=excl with a device target is a usage refusal, as GNU dd's EEXIST is. nocreat, notrunc and oflag=direct are accepted with no effect.\nRetired for disk targets in this commit:\n- fDeviceTarget's disk half. It is renamed fVolumeTarget, whose refusal stays until s13b. Its featureInfo row and featureWords branch go with it.\n- admit.deviceTargetRefusal for disks.\n- admit.refusedBySpelling and its one caller, the pre-probe refusal in openOperands, with its trace-only probe.\n- In help.nim: the notSupportedText sentence, the three Endpoints lines ending 'a source only', and the line after them.\n- The 'target: a file, or nul' text of operands.nim's of row.\n- The helpLine row in t_operands.\n- In tests: t_admit's device rows, t_refusal_text's device line, and the golden_vectors entries refusal-admit-target-device and refusal-admit-target-spelling with their goldens.\n- The comment in unelevated_errors.ps1.\n- help.txt.\nt_device_target_stop's 'exit 1, never 4' premise is rewritten for disks: a press during the probe or the prompt is exit 4, like any target. Its vol:C half moves in s13b.\nhelp's exit table gains rows from errors.nim exitDoc.\nContainer e2e (the container has no physical disk): of=disk:0 and of=disk:999 both exit 2 at the probe, with no open role=dst line. The guard through the exe is s12's.\nt_endpoints and t_copy_aligned are flipped. Afterward, a grep for fDeviceTarget in src and tests finds nothing."

[[slice]]
id    = "s9d"
title = "Hints for the write failures a policy or the media causes"
state = "done"
gate  = "tests/unit/t_errors_render.nim"
body  = "Three hint rows beside elevationHint in errors.nim:\n- A device write-open refused with ERROR_ACCESS_DENIED while elevated names the removable-storage write policy.\n- ERROR_ACCESS_DENIED at the first write of a device names Controlled Folder Access.\n- ERROR_WRITE_PROTECT names the media's write-protect switch.\nPure, over the error and the elevation fact."

[[slice]]
id    = "s10a"
title = "A host driver for console and Ctrl+Break: ptyrun.exe"
state = "done"
gate  = "tests/host/fixture_selftest.ps1"
body  = "Host scripts cannot use tests/e2e/conpty.nim, and the CTRL_BREAK sender of RFC-0001 s18 is Nim too. dev.ps1 build adds bin\\ptyrun.exe, built from conpty.nim with its hang fix. It runs windd in a pseudo-console, types the given answer when the prompt appears, optionally sends CTRL_BREAK after N bytes of progress, and passes through the exit code and output. Assert-WinddBuild checks it beside windd.exe. fixture_selftest gains a row: ptyrun drives windd's help and returns its exit code."

[[slice]]
id    = "s10"
title = "The confirmation through windd.exe on the host"
state = "done"
gate  = "tests/host/device_write_e2e.ps1"
body  = "Created in this slice. host.yml gets its exact-set row now, and the Host gates step and the job get a new time budget, with the arithmetic in host.yml's comment: three new scripts at 300 s each. The vectors run on the fixture VHD through ptyrun.\n- A wrong token exits 1: nothing locked, the VHD's bytes unchanged.\n- The right token proceeds.\n- Redirected stdin without --yes exits 1 before any write-open.\n- With --yes, the prompt block appears on stderr.\nThe fixture's bus is BusTypeFileBackedVirtual, so it is a fixed disk. Without --allow-fixed it is refused (exit 1); every other vector passes --allow-fixed."

[[slice]]
id    = "s11"
title = "The load-bearing property end to end: a disk with a mounted NTFS volume, imaged byte-exact through windd.exe"
state = "done"
gate  = "tests/host/device_write_e2e.ps1"
body  = "The gate of property 1.\nSetup:\n- The target is New-FixedVhd's NTFS VHD, mounted with a letter and holding known.bin. Test-VhdDiskIdentity agrees before anything is written.\n- A background job reads E:\\ in a loop during the copy.\n- The image is the raw bytes of a second VHD formatted with a different partition offset and label, so the write carries a new partition table.\nAsserted:\n- exit 0, and after detach a byte-exact readback through Read-VhdSlice of the bytes ahead of the partition, the bytes past its end and image.bin's data extents (the whole disk is not asserted: the update mounts the new volume and NTFS rewrites its metadata; s13a holds the whole partition);\n- in the trace, xfer comes before every lock, which comes before the dismount, then flush, then update, then every unlock (the trace has no write event; step 7 is the copy by construction, and the mutation row below is the causal half);\n- the 'locked and dismounted' line on stderr;\n- afterward Windows has re-read the table: the new volume mounts and its file reads back, and the old volume and known.bin are gone.\nMutation row, measured in this slice and recorded in the mutation table with its run: with the lock set removed, the first write inside the mounted volume fails with ERROR_ACCESS_DENIED, exit 3."

[[slice]]
id    = "s12"
title = "Guards, the renumber race and Ctrl+C on the host"
state = "done"
gate  = "tests/host/device_guard_e2e.ps1"
body  = "A new script with its own host.yml row; the gate of property 2 through the exe.\nThe real system disk, as disk:N, \\\\.\\PhysicalDriveN and GLOBALROOT: each exits 1 with the guard's words, a probe role=dst line with devnum=, no open role=dst line, and no lock line.\nThe renumber race:\n- ptyrun pauses at the prompt for fixture A.\n- The script detaches A and attaches fixture B, so B takes A's number.\n- The script answers with A's token.\n- Asserted: exit 1 wTargetChanged, no lock line, B's bytes unchanged.\nThen:\n- a source file on the fixture's own volume exits 1;\n- WINDD_TRACE on that volume exits 1;\n- a current directory on that volume exits 1;\n- an image larger than the VHD exits 1, with no lock line;\n- Set-Disk -IsReadOnly exits 1 before the prompt;\n- a second windd --yes writing the raw no-volume VHD during a first copy exits 2 (the sharing violation);\n- Ctrl+C mid-copy through ptyrun exits 4, with the trace order flush, update, unlock and the volume table re-read.\nOpt-in, printed as skipped in CI and run locally before a release: WINDD_E2E_USB_DISK=N writes a real USB stick without --allow-fixed (d1's default-allow branch).\nMutation rows, measured here: the guard call removed (the system-disk vectors go red), the pin compare deleted (the race vector goes red), the flush made conditional again (the trace order goes red)."

[[slice]]
id    = "s13a"
title = "Volume targets: the write path for vol:X and \\\\.\\X:"
state = "done"
gate  = "tests/host/device_write_e2e.ps1"
body  = "A volume target is a VolumeSet of one, from s3a:\n- The lock and the dismount go on the same handle that writes, so any other handle on the volume makes the lock fail.\n- FSCTL_ALLOW_EXTENDED_DASD_IO covers the trailing sectors. It is already applied to volume sources.\n- The guard runs on the volume's disk.\n- deviceWritePlan gets a volume arm.\nGates: a host vector writes a pattern over the VHD's volume byte-exact, and t_open_plan covers the volume arm."

[[slice]]
id    = "s13b"
title = "Retire the volume-target refusal"
state = "done"
gate  = "tests/unit/t_operands.nim"
body  = "fVolumeTarget, its refusal, its help text and its goldens retire, and so does t_device_target_stop's vol:C half. Afterward, a grep for fVolumeTarget finds nothing."

[[slice]]
id    = "s14"
title = "Lock contention: retry, then say what holds the volume, and stop"
state = "done"
gate  = "tests/host/device_contention_e2e.ps1"
body  = "Under d2, this slice opens with a half-day spike on the host: the handle-table walk on a guard thread, and how it fails. Its result is recorded here before the slice is briefed.\nThen a new module holds the walk. Its pieces:\n- NtQuerySystemInformation and NtQueryObject, in the existing ntdll block;\n- OpenProcess and QueryFullProcessImageNameW;\n- a generic DuplicateHandle (the current one is typed to ThreadHandle);\n- SYSTEM_HANDLE_INFORMATION_EX, its entry, and OBJECT_NAME_INFORMATION, each with layout asserts. These are x64 layouts: windd builds x64 only, and the asserts hold that.\nContainer gate t_holders: the walk finds its own PID holding a scratch file.\nlockplan's vBusy is then rendered: exit 2, the volume, and its holders. When the walk fails, the message names the volume and points to Resource Monitor.\nHost script, with its own host.yml row: a PowerShell child holds a file on E: open during the run. Asserted: exit 2, the message names the child and its PID, the volume is still mounted with its data, and no byte is written.\nSpike result (2026-11-08): the walk stands, with two changes to the pieces above. (1) Before naming a duplicate, ask GetFileType and name only FILE_TYPE_DISK: it is FileFsDeviceInformation, which the I/O manager answers without the file-object lock, and it blocked on none of 12k handles here, while NtQueryObject(ObjectNameInformation), GetFinalPathNameByHandleW, FileNameInfo, GetFileInformationByHandle and even FileModeInformation all block forever on a handle with a synchronous I/O in flight (a pipe in ConnectNamedPipe or ReadFile, a directory in ReadDirectoryChangesW). Without the filter a walk here met 110 such handles; with it, one to four (directory watchers). (2) The guard thread runs the whole loop and publishes a progress index; the caller abandons it when the index stalls for 200 ms (the slowest honest name was 15 ms) and starts another at the next handle, so a hang costs one handoff, not every handle. Measured unelevated on the host: 275k handles, an 11 MB reply, 47 ms per snapshot; 21k File handles in 711 processes; a whole walk 0.36-0.43 s, and it found a child holding D:\\ plus explorer.exe, each with pid, image and NT path. A handle is on a member volume when its NT name is the member device (\\Device\\HarddiskVolumeN) exactly or followed by a backslash; the volume serial is rejected (the call that reads it blocks, fails on a handle to the volume device itself, and a volume without a file system has none). The GrantedAccess skip list is rejected: 0x0012019f is a GENERIC_READ|WRITE file, the holder we most want. Unelevated, 168 of 711 processes refuse PROCESS_DUP_HANDLE (System, csrss, lsass, MsMpEng, SearchIndexer, most svchost); they are counted, and SystemProcessInformation names them without a handle. Elevated behaviour is unmeasured: the slice enables SeDebugPrivilege first, after which only protected processes stay out. Restart Manager and FileProcessIdsUsingFileInformation take a file, not a volume (the latter on a volume handle lists nearly every process), so neither replaces the walk. The walk runs once, after the retries are exhausted, outside s6's budget."

[[slice]]
id    = "s15"
title = "A stop during a device write is the stop: the cancellable region is each blocking call, not the session"
state = "done"
gate  = "tests/unit/t_device_write_session.nim"
body  = "Found by the wiring audit (2026-11-08, lens 1). cli.nim:302 wraps the whole writeSession, copy included, in `cancellable`, while every other path keeps the region one blocking call wide (cli.nim:65-73 blockingStep; cli.nim:225 copyToFile runs copy outside it; interrupt.nim:13-16 states the invariant).\nConsequences on a real run:\n- A Ctrl+C during step 5's re-enumeration (devicewrite.nim:178 realVolumesOn -> win32inventory.volumesOn, stop-less synchronous calls through devquery's noStop) aborts a call with 995. That surfaces as setupFailure (devicewrite.nim:332), exit 2 'enumerating volumes ... (error 995)', instead of exit 4 'interrupted before the copy started'.\n- During the copy the repeated cancel can abort WriteConsoleW (output.nim:40-61), so a progress or notice line can vanish.\nWire: the region moves into writeSession around each blocking call (open, pin and extent reads, each lock control and wait, the device-number read), and volumesOn and step 7 stay outside it, as copyToFile does. Step 2 and step 5 failures are built through setback.setbackOf(err, stop), so an aborted call under the stop is sbStopped.\nDone when t_device_write_session shows a stop raised inside step 5's port ends as the stop (exit 4 class, nothing written, locks released), and cli no longer wraps writeSession."

[[slice]]
id    = "s16"
title = "An unread boot fact refuses every disk it could be about"
state = "done"
gate  = "tests/unit/t_guards.nim"
body  = "Found by the wiring audit (2026-11-08, lens 2). The RFC's Guards section (0002 'It fails closed: a fact it could not read refuses the disks it could be about') and guard.nim:8-12 declare fail-closed. But unreadOf (guard.nim:112-113) refuses an unread boot fact only on the disk hosting the system volume, which gkSystem already refuses (guard.nim:130-133). So boot = none refuses nothing; t_guards.nim:416 pins the narrowing.\nOn a machine whose firmware system partition is on another disk (a second-disk ESP, a BIOS-era boot disk), a failed SystemPartition read plus a failed \\\\ArcName fallback leaves that disk clearable through --allow-fixed and the prompt.\nWire: unreadOf treats sys.boot.isNone like the other facts, refusing every disk as ukFact srBoot. refusal.nim's unreadWords and t_guards' oracle and its :416 test follow.\nDone when t_guards shows boot = none refuses a disk that hosts neither the system nor the boot volume."

[[slice]]
id    = "s17"
title = "The phase says 'during the copy' only once the copy has begun"
state = "done"
gate  = "tests/unit/t_device_write_session.nim"
body  = "Found by the wiring audit (2026-11-08, lens 1). cli.nim:301 sets phase = phDuringCopy before writeSession, so a Defect at the open, pin, plan, lock or re-enumeration prints 'internal error during the copy ...; the target may be partial' (errors.nim:149) with nothing written. The fact that step 7 began is Session.copied (devicewrite.nim:267, 342), read only by cleanup. The s9c handoff bullet recorded the over-claim; it was not closed.\nWire: the session advances the phase at step 7, through a var Phase parameter or a port beside notice, and cli sets phDuringCopy only through it. Natural to land with s15, which reshapes the same call.\nDone when a Defect raised by a pre-copy port reads as before the copy and one raised in the copy reads as during it."

[[slice]]
id    = "s18"
title = "The system disk by its volume spellings on the host"
state = "done"
gate  = "tests/host/device_guard_e2e.ps1"
body  = "Found by the wiring audit (2026-11-08, lens 2). Property 2's gate s12 is 'the real system disk by every spelling', and the RFC (Identity) says volume spellings meet the same guard. device_guard_e2e.ps1:390 runs three disk spellings only: no vol:C, \\\\.\\C: or \\\\?\\Volume{...} vector against the system disk. The product path is wired (admit.nim:60-65 -> guardTarget(tkVolume) -> guard over the whole disk -> gkSystem) and t_guards holds it in the container. But the host has never shown 'refused (system)' for a volume spelling, nor that the volume probe's diskPinThroughDisk (probe.nim:65) reads a real system disk's pin.\nWire: add the system volume's letter (vol:C and \\\\.\\C:) and its GUID path to $spellings, with the same assertions: a probe line with devnum=N, no prompt, no open role=dst, no lock.\nDone when host.yml shows the volume vectors green."

[[slice]]
id    = "s19"
title = "Every mutation-table row measured, on the elevated runner"
state = "done"
gate  = "tests/host/device_write_e2e.ps1"
body  = "Found by the wiring audit (2026-11-08). The Definition of done asks for 'a mutation table whose every row is measured'; the four s11/s12 rows are unmeasured. The table also has no rows for:\n- s13a: the volume extent compare (devicewrite.nim:292), the volume arm of stillConfirmed (devicewrite.nim:214-219), and the lent-lock exclusion (openplan.nim:175 with devicewrite.nim:311);\n- s14: the busy-exhausted walk (devicewrite.nim:316-321);\n- the four mutations device_write_e2e.ps1:52-62 records: answer accepting any line, wNoTerminal dropped, prompt on stdout, fixed waved through.\nRow 3's procedure is now ambiguous: there are two wTargetChanged returns, devicewrite.nim:292 (volume) and :297 (disk); the race needs :297.\nMeasure: the GitHub windows-2025 runner is elevated, so each row is a throwaway branch carrying the one mutation, dispatched with gh workflow run host.yml --ref <branch>. The expected red is recorded with its run id, and the branch is deleted.\nDone when every row names its slice, its mutation and the run that measured it red."

[[slice]]
id    = "s20"
title = "The RFC and the help say what the code does"
state = "done"
gate  = "tests/unit/t_golden.nim"
body  = "Found by the wiring audit (2026-11-08, lens 3 and lens 1). Text fixes, no behaviour change.\nRFC:\n- s2c's gate names tests/unit/t_guard.nim, which does not exist; it should be t_guards.nim.\n- The Design's phase order lists 'open the source' before 'probe the target'; cli probes both first (cli.nim:129-145, 338).\n- Phase order step 7 says 'sharing read only'; a volume target shares read and write (openplan.nim:175).\n- 'The prompt prints the canonical disk:N'; it prints 'to write disk N:' (guard.nim:290-304).\n- The Testing recipe names Mount-TestVhd -WaitForVolume, which the script does not use.\n- Property 1 claims a whole-disk byte-exact readback; s11 measures the bytes outside the partition and the image's extents, because the update mounts the new volume (device_write_e2e.ps1:25-31, 549-565). Reword it to what is measured, citing s13a's whole-partition RAW vector (device_write_e2e.ps1:662).\n- Property 1's 'before the first write' is inferred from xfer, lock and dismount order (the trace has no write event); say so.\n- s7b says 'a failed unlock is recorded' (win32lock.nim:131-136 ignores it).\n- s6's port signatures differ from lockplan.nim:111, 129.\nhelp.nim and errors.nim:122-124 (the help golden moves):\n- lock contention: 12 attempts over about 15 s, then exit 2 naming the holders;\n- a legend for the GUARD column of list;\n- the 'locked and dismounted' line and the exit-0 update warning.\nAlso: Confirmed.how (guard.nim:254-256, 276) has no reader outside t_confirm. Hand it to /zero-tech-debt, or give it a trace field; it is not wired here.\nDone when the help golden carries the new lines and each RFC line above matches the cited code."

[[slice]]
id    = "s21"
title = "A Defect after a device copy reads as after the copy"
state = "done"
gate  = "tests/unit/t_device_write_session.nim"
body  = "Found by the second wiring audit (2026-11-09, lens 1). Kind 2, partial consumer set. The file path sets phase = phAfterCopy the moment copy returns (cli.nim:226). The device session returns from steps after copy (devicewrite.nim:370) with the phase still phDuringCopy, and cli sets phAfterCopy only after writeSession returns (cli.nim:315), after flush, update, release and close have run. So a Defect in cleanup (the flush, the afterFlush hook, the update ioctl, release) prints 'internal error during the copy ...; the target may be partial' (errors.nim:149) when every byte was written. RFC-0007 promises the message says whether the copy phase had completed.\nWire: the session sets phase = phAfterCopy right after copy returns, before cleanup, and the module doc's phase sentence follows.\nDone when a t_device_write_session row with a Defect raised in a cleanup port (flush or update) reads phAfterCopy, and the s17 rows still read phBeforeCopy and phDuringCopy."

[[slice]]
id    = "s22"
title = "The lock's own volume open is a cancellable region"
state = "done"
gate  = "tests/unit/t_win32lock.nim"
body  = "Found by the second wiring audit (2026-11-09, lens 1). Kind 2. devicewrite.nim:48-51 and interrupt.nim:8-11 state the rule: every blocking call of the pre-copy phase is its own cancellable region. s15 wrapped every session read and win32lock.realControl (win32lock.nim:94). But a disk target's per-volume CreateFileW in lockSet (win32lock.nim:166, port.open -> realOpen:88, synchronous, no stop) is outside any region, and LockPort.open takes no stop. A Ctrl+C while that open blocks (a volume mid-mount, a device going away) is seen only after the open returns.\nWire: LockPort.open takes the stop. realOpen runs createFile under cancellable(stop, ...), as realControl does. lockSet classes stop.aborted(opened.error) as stopped, not as outcomeOf's vFailed (exit 2).\nDone when a fake-port row in t_win32lock shows an open failing with 995 under the stop ends the lock set as stopped, with every lock already held released, and the same failure without a stop is still vFailed."

[[slice]]
id    = "s23"
title = "The host gate measures the boot role and the volume spellings' no-prompt claim"
state = "done"
gate  = "tests/host/device_guard_e2e.ps1"
body  = "Found by the second wiring audit (2026-11-09, lenses 2 and 3). Kind 7.\n(1) The volume spellings' no-prompt assertion is vacuous. Test-SystemRefused (device_guard_e2e.ps1:345-351) computes noPrompt with Get-PromptToken (:282-287), whose regex matches only 'to write disk N:'. A volume prompt reads 'to write volume C: on disk N:' (guard.nim:293-297). Mutation run 42667264698 (guard removed) shows the three volume spellings' no-prompt vector still ok while their exit-1 vector went red.\n(2) The boot role is never observed through the exe. The script picks Get-Disk IsSystem (:388), which is the disk holding the firmware system partition: the RFC's boot role, read from SystemPartition (win32system.nim:118-133). It then asserts the literal 'refused (system)', which holds only because the ESP and C: share the runner's disk. No vector targets the ESP's own volume. Nothing asserts that the system trace line's boot= device is the ESP as QueryDosDevice spells it, which is the match guard.hostsOf relies on. On a machine whose ESP is on another disk, that disk's only protection is gkBoot, and a spelling drift in bootVolume would leave it writable with no gate red. list_e2e.ps1:263-267 has the same literal oracle.\nWire: in device_guard_e2e:\n- a prompt matcher for both the disk and the volume form, as device_write_e2e.ps1:248-253 has;\n- the ESP targeted by its GUID path, with the same assertions;\n- the expected word derived from the roles the disk hosts, first in role order (IsBoot is system, IsSystem is boot, then pagefile), not the literal 'system';\n- the system line's boot= asserted equal to the ESP's NT device.\nThe same oracle fix goes into list_e2e. Mutation row 2's wording follows: six spellings, and which vectors go red for the volume spellings.\nDone when host.yml shows the ESP vectors green and boot= matched, and a mutation.yml run of row 2 shows the volume spellings' no-prompt vector red."

[[slice]]
id    = "s24"
title = "The RFC, the script headers and the module headers say what the code does (second audit)"
state = "done"
gate  = "tests/unit/t_golden.nim"
body  = "Found by the second wiring audit (2026-11-09, lens 3). Text, no behaviour change.\n- device_write_e2e.ps1:71-72 and device_guard_e2e.ps1:72 still say the mutations are not yet measured and need a local elevated run. Point them at the RFC's Mutation table and mutation.yml.\n- The s8b body's writeSession signature (Locker, realLocks, an exported realOpen) does not exist. Match devicewrite.nim:399-404. The Design block's parameter order follows.\n- The s8b body's step 10 and Phase order step 15 state IOCTL_DISK_UPDATE_PROPERTIES unconditionally. A volume target skips it (devicewrite.nim:388).\n- 'What the user sees' lists a verify trace line. windd.exe never writes one, because cli passes no afterFlush (RFC-0004's seam). Say so.\n- cli.nim:1 says it is 'the only module that prints'. devicewrite's default notice sayErr prints the locked-and-dismounted line. Reword the header, or have cli pass the notice.\n- The s6 body's verdict list lacks vStopped (lockplan.nim:75), which the Exit table's stop row depends on.\nDone when each line above matches the cited code, and t_golden is green (unchanged unless the help moves)."

[[slice]]
id    = "s25"
title = "Nobody types a token for a copy the size check then refuses: the size refusal runs before the prompt when the source length is known"
state = "done"
gate  = "tests/unit/t_device_write_session.nim"
body  = "Found by the third wiring audit (2026-11-10, at 51afa4c). The RFC (Phase order, 'Nothing disruptive before the confirmation') says nobody types a token for a copy that is then refused. But the size refusal runs in session step 3 (devicewrite.nim:320-322), after answer (cli.nim:277). An image too big for the disk is refused with 'the write needs N bytes' only after the token is typed.\n- Wire the same plan() check against the clearance's disk or volume size, the source length and seek=, before promptText, whenever the source length is known.\n- Step 3 stays, as the race backstop.\n- A source of unknown length (a stream) keeps today's behaviour, and the RFC says so.\nDone when:\n- a container row (the confirm or session seam) shows a too-big known-length source refused with no prompt and no token read;\n- device_write_e2e gains a vector 'image larger than the target: refused before the prompt';\n- the RFC sentence is true as written."

[[slice]]
id    = "s26"
title = "The lock does not open a volume once the stop is up, and a test holds the real lock open and controls as cancellable regions"
state = "done"
gate  = "tests/unit/t_win32lock.nim"
body  = "Found by the third wiring audit (2026-11-10, at 51afa4c). Lens 1, findings F1 and F2.\n- F2: win32lock.nim:167-168 calls port.open with no stop.stopped check, unlike blocking (devicewrite.nim:286-293) and ioctl (devquery.nim:60). interrupt.nim:14 states 'none starts once the flag is up'. Add the check: sbStopped, finished, continue. Add a fake-port row where the stop is already up and the log shows no open.\n- F1: no gate holds that realOpen and realControl (win32lock.nim:90-96) run under cancellable. The s22 row's fakeOpen trips the stop itself. Add a t_win32lock row that drives realPort.open on a path whose open blocks, using teststop.nim's oplock helper and t_interrupt_handler's press helpers, with the real handler installed. Assert 995 and stop.aborted.\n- Add a Mutation-table row that drops cancellable from realOpen, measured KILLED in the container."

[[slice]]
id    = "s27"
title = "An internal error after a device copy says what may not have run: the flush, the partition-table update or the unlock"
state = "done"
gate  = "tests/unit/t_errors_render.nim"
body  = "Found by the third wiring audit (2026-11-10, at 51afa4c). Lens 1, finding F3. errors.nim:151-153 phAfterCopy says 'the final flush or the summary did not'. Since s21, a device write reaches phAfterCopy before cleanup, which also runs the update and the unlock (devicewrite.nim:391-397).\n- Give the device path its own words: the flush, the update or the unlock may not have run; replug the device before using it. Either carry the endpoint kind into internalErrorMessage (src/windd.nim:23,28 are its only callers), or reword phAfterCopy to cover both paths. The clear-best is the one that keeps the file path's message exact.\n- Fix the RFC exit table's Defect row, which still says 'during the copy' after step 7.\n- Fix devicewrite.nim:48-50's region list, which omits the lock's volume open."

[[slice]]
id    = "s28"
title = "The guard host vectors name every role a disk hosts, the dump role is exercised through the exe, and a missing precondition fails on the runner instead of skipping"
state = "done"
gate  = "tests/host/device_guard_e2e.ps1"
body  = "Found by the third wiring audit (2026-11-10, at 51afa4c). Lens 2, findings 1 to 3.\n- device_guard_e2e.ps1:500-501 asserts only the first role, so a regression that dropped srBoot from hostsOf (guard.nim:81-92) stays green: the ESP shares disk 0 with C:. Assert the exact roles phrase built from all of Get-HostedRoles, for example 'the system and boot volumes'. Derive dump from CrashControl DedicatedDumpFile so the phrase cannot go falsely red.\n- Exercise dump: set DedicatedDumpFile to a path on F for the run, expect 'refused (dump)' for F's disk and 'GUARD dump' in list, and restore it in finally. host stays container-only (t_guards), as the script says at :64-67.\n- Under GITHUB_ACTIONS, the role-disk-count skip (:423-425), the no-ESP skip (:467) and list_e2e's empty role-disk loop (:280-287) fail instead of skipping. host.yml's PASS prefix also matches 'PASS (N skipped)'.\n- The race vector (:619) prints in the marker whether it reproduced.\n- Done when host.yml is green with these vectors, and one mutation.yml run that drops srBoot from hostsOf is KILLED (a new Mutation-table row)."

[[slice]]
id    = "s29"
title = "list's GUARD column shows fixed for a writable fixed disk, observed through the exe"
state = "done"
gate  = "tests/host/list_e2e.ps1"
body  = "Found by the third wiring audit (2026-11-10, at 51afa4c). Lens 2, finding 4. cli.nim:391 passes GuardFlags() to verdict. But list_e2e's fixtures are attached read-only (read-only outranks fixed), and role disks outrank everything, so no gate sees 'fixed' or 'ok' in list. A mutant passing allowFixed: true in list survives.\n- Add a third fixture attached -ReadWrite and made writable, expecting GUARD fixed.\n- Add a Mutation-table row (list passes allowFixed: true) and measure it on mutation.yml."

[[slice]]
id    = "s30"
title = "The RFC and the script headers say what the code does (third audit)"
state = "done"
gate  = "tests/unit/t_golden.nim"
body  = "Found by the third wiring audit (2026-11-10, at 51afa4c). Text only.\n- s8a's deviceWritePlan signature: the code is deviceWritePlan*(c: Confirmed; writeThrough = false): DevicePlan (openplan.nim:156).\n- 'The session re-reads the pin on the write handle' holds for a disk only. A volume target reads its extent on the write handle, and the disk pin through a zero-access open by number (devicewrite.nim:135-137, 313).\n- 'The prompt shows the disk exactly as windd list does': the prompt's GUARD cell is ok (guard.nim:302), and the width defaults differ (80 against 120).\n- '--yes prints the same block to stderr': leaves out the status=none exception (guard.nim:305-308).\n- 'The real system disk by every spelling': narrow it to the six spellings run, or add vol:{G} and GLOBALROOT HarddiskVolumeN in s28.\n- The Testing section: New-FixedVhd is the raw builder and New-FormattedVhd the NTFS one; Set-FixtureWritable does not poll.\n- device_guard_e2e.ps1:20's header: IsSystem is the boot role, and it should mention the role-disk loop, the ESP and the boot= vectors.\nDone when each line matches the cited code, and t_golden is green."

[[slice]]
id    = "s31"
title = "s25's size check is held for a volume target: an image that fits the disk but not the volume is refused before the prompt"
state = "done"
gate  = "tests/unit/t_device_write_session.nim"
body  = "Found by the fourth wiring audit (2026-11-11, at 5c05dba). Lens 1, finding F1. openplan.nim:349 sizes a volume target by its extent, else by the disk's pin. The s25 suite (t_device_write_session.nim:772-850) builds every case on confirmedDisk(3), and the s25 host vector is of=disk:N only, so a mutant that sizes every target by c.pin.size survives every gate: vol:E would again be prompted for an image larger than the volume but smaller than its disk.\n- Add a vector on confirmedVolumeTarget(3) (a 63 MiB extent on a 64 MiB disk) with a 64 MiB source: refused, nothing shown, no token read. Add a sibling: a 63 MiB source is prompted.\n- Add a Mutation-table row (sizeCheck sizes by c.pin.size) and measure it in the container."

[[slice]]
id    = "s32"
title = "No lock trace line for an attempt the stop prevents"
state = "done"
gate  = "tests/unit/t_win32lock.nim"
body  = "Found by the fourth wiring audit (2026-11-11, at 5c05dba). Lens 1, finding F3. win32lock.nim:165 appends teLock before s26's stop check (:167-171), so a stop already up traces 'lock vol=... attempt=K' with no open and no FSCTL behind it, and no unlock after it. The s26 fake-port vector checks the call log but not run.events.\n- Emit teLock after the stop check, and assert run.events is empty in the 'a stop already up opens nothing' vector."

[[slice]]
id    = "s33"
title = "The RFC, the guard host script and host.yml say what the code does (fourth audit)"
state = "done"
gate  = "tests/host/device_guard_e2e.ps1"
body  = "Found by the fourth wiring audit (2026-11-11, at 5c05dba).\n- Lens 1, F2: the RFC's 'What else refuses: Too large' (0002:688-690) and the Exit-classes row 'Target too small' (:711) still place the size refusal after the write-open. Reword both to the two-stage statement in the Phase order: a known-length source is refused before the prompt with nothing opened (s25); a stream or a changed target is refused after the open, nothing written (s4, s8b).\n- Lens 2, F1: device_guard_e2e.ps1:483 skips the system volume vectors with Skip, not Skip-OrFail. On the runner that drops four spellings from the role loop and still prints PASS. Use Skip-OrFail, as s28 does for the other runner preconditions.\n- Lens 2, F2: host.yml:21's budget comment says 35 + 25 + 70 min; the host step limit is 75 (host.yml:68).\nDone when host.yml is green and each line matches the cited code."

[[item]]
id       = "guard-policy"
title    = "Which disks may be written without an override flag?"
question = "Beyond always refusing system/boot/pagefile disks, should windd also require an explicit flag to write any fixed (non-removable) disk?"
state    = "resolved"
owner    = "corey"
kind     = "risk"
recommendation = "guard-policy.A"
lean     = "The overwhelmingly common target is a USB stick or SD card. A second internal drive is a rare, deliberate act, and one extra flag there is cheap compared with wiping a data disk because of a wrong digit."
choice = "guard-policy.A"
reason = "Operator pick 2026-11-06: removable/USB/SD writable by default; fixed disks need --allow-fixed; system/boot/pagefile always refused."

[[option]]
id    = "guard-policy.A"
of    = "guard-policy"
title = "Removable/USB/SD by default; fixed disks need --allow-fixed"
cost  = "Some USB SSD enclosures report as fixed and need the flag."

[[option]]
id    = "guard-policy.B"
of    = "guard-policy"
title = "Any non-system disk after confirmation"
cost  = "A typo in the disk number can target an internal data drive, with only the prompt standing in the way."

[[claim]]
id    = "guard-policy.c1"
of    = "guard-policy.A"
text  = "STORAGE_DEVICE_DESCRIPTOR.RemovableMedia is false for many USB SSD enclosures, while BusType reports BusTypeUsb; the guard should key on bus type as well as the removable flag."
basis = "told"

[[decision]]
id       = "d1"
title    = "Guard policy: removable, USB and SD disks by default; fixed disks need --allow-fixed"
state    = "settled"
date     = 2026-11-06
reason   = "Operator pick (guard-policy.A). System, boot and pagefile disks are always refused; any other fixed disk needs --allow-fixed. Per guard-policy.c1, the guard keys on bus type (USB, SD) as well as RemovableMedia, so a USB SSD enclosure that reports itself fixed is not pushed to the flag."
resolves = ["guard-policy"]

[[item]]
id       = "holder-naming"
title    = "How does windd name what holds a volume it cannot lock?"
question = "When FSCTL_LOCK_VOLUME still fails after the retries, should windd find and name the processes holding handles on that volume (which needs the system handle table, since the Restart Manager takes file paths and has no volume resource), or name only the volume and tell the user how to find the holder?"
state    = "resolved"
owner    = "corey"
kind     = "design"
recommendation = "holder-naming.A"
lean     = "Naming the holder is the difference between a fixable message and a dead end, and it is the promise the Testing section makes. Process Explorer and handle.exe show the walk is reliable in practice. Done best-effort, with B's message when the walk fails, it costs a guard thread and one adapter, and the half-day spike settles the risk before any brief is written."
choice = "holder-naming.A"
reason = "Operator pick 2026-11-06: walk the handle table best effort, after a half-day spike; B's message is the fallback."

[[option]]
id    = "holder-naming.A"
of    = "holder-naming"
title = "Walk the handle table: NtQuerySystemInformation(SystemExtendedHandleInformation) and NtQueryObject on a guard thread, best effort"
cost  = "Semi-documented NT calls, a guard thread because NtQueryObject can hang on some handle types, a half-day spike first, and B's message as the fallback anyway."

[[option]]
id    = "holder-naming.B"
of    = "holder-naming"
title = "Name the volume only: 'E: is in use; close programs using it (Resource Monitor, CPU tab, Associated Handles)'"
cost  = "The user hunts for the holder themselves; the Restart Manager is dropped, and the Testing promise narrows to naming the volume."

[[claim]]
id    = "holder-naming.c1"
of    = "holder-naming"
text  = "RmRegisterResources takes file names, service names and process IDs. It has no resource for a volume or its root, so the Restart Manager can name the holder of a known file but not of 'whatever holds E:'."
basis = "inferred"

[[claim]]
id    = "holder-naming.c2"
of    = "holder-naming"
text  = "The RFC promises the holding process by name in the open-file case."
basis = "read"
ev    = ["docs/rfc/0002-device-writes.md#/^names the process [h]olding/"]

[[item]]
id       = "confirm-token"
title    = "What does the user type to confirm an interactive device write?"
question = "The prompt shows the disk's model, size, bus and volumes. To proceed, should the user type back the disk number, or something they can only get by reading the prompt (the last four characters of the serial, or the size when the disk reports no serial)?"
state    = "resolved"
owner    = "corey"
kind     = "design"
recommendation = "confirm-token.B"
lean     = "d1 guards against a wrong digit, and typing the number back repeats that digit: a user who meant disk 2 and typed of=disk:3 types 3 again. A token read off the prompt proves the user looked at the disk being wiped, at the cost of four characters. Scripts are unaffected, since --yes skips the prompt."
choice = "confirm-token.B"
reason = "Operator pick 2026-11-06, on the condition that the prompt shows the token and the user only repeats it."

[[option]]
id    = "confirm-token.A"
of    = "confirm-token"
title = "Type the disk number back"
cost  = "It catches a prompt nobody read, but not a wrong operand: the mistyped number is the one typed back."

[[option]]
id    = "confirm-token.B"
of    = "confirm-token"
title = "Type the serial's last four characters (or the size in GB when there is no serial)"
cost  = "One more thing to read and type; disks with no serial fall back to the size, which two same-model sticks share."

[[claim]]
id    = "confirm-token.c1"
of    = "confirm-token.B"
text  = "d1's lean names the wrong digit as the risk the guard exists for."
basis = "read"
ev    = ["docs/rfc/0002-device-writes.md#/because of a wrong [d]igit/"]

[[decision]]
id       = "d2"
title    = "Holder naming: walk the system handle table, best effort, after a spike"
state    = "settled"
date     = 2026-11-06
reason   = "Operator pick (holder-naming.A). s14 opens with a half-day host spike on NtQuerySystemInformation(SystemExtendedHandleInformation) and NtQueryObject on a guard thread; its result is recorded in s14 before the slice is briefed. When the walk fails, the message falls back to option B's words (the volume, and Resource Monitor's Associated Handles)."
resolves = ["holder-naming"]

[[decision]]
id       = "d3"
title    = "Confirmation token: the serial's last four characters (or the size), shown in the prompt and typed back"
state    = "settled"
date     = 2026-11-06
reason   = "Operator pick (confirm-token.B), on the condition that windd shows the token and the user only repeats it. The prompt prints the token on its own line ('Type 7F3A to write disk 3:'), taken from the same disk block it shows; the user never has to find or derive it. The answer is compared case-insensitively with surrounding whitespace trimmed."
resolves = ["confirm-token"]

[[item]]
id     = "vhd-chain-hosts"
title  = "Does one GET_STORAGE_DEPENDENCY_FLAG_HOST_VOLUMES reply name every host of a differencing VHD chain?"
state  = "resolved"
kind   = "risk"
reason = "Answered on the host (d3df627, host.yml run 43646681766): device_guard_e2e attaches a differencing child in the temp folder whose base lies on F, and windd's own chainHostDevices, run through chainhosts.exe on the child's volume, names both host volumes from one reply. An attach goes through the same driver as a native boot, so the guard's host fact covers a chain's ancestors; the vectors hold it on every run. RFC-0002 review R2."

[[audit]]
id = "wiring-1"
closes = "wiring"
verdict = "proven"
at = "11eb10668617acfbcbc46dfaae378ff7bfb269a2"
owner = "corey"
date = 2026-11-11
reason = "Fourth wiring audit (2026-11-11, at 5c05dba; two lenses). Property 1 traced runCli > admitOperands > writeDevice > confirmDevice > confirmCleared (sizeCheck before the prompt) > writeSession with every port at its product default; device_write_e2e asserts open < xfer < locks < dismount < flush < update < unlock and the byte-exact readback. Property 2 traced every spelling to guardTarget, verdict shared by --list and the write, the pin on the write handle; device_guard_e2e asserts the full roles phrase per role disk. Its five gaps became s31-s33, done at 11eb106 (certified); host.yml run 43031532221 at 11eb106 is green on every script."

[[audit]]
id = "review-1"
closes = "review"
verdict = "pending"
at = "27a9656d6e3a8acbfdcfcf2d1cbcf91991996082"
owner = "corey"
date = 2026-11-11
reason = "All 48 RFC-0002 slices landed and wiring proven at 11eb106 (fourth audit); first code review, surface 011c889..27a9656."
ledger = "0002-review"

[[audit]]
id = "review-2"
closes = "review"
verdict = "floor"
at = "0f4e793ca41da2c7178816bad743546d8254f72e"
owner = "corey"
date = 2026-11-11
reason = "round 10, 0 C/H/M at 0f4e793 (certified 0f4e793; host.yml run 43151053959 at 4da56cd, same code, all 16 gates pass)"
ledger = "0002-review"
+++

# RFC-0002 — Safe device writes: lock, dismount, guard

**Depends on:** RFC-0001 (engine, endpoint classification, disk inventory),
RFC-0007 (the stop machinery, `shielded`, `Why`/`Setback`, rules.list).

## Summary

RFC-0001 refuses device targets. This RFC lifts that refusal safely. The
reason Windows `dd` ports fail partway through writing a USB stick is that
since Vista the storage stack blocks writes to sectors inside a mounted
volume. The writer has to lock and dismount every volume on the disk first,
and hold those locks for the whole copy. windd does this, and adds the guards
a tool that can wipe disks owes its user.

## Load-bearing properties

1. **Writing an image to a physical disk that has a mounted volume succeeds
   and the image lands intact, because windd locks and dismounts every volume
   on that disk before the first write and holds the locks until the last
   write is flushed.**
   - **Observable through windd.exe:** exit 0; after detach, a byte-exact
     readback of the bytes ahead of the partition (the table), the bytes past
     its end, and image.bin's data extents. The whole disk is not asserted
     byte-exact in s11: windd's own update step makes Windows mount the new
     volume, and NTFS rewrites its metadata on a mount
     (device_write_e2e.ps1:25-31). The whole-partition byte-exactness is
     s13a's RAW vector (a pattern written over a volume, read back over the
     whole partition, trailing sectors included).
   - **The trace:** the gate checks the order `xfer` < every `lock` <
     `dismount` < `flush` < `update` < every `unlock`. The trace has no write
     event, so "every lock and dismount comes before the first write" is
     inferred: step 7 is the copy by construction (devicewrite.nim), and the
     first `xfer` line is the earliest evidence of it. The causal half, that
     the locks are what let the write through, is the s11 mutation row.
   - **The cause:** a measured mutation shows the *because*. Without the
     lock set, the first write inside the mounted volume fails with
     `ERROR_ACCESS_DENIED`.
   - **Gate:** s11.
2. **windd never writes a byte to a disk that hosts the system, boot,
   pagefile, dump or VHD host volume.**
   - **The ordinary case:** windd never opens such a disk for write, because
     the guard refuses it from the zero-access probe. Observable: exit 1, the
     guard's words, a `probe role=dst` line with `devnum=`, and no
     `open role=dst` and no `lock` line.
   - **The race:** the disk number moves between the confirmation and the
     write-open. The pin check on the write handle then refuses before the
     first write: exit 1, `wTargetChanged`, no `lock` line, and the other
     disk's bytes unchanged.
   - **Gates:** s2a in the container (every combination of the guard's
     inputs) and s12 on the host (the system disk by six spellings: `disk:N`,
     `\\.\PhysicalDriveN`, `\\.\GLOBALROOT<DOS device>`, `vol:C`, `\\.\C:`
     and `\\?\Volume{GUID}`; and the race). The container has no physical disk, so the guard is
     never reached through the exe there.

## Definition of done

windd.exe, built in the container, run elevated on a local host and on
host.yml, must do all of this:

- image a file onto a VHD with a mounted NTFS volume, intact as property 1
  states it (the bytes outside the partition and the image's extents
  byte-exact), with the trace order of property 1, after which the new
  partition table mounts;
- refuse the real system disk with no write handle and no lock;
- refuse a renumbered disk before any byte is written;
- carry a mutation table whose every row is measured, with the slice and
  the run that measured it, as RFC-0001's does.

A green suite alone is not done. `wiring` moves to `proven` only through
`/wiring-audit`.

## Design

### Phase order

1. Resolve the operands.
2. Probe the target with zero access: the device number and the pin (cli
   probes the source and then the target, both before the source is opened).
3. Open the source, and find where it lives (s3b).
4. Read the inventory and SystemFacts.
5. **Guard**, which includes the self-destruct check.
6. **Confirmation.** When the source length is known, the size refusal
   runs first (plan.spanOf and plan.fits, the derivation and size rule plan() itself applies, over the clearance's
   disk or volume size, the source length and `seek=`). A refused copy shows
   no prompt and reads no token, also under `--yes` and with no console.
7. Write-open: a disk shares read only, a volume shares read and write
   (see Sharing).
8. Check the pin on the write handle.
9. **Plan**, with the size refusal again: the backstop for a target that
   changed, and the only size check for a source of unknown length (a stream).
10. **Lock and dismount** the volume set.
11. Re-check the volume set by the write handle's device number.
12. Copy.
13. Flush.
14. `afterFlush` (the verify seam).
15. `IOCTL_DISK_UPDATE_PROPERTIES`, for a disk target only; a volume target skips it.
16. Unlock, and close.
17. The summary.

The order rests on four points:

- **Nothing disruptive before the confirmation.** Nobody types a token for a
  copy the size check would refuse, when the source length is known (s25:
  device_write_e2e's 'image larger than the target: refused before the
  prompt' and 'the disk is unchanged'). A stream source is refused only at
  step 9, after the token.
- **A write-open with nothing written is harmless.** Opening
  `PhysicalDriveN` for write with `FILE_SHARE_READ` succeeds while volumes
  are mounted: the volume stack holds no file objects on the disk. The
  Vista block applies to each write, not to the open.
- **The guard keys on the device number** read from a handle, never on the
  spelling (0007:1581). So `\\.\PhysicalDriveN`, GLOBALROOT and
  `\\?\Volume{GUID}` targets meet the same guard as `disk:N`.
- **The prompt names the target as `to write disk N:`** (or `volume E: on
  disk N` for a volume target), never as the spelling the operand used.

### Types: the one write plan for a device needs a `Confirmed`

The chain holds by construction:

```nim
# guard.nim (pure): minted here, read anywhere through accessors
guard*(t: DiskInfo; unmapped: openArray[VolumeInfo]; probe: DiskPin; src: SourcePlace; sys: SystemFacts;
       flags: GuardFlags): Result[Clearance, Refusal]                    # s2a
answer*(c: Clearance; yes: bool; typed: Option[string]):
       Result[Confirmed, Refusal]                                        # s5
# openplan.nim (pure)
deviceWritePlan*(c: Confirmed; writeThrough = false): DevicePlan         # s8a
# devicewrite.nim (I/O)
writeSession*(c: Confirmed; spelling: string; writeThrough: bool;
              req: PlanRequest; src: Ended[rSrc]; ...):
       Result[Finished, Setback]                                         # s8b
```

- `Clearance` and `Confirmed` are `requiresInit` with private fields, and
  both live in guard.nim, because Nim's privacy is per module. Other
  modules read them only through accessors, which mint nothing.
- **What the types hold:** the one open plan with `GENERIC_WRITE` for a
  device comes from a `Confirmed`.
- **What they do not hold:** that no endpoint anywhere has `cWrite`.
  `Endpoint.init` is exported, and the test endpoints mint `cWrite`.
- `win32device.openDevice` keeps taking its role and caps from the plan.

### Identity pin

The disk the user confirmed must be the disk that is written. Three opens
are joined: the inventory row (opened by number), the probe (by spelling)
and the write handle.

- **What is pinned:** the MBR signature or GPT disk GUID (or "raw, no
  signature" for a blank disk), the serial, and `DISK_GEOMETRY_EX.DiskSize`.
  All three can be read with `caAny`, so the zero-access probe can read
  them.
- **Inventory against probe:** the guard compares the inventory row's pin
  with the probe's (s9b). The two are joined by device number.
- **Probe against write handle:** for a disk target the session re-reads
  the pin on the write handle (s8b). A volume target reads its extent on the
  write handle, and the disk's pin through a zero-access open by number.
- **Once the locks are held:** the volume set is enumerated again by the
  write handle's device number. It must name the same GUID set
  (`wVolumesChanged`).
- **Any mismatch:** a refusal, with nothing written.

### Volume set

The volume set is every volume with an extent on the target disk, from the
inventory RFC-0001 already builds (s3a).

- **Refused:** a disk with a volume whose extents or NT device name could
  not be read, or with a volume that has extents on another disk.
- **Refused by s2a:** a Storage Spaces pool member or an LDM dynamic disk,
  which shows no volume of its own.
- **The direct-write rule:** a write through the disk handle is allowed
  outside every volume's extents (the MBR, the GPT headers, the backup GPT
  at the end, unrecognised partitions). Inside an extent it is allowed only
  if that volume is locked, dismounted or RAW.
- **Why the locks are held for the whole copy:** a dismount without a held
  lock is undone by the next opener (Explorer, the indexer, Defender).
- **Unlock after the update:** `IOCTL_DISK_UPDATE_PROPERTIES` can remove the
  old volumes' devices, so an unlock that then finds no device is not an
  error.

**Alternative rejected: taking the disk offline**
(`IOCTL_DISK_SET_DISK_ATTRIBUTES`, as diskpart does). It removes every volume
and blocks auto-mount without per-volume handles, but removable media cannot
be taken offline, so it would be a second path for the uncommon case. Lock
and dismount work everywhere; offline can be reopened if s14's vectors show
the lock path is weak.

### Write

The engine is unchanged (RFC-0001 promised this). A device has no
`cResize`, so the truncate and the end-of-file step are skipped.

- **Tail bytes:** plan treats a target without `cResize` as `eofKeep` (s4).
  The rest of the last sector keeps the disk's old bytes, as GNU dd does on
  a device; it is not zero-filled. On a 4Kn target that is up to 4095
  bytes. The size refusal compares the length rounded up to the unit.
- **conv=:** `conv=excl` with a device target is a usage refusal.
  `nocreat`, `notrunc` and `oflag=direct` are accepted and have no effect.
- **No forced write-through.** `FILE_FLAG_WRITE_THROUGH` on a disk handle
  sets FUA on every request, which USB and SD bridges ignore or pay heavily
  for. It buys nothing over the flush at the end. `oflag=sync` stays the
  user's choice.
- **The flush is unconditional** for a device target, whatever `conv=fsync`
  says. It comes before the verify seam, the update and the unlock, and
  cli's `copyClass` classes its failure (exit 3, which beats a stop).
- **Sharing:** a disk target opens `FILE_SHARE_READ` only. A disk with no
  volumes has nothing to lock, so the sharing violation is what stops a
  second writer. A volume target opens `FILE_SHARE_READ | FILE_SHARE_WRITE`:
  an open that excludes writers fails with a sharing violation while the
  file system has files open on the volume, before the lock is tried (s14's
  first host run). For a volume the lock on the write handle is the
  exclusion, taken before the first write; a lock that never succeeds is
  exit 2 with nothing written.
- **The verify seam:** `afterFlush` runs while the locks are held. RFC-0004's
  verify after a device write runs there, before Windows remounts the
  volume and NTFS writes its log or a colliding disk signature is
  rewritten.

### Guards

The guard is one pure decision (s2a) over:

- the inventory row;
- the probe's pin;
- where the source lives (s3b);
- `SystemFacts` (s1b);
- the flags.

It fails closed: a fact it could not read refuses the disks it could be
about. How each fact is found is s1b's body. The boot disk is the disk of
`HKLM\SYSTEM\Setup\SystemPartition`, which works unelevated on BIOS and
UEFI, so the common case is never "unread".

**What else refuses:**

- **Too large:** a write larger than the target is refused by plan (s4),
  in two places. For a copy of known length (a source of known length, or a
  stream bounded by `count=`) the refusal runs before the
  prompt, with nothing opened for write (s25, plan.spanOf, plan.fits). For a
  stream with no `count=`, or a target that changed after the confirmation, it runs after
  the write-open and before any lock or byte. Both cover `seek=`, and a
  volume target is sized by its extent, not its disk.
- **Self-destruct (s3b):** keyed on the source's NT volume device or its
  disk, never on the volume serial, which clones share. It also covers the
  places where windd itself holds a handle that would defeat the lock: the
  trace file, the current directory, and windd.exe's own image.

**An unknown source size** (an RFC-0006 stream: gzip's ISIZE is mod 2^32,
and a zstd frame's size is optional) cannot be checked up front.

- RFC-0002 has no such source: every source here has a length.
- A non-file source's `SourcePlace` is `none`, which never hits, so RFC-0006
  does not reopen the check.
- The first RFC-0006 slice that writes a stream to a device owns the
  runtime words for running off the device's end.

### Exit classes

| Event | Class | Where |
|---|---|---|
| Guard refusal, source on target, pin mismatch at the probe | 1, refusal, nothing opened for write | s2a, s3b |
| Wrong or empty token; no console and no `--yes` | 1, refusal | s5 |
| Target too small for a copy of known length (a source of known length, or `count=`) | 1, refusal, nothing opened for write, no prompt | s25 |
| Target too small for a stream with no `count=`, or a target changed since the confirmation; pin mismatch on the write handle; volume set changed | 1, refusal, opened, nothing written | s4, s8b |
| `conv=excl` with a device target | 1, usage | s9c |
| Lock or dismount failed after the retries; sharing violation | 2, setup failure (`setupOps`) | s7b, s8b, s14 |
| Write or flush failed | 3; the target is the confirmed prefix | engine, s8b |
| `IOCTL_DISK_UPDATE_PROPERTIES` failed after a good flush | 0 and a warning line. The bytes are on the media; replug, or for a fixed disk `Update-HostStorageCache` | s8b |
| Unlock failed (the device is already gone) | not an error | s7b |
| Ctrl+C before the copy, inside the session (open, pin, plan, lock, re-enumeration) | 4, `interrupted before the copy started`; nothing written, the locks released | s15 |
| Ctrl+C | 4. The in-flight write completes, then flush, verify, update and unlock run on the quiet signal (`shielded`), then the summary | s8b, s12 |
| Second Ctrl+C | the process ends at once (help says so). Process exit closes the handles and so unlocks the volumes; the update does not run, so replug | s8b |
| Defect | 6, the message only. It reads `before the copy started` until step 7 begins, and `during the copy` while the copy runs. Once the copy returns, it reads `after the copy`. For a device target, it also says that the flush, the partition-table update (disk targets) or the unlock may not have run, and to replug the device before using it (`phAfterDeviceCopy`, s27). Process exit closes the handles and unlocks the volumes | s8b, s21, s27 |

### Confirmation

The prompt shows the disk as `windd list` does, with its volumes, then
`Type <token> to write disk N:`. Its GUARD cell always says `ok`, and its
default width is 80 columns where `windd list` uses 120.

- **The token (d3):** cut from the SERIAL cell as printed, or the SIZE cell
  when the serial is `-`. The user only repeats what is shown.
- **A Ctrl+C at the prompt** exits 4.
- **`--yes`** skips the prompt but prints the same block to stderr, unless
  `status=none`.

### Contention

When the lock still fails after the backoff, windd exits 2 and says what
holds the volume, by walking the system handle table (d2, best effort). If
the walk fails, the message names the volume and points to Resource
Monitor.

### What the user sees

- **Trace** (`WINDD_TRACE`):
  - the `probe` line gains `devnum=`;
  - new lines: `lock vol=\\?\Volume{G} disk=N attempt=K`, `dismount vol=`,
    `verify`, `update disk=N` and `unlock vol=` (s7a). The session (s8b)
    writes them. `verify` appears only when a caller passes `afterFlush`;
    cli passes none (RFC-0004's seam), so windd.exe never writes it.
- **Stderr**, unless `status=none`: `locked and dismounted E:, F: on disk N`
  before the copy.
- **Stderr, under every `status=`:** a warning line if the update fails. It
  reports a fault, not a statistic, as the flush error does (code review F4,
  2026-11-11). It claims a written and flushed disk only after an ended copy
  and a good flush; otherwise it says only that Windows did not re-read the
  partition table, and to replug the disk.
- **`windd list`**: the GUARD column (s2b).
- **help**: the switches (s9a), the exit table from `exitDoc` (s9c), and a
  Notes line. After writing an image Windows cannot mount, Explorer's "format
  this disk?" prompt is expected, and should be declined.

### Platform

windd builds x64 only. The NT structures s1b and s14 read are x64 layouts,
held by win32types layout asserts.

### Out of scope

- `--eject` (`IOCTL_STORAGE_EJECT_MEDIA` after the unlock).
- BitLocker To Go and ReFS volumes need no special case: they lock and
  dismount like NTFS.
- The Windows Recovery Environment partition is not a guard fact: it is
  unmounted, and overwriting it breaks recovery, not the running system.

## Slicing

s0a comes first (Corey, 2026-11-02). s0b, s0c and s0d run in their own
worktrees beside the product slices, off the critical path.

| Slices | What they build |
|---|---|
| s1a, s1b | The inputs: disk pin and attributes, system facts |
| s3a, s3b | Volume set and source place |
| s2a | The guard |
| s2b | The guard live through `windd list` |
| s4 | Size refusal and tail |
| s5 | Confirmation |
| s6 | Lock plan |
| s7a, s7b | The lock operations and their adapter |
| s8a | The device write plan |
| s8b | The write session |
| s9a, s9b | The switches and the probe's device number |
| s9c | Disk targets through windd.exe, and the refusal's retirement, in one commit |
| s9d | The hints |
| s10a | The host console driver |
| s10, s11, s12 | The properties proven on the host |
| s13a, s13b | Volume targets |
| s14 | Contention |

No commit lets windd.exe write a disk without the guard and the
confirmation. Every new module is classified in rules.list in the slice
that creates it:

- **The pure set:** guard and lockplan.
- **A `raises` row:** win32system, win32lock, devicewrite, and s14's walk.

RFC-0007's blocking table (0007:749-755) names this RFC's slices by their
pre-round-1 ids: image is s11, confirmation is s5 and s10, volumes are s13a,
and contention is s14.

## Testing

Host E2E reuses RFC-0001's VHD fixture:

- `New-FixedVhd` (a raw fixed VHD) or `New-FormattedVhd` (Storage cmdlets,
  NTFS, a letter);
- `Mount-TestVhd -ReadWrite`, then `Set-FixtureWritable` (device_write_e2e.ps1),
  which checks the disk's identity, clears the offline and read-only flags,
  and checks again, without polling;
- `Test-VhdDiskIdentity`, before anything is written.

The image is a second formatted VHD's bytes, so the write carries a real
partition table. Console and Ctrl+Break vectors run through `ptyrun.exe`
(s10a).

The host gate is three scripts, each with its own host.yml row and a
300-second cap:

- device_write_e2e (s10, s11, s13a);
- device_guard_e2e (s12);
- device_contention_e2e (s14).

"No handle opened for write" is observed through the trace: a
`probe role=dst` line and no `open role=dst` line, as `Test-Refused` in
tests/host/device_e2e.ps1 already asserts for sources.

The fixture is a fixed disk (file-backed virtual), so d1's default-allow
branch for USB and SD is held in CI only by t_guards. A real stick is an
opt-in local vector (s12). The open-file case
names the process holding the volume (d2).

## Mutation table

Every row is measured in the slice named, and its run id or red test is
recorded here when it lands. s19 measures every row on the elevated runner
through `.github/workflows/mutation.yml`: a throwaway `mut/<id>` branch
carrying the row's one mutation, cut from a commit that holds the workflow,
dispatched with the row's gate script (`gh workflow run mutation.yml --ref
mut/<id> -f script=<gate>`); the run's FAIL vectors are the measurement, its
marker line reads `MUTATION-GATE <gate>: KILLED (exit N)`, and the branch is
deleted. A row whose host gate has no vector for the mutation says so and
names the container test that is red instead.

| Mutation | Expected | Slice | Measured |
|---|---|---|---|
| Lock set removed (`devicewrite.steps` step 4, the `lockSet` call through `s.holding = true`, deleted) | the first write inside the mounted volume fails with ERROR_ACCESS_DENIED: exit 3, `(error 5)`, no `lock` or `dismount` line | s11 | KILLED: mutation.yml run 42666761911 (2026-11-09, at 069b0f2 plus the one mutation). Gate `device_write_e2e`; the red is `s11: exit 0`, whose FAIL line carries the code, the stderr and the trace (and `s13a: exit 0`, the volume written unlocked) |
| Guard call removed (guard.nim's `guard` mints the clearance without consulting `verdict`) | the system-disk vectors reach the prompt: the block appears and the refusal is `needs a console`, not the guard's words. The vectors never pass `--yes` on the system disk, so the mutant is never let reach `open role=dst` there | s12 | KILLED: mutation.yml run 42688166401 (2026-11-09, at e01e52d plus the one mutation; the first attempt broke in the build because the runner's Docker engine was down, and the re-run measured). Gate `device_guard_e2e`. The red is `system disk of=<spelling>, every place on F: exit 1 with 'refused (<word>)'` and `..., every place on F: probe role=dst devnum=N, no prompt, no open role=dst, no lock`. It holds for every spelling of every role disk: `disk:N`, `\\.\PhysicalDriveN`, `\\.\GLOBALROOT<dos>`, `vol:C`, `\\.\C:`, C:'s GUID path and the ESP's GUID path on disk 0, and the three disk spellings of disk 1, the runner's pagefile disk. The as-run vectors stay green where a place refusal, ranked ahead of the verdict, fires first. The earlier run 42667264698 (at 069b0f2) found the volume spellings' no-prompt half vacuous, because the prompt matcher knew only the disk form. s23 gave it the volume form, and in this run those vectors went red. |
| Disk-pin compare on the write handle removed: in devicewrite.nim's `steps` (step 2), the `wTargetChanged` return after the pin read, `pinRead.get.get != c.clearance.pin`; not the volume extent compare, `ex.get.get != extent.get`, which is s13a's row below | the race vector writes B: exit 0 and B holds A's image | s12 | KILLED: mutation.yml run 42666691528 (2026-11-09, at 069b0f2 plus the one mutation). Gate `device_guard_e2e`; the red is `race: exit 1, target changed while opening` and `race: B's bytes are unchanged (PhysicalDriveN)`, in a run where B took A's number (otherwise the vector is skipped, the run says nothing of this row, and it is dispatched again) |
| Flush made conditional on a flag the vectors do not pass (devicewrite.nim's `cleanup` flushes only under oflag=sync) | the trace order goes red: no `flush role=dst` line before `update` | s12 | KILLED: mutation.yml run 42666625079 (2026-11-09, at 069b0f2 plus the one mutation). Gate `device_guard_e2e`; the red is `Ctrl+C mid-copy: trace has xfer, a lock, one dismount, one flush, one update and one unlock` (no flush line) |
| Volume extent compare on the write handle removed (`steps` step 2, the `wTargetChanged` return after `ex.get.get != extent.get`) | a volume swapped under the letter between the confirmation and the open is written. No host vector swaps a volume, so the host gate is expected to let this mutant survive; the red is t_device_write_session's `the extent on the write handle is not the confirmed one: wTargetChanged before the disk's pin is read` (container) | s13a | KILLED: t_device_write_session red on mut/s13a-extent (container, 2026-11-09): 1 test failed, `the extent on the write handle is not the confirmed one`. Gate `device_write_e2e`, expected `SURVIVED`; the row's measurement is the container test named, red on the branch |
| Volume arm of `stillConfirmed` always true (`steps` step 5) | a volume moved or gone once the lock is held is written anyway. No host vector moves a volume under a held lock, so the host gate is expected to let this mutant survive; the red is t_device_write_session's `the confirmed volume is no longer at its extent once the lock is held: wVolumesChanged, unlocked, nothing written` (container) | s13a | KILLED: t_device_write_session red on mut/s13a-volumes (container, 2026-11-09): 3 tests failed, `the confirmed volume is no longer at its extent once the lock is held`, `the confirmed volume is gone from the disk`, and the GUID-set test. Gate `device_write_e2e`, expected `SURVIVED`; the row's measurement is the container test named, red on the branch |
| Volume target's handle shares read only (openplan's `deviceWritePlan`, the volume arm's share mode) | with a file open on the volume the open fails with a sharing violation before any lock (s14 host run 1): the contended volume run exits 2 with no lock attempt and no `holders` line | s13a, s14 | KILLED: mutation.yml run 42667080523 (2026-11-09, at 069b0f2 plus the one mutation). Gate `device_contention_e2e`; the red is `volume target: 12 lock attempts traced, 1..12, on <GUID path>`, `volume target: one holders line for <GUID path> with found >= 1` and `volume target: the message names pwsh.exe (<pid>)` (the `disk target` vectors stay green) |
| Volume target's lock on a handle of its own, not the write handle (`steps` step 4, `LockOn(lent: false)` for a volume too) | the write handle is a second handle on the volume, so the lock stays busy through the schedule (exit 2), or a lock that held refuses the writes through the other handle (error 5, exit 3): the volume is not written | s13a | KILLED: mutation.yml run 42667004528 (2026-11-09, at 069b0f2 plus the one mutation). Gate `device_write_e2e`; the red is `s13a: exit 0`, whose FAIL line carries the code and the trace |
| Busy-exhausted holder walk removed (`steps` step 4, the `run.busy` block) | the exit-2 error names no holder and the trace has no `holders` line | s14 | KILLED: mutation.yml run 42666925533 (2026-11-09, at 069b0f2 plus the one mutation). Gate `device_contention_e2e`; the red is `disk target: the message names pwsh.exe (<pid>)`, `disk target: one holders line for <GUID path> with found >= 1` and `disk target: the holders line is the trace's last line`, and the same three for `volume target` |
| `answer` accepting any typed line (the token never compared) | the wrong-token vector writes the disk: exit 0 | s10 | KILLED: mutation.yml run 42666549312 (2026-11-09, at 069b0f2 plus the one mutation). Gate `device_write_e2e`; the red is `wrong token: exit 1, not confirmed`, `wrong token: no open role=dst and no lock line` and `wrong token: the disk is unchanged` (and the `s13a wrong token` vectors) |
| wNoTerminal dropped (`readAnswer` reads a non-console stdin instead of refusing) | the redirected-stdin vector is refused as `not confirmed` (the read gives no line) or blocks, not `needs a console` | s10 | KILLED: mutation.yml run 42666845283 (2026-11-09, at 069b0f2 plus the one mutation). Gate `device_write_e2e`; the red is `redirected stdin without --yes: exit 1, needs a console` |
| Prompt block printed to stdout under `--yes` (cli.nim's `confirmDevice`) | the `--yes` vector finds the block on stdout | s10 | KILLED: mutation.yml run 42666475747 (2026-11-09, at 069b0f2 plus the one mutation). Gate `device_write_e2e`; the red is `--yes: the prompt block is on stderr, with the table header and the token line` and `--yes: nothing on stdout` (and `s11: nothing on stdout`) |
| Fixed verdict waved through without `--allow-fixed` (`verdict`'s gkFixed return deleted) | the fixture, a fixed disk, reaches the prompt without the flag: the refusal is `needs a console`, not the fixed words. The vector passes no `--yes`, so nothing is written | s10 (d1) | KILLED: mutation.yml run 42667153084 (2026-11-09, at 069b0f2 plus the one mutation). Gate `device_write_e2e`; the red is `without --allow-fixed: exit 1 with the guard's fixed words` |
| The lock's volume open outside its cancellable region (`cancellable` dropped from win32lock `realOpen`) | a press during an open blocked on an oplock break does not release it: the open returns only when the holder closes | s26 | KILLED in the container (2026-11-10, at 98ff99a with the one mutation): `t_win32lock` is red at `check opened.isErr` in 'a press releases an open blocked on an oplock break with 995, under the stop'; the open returned only when the 8 s watchdog closed the holder. A container row because no host vector presses during a lock open |
| the pre-prompt size rule sizes every target by its disk (`of ckVolume: knownExtent(b.pin.size)` in guard.capacity, for `b.extent.len`) | a volume target is prompted for an image that fits its disk but not the volume, and refused only after the token | s31 | KILLED in the container (2026-11-11, at 73571c1 with the one mutation): `t_device_write_session` is red at `check r.isErr and shown == 0 and reads == 0` in 'a volume target is sized by its extent: a source that fits the disk but not the volume is refused'; re-measured after F12 moved the code to guard.capacity (the same mutation, KILLED at the same vector) |
| `--list` judges with `--allow-fixed` (cli.nim's list passes `GuardFlags(allowFixed: true)`) | the writable fixture's GUARD cell reads `ok`, not `fixed` | s29 | KILLED: mutation.yml run 42838165640 (2026-11-10, at d812361 plus the one mutation). Gate `list_e2e`; the one red vector is `writable fixture: disk:N GUARD is fixed` |
| The boot role dropped from `hostsOf` (guard.nim's `srBoot` line deleted) | a role disk hosting the ESP is refused with words that leave out boot | s28 | KILLED: mutation.yml run 42837707571 (2026-11-10, at 82d3ff2 plus the one mutation). Gate `device_guard_e2e`. The red is `system disk of=<spelling>, every place on F: the words name every hosted role (system, boot)` for all seven spellings of disk 0: `disk:0`, `\\.\PhysicalDrive0`, the GLOBALROOT path, `vol:C`, `\\.\C:`, C:'s GUID path and the ESP's GUID path. Before s28 this mutation survived, because the vectors asserted only the first role. The run also showed a fault in s28 itself: a no-ESP fail on disk 1, the runner's pagefile disk. It was fixed in the same slice; only the boot-role disk must carry the ESP |
