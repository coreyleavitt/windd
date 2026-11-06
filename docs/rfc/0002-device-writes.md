+++
type       = "rfc"
id         = "0002"
title      = "RFC-0002 — Safe device writes: lock, dismount, guard"
state      = "seed"
profile    = "rfc-flow@6"
wiring     = "unproven"
review     = "unreviewed"
size       = "l"
value      = "high"
blocked_by = ["0001", "0007"]

[[slice]]
id    = "s0a"
title = "nelli as a test-only dependency: properties for plan and for operand parsing"
state = "pending"
gate  = "tests/unit/t_plan_props.nim"
body  = "Decided by Corey, 2026-11-02: coreyleavitt/nelli joins as a test-only dependency, pinned, reachable in the container, and never imported from src/. Properties before real disk writes: a plan's windows stay aligned and cover exactly the bytes asked for, whatever the offsets, count and unit; operands either parse or refuse, including at suffix and int64 limits. This slice does not import nelli's Z3 layer. The load-bearing property is still s11's: this slice hardens the logic it relies on and does not stand in for it. The container has no network fetch step (dev.ps1 bind-mounts the repo, and vendor/results.nim is checked in), so nelli is vendored under vendor/ at a pinned commit, the same way."

[[slice]]
id    = "s0b"
title = "Fuzz the engine under injected faults: the target is exactly the confirmed prefix"
state = "pending"
gate  = "tests/unit/t_engine_fuzz.nim"
body  = "Decided by Corey, 2026-11-02. A nelli coverage-guided target chooses short reads, errors at chosen offsets, stops and odd alignments on the in-memory test endpoints, and asserts the confirmed-prefix promise and the exit class after each run. Faults come from test endpoints: RFC-0005 s1 owns the product's fault site table. Only in-memory endpoints and temporary files, never a physical disk: the harness cannot name a device path, by construction. Long runs stay outside the gate; the gate replays the saved corpus, and each crash found becomes a permanent test. Off the critical path: after s0a, it runs in its own worktree beside s1-s14."

[[slice]]
id    = "s0c"
title = "Differential against GNU dd on ordinary files"
state = "pending"
gate  = "tests/e2e/t_dd_differential.nim"
body  = "Decided by Corey, 2026-11-02. The same operands go through windd and GNU dd on temporary files; the output bytes and whether each succeeded are compared. Each difference is a bug or a deviation the docs state. The servercore image has no dd, and Git for Windows ships one on the host and on the windows-2025 runner, so the slice has two halves: a host script that runs both tools and writes the cases and their outcomes to a corpus file, and the container gate, which replays that corpus against windd alone. Off the critical path: after s0a, it runs in its own worktree beside s1-s14."

[[slice]]
id    = "s0d"
title = "Timeboxed Z3 spike: can symbolic execution crash plan or break its invariants?"
state = "pending"
gate  = "tests/unit/t_plan_props.nim"
body  = "Decided by Corey, 2026-11-02: half a day, after s0b and s0c, run outside the gate. Asks nelli's symbolic execution for accepted operands that overflow int64 in plan and offset arithmetic. nelli's symex CI is mingw and windd builds with MSVC, so whether pure plan compiles there is part of the question. Any witness is kept as a seed in t_plan_props, so the gate needs no Z3. Kept as an occasional check if it finds a real bug or runs reliably, dropped otherwise. The guards are not a target: their inputs are few enough for s2 to try every combination."

[[slice]]
id    = "s1"
title = "System facts and disk attributes: the inputs the guard decides over"
state = "pending"
gate  = "tests/unit/t_system_facts.nim"
body  = "New I/O module win32system.nim (a raises row in rules.list) producing SystemFacts: the system volume (the volume of GetSystemWindowsDirectoryW, which also covers hiberfil.sys, since it only ever lives there); the boot disk (the disk the firmware booted, from the firmware boot identifier, not 'the disk that has an ESP', since every installer stick has one; basis told, verified on the host in s12); the pagefile and swapfile volumes from the live list (NtQuerySystemInformation SystemPageFileInformation), with the Memory Management PagingFiles registry value as the fallback when that query is refused; and the CrashControl DedicatedDumpFile volume. Each is an Option, and an unread fact is recorded as unread, never as absent. win32inventory adds to DiskInfo the disk's attributes (IOCTL_DISK_GET_DISK_ATTRIBUTES: read-only, offline) and its pin: the MBR signature or GPT disk GUID from IOCTL_DISK_GET_DRIVE_LAYOUT_EX (already read for the partition fallback), the serial, and the length from IOCTL_DISK_GET_LENGTH_INFO, the length the open uses. Container gate: in the container its own system volume is found, and each fact read or recorded unread; the pin parser is tested on layout bytes."

[[slice]]
id    = "s2"
title = "Guard: one pure decision over the target, the system facts and the flags; `windd list` shows its verdict"
state = "pending"
gate  = "tests/unit/t_guards.nim"
body  = "New pure module guard.nim (the pure rules.list set: raises, tags, effect, poison, strict). guard(target: TargetFacts; sys: SystemFacts; flags: GuardFlags): Result[Clearance, Why]. Clearance is requiresInit with private fields, so only guard mints one. Refused, in this order, each a new sided rDst WhyKind arm: a disk hosting the system, boot, pagefile or dump volume (wSystemDisk, naming which); a disk any of whose system facts were not read, or whose descriptor was not read, or whose bus is unknown (fail closed: windd will not guess); a member of a Storage Spaces pool or an LDM dynamic disk (protective or metadata partition type), which --allow-fixed does not override; a volume on the disk with extents on another disk; a read-only or offline disk, with its remedy; a fixed disk without --allow-fixed (d1: removable media, BusTypeUsb and BusTypeSd pass; everything else needs the flag). Every combination of the inputs is tested. The same verdict is a GUARD column in inventory.render ('system', 'boot', 'pagefile', 'fixed: --allow-fixed', 'read-only', 'pool', 'ok'), so from this slice the guard runs live through windd.exe list, with its golden in t_inventory_render and t_list."

[[slice]]
id    = "s3"
title = "Volume set and self-destruct: the volumes to lock, and the source that must not be among them"
state = "pending"
gate  = "tests/unit/t_volumeset.nim"
body  = "New pure module volumeset.nim. volumesOn(inv: Inventory; disk: DiskNumber): Result[VolumeSet, Why] reuses the inventory that win32inventory.enumerate already builds (no second enumerator): every volume with an extent on the disk, by GUID path and NT device name. A volume whose extents could not be read refuses the write, since an unknown volume may sit on the target. sourceOnTarget(src: SourcePlace; set: VolumeSet; disk: DiskNumber): bool is the self-destruct check, keyed on the NT device name (\\Device\\HarddiskVolumeN from GetFinalPathNameByHandleW with VOLUME_NAME_NT for a file source) or, for a device source, on its own disk number and extents. It is not keyed on the volume serial, which clones share. A file source on a network or subst path resolves to its real device or to no local volume. A hit is a new sided rSrc arm wSourceOnTarget, exit 1. The trace file (WINDD_TRACE) is checked the same way and refused as the source is."

[[slice]]
id    = "s4"
title = "Plan refuses a target too small for the write"
state = "pending"
gate  = "tests/unit/t_plan_edges.nim"
body  = "A new unsided WhyKind wTargetTooSmall, inside the UnsidedKind span and named in unsidedKinds (the assert in refusal.nim holds the two together). plan refuses when cResize is not in the target's caps and the target offset (seek) plus the length, rounded up to the unit, exceeds the target's length. Pure and exhaustive in the container, on the in-memory endpoints. The refusal comes after the write-open and before any lock or byte (see Phase order), and it covers seek= and a final partial sector."

[[slice]]
id    = "s5"
title = "Confirmation: the prompt, the answer, --yes, and the console read"
state = "pending"
gate  = "tests/unit/t_confirm.nim"
body  = "New pure module confirm.nim. promptText(c: Clearance): string renders the one disk exactly as inventory.render prints it in windd list, with its volumes and their letters, and ends with the token to type, shown on its own line (d3: the serial's last four characters, or the size in GB when the disk reports no serial; the user only repeats what is shown, compared case-insensitively and trimmed). confirm(c: Clearance; typed: string): Result[Confirmed, Why]; assumeYes(c: Clearance): Confirmed; needsPrompt(yes, stdinIsConsole: bool): Result[bool, Why]. Confirmed is requiresInit with private fields. New arms: wNotConfirmed (a wrong or empty answer) and wNoTerminal (stdin is not a console and --yes is absent), both sided rDst, exit 1. Under --yes the same block is printed to stderr unless status=none, so a script's log shows what was written. The console read (ReadConsoleW on a console; GetConsoleMode on STD_INPUT_HANDLE decides) is one blockingStep, so a press during the prompt exits 4, before the copy started."

[[slice]]
id    = "s6"
title = "Lock plan: the lock, retry and dismount sequence as a pure Need/answer machine"
state = "pending"
gate  = "tests/unit/t_lockplan.nim"
body  = "New pure module lockplan.nim, shaped like openplan.nim: start(n), afterLock(i, attempt, outcome), afterDismount(i, outcome), with Needs nLock(i), nDismount(i), nWait(ms) and a Verdict of vHeld, vBusy(i) or vFailed(i, cause). The backoff schedule is a const table bounded well inside the host script cap (host.yml's 300 s per script). Every path, including a stop between attempts, is tested in the container."

[[slice]]
id    = "s7"
title = "Volume lock adapter: lock, dismount, hold, release"
state = "pending"
gate  = "tests/unit/t_win32lock.nim"
body  = "New I/O module win32lock.nim drives lockplan. It opens each volume of the set (GENERIC_READ or GENERIC_WRITE, sharing read and write), sends FSCTL_LOCK_VOLUME then FSCTL_DISMOUNT_VOLUME, and holds every handle in Held, which cannot be copied (=copy is an error). release(h: var Held) sends FSCTL_UNLOCK_VOLUME to each and closes it. It is idempotent, and an unlock that fails because IOCTL_DISK_UPDATE_PROPERTIES already removed the volume's device is not an error. win32types adds FSCTL_LOCK_VOLUME, FSCTL_DISMOUNT_VOLUME, FSCTL_UNLOCK_VOLUME and IOCTL_DISK_UPDATE_PROPERTIES. errors.nim adds IoOp arms opLock, opDismount, opUpdate and opUnlock (opLock and opDismount join setupOps, exit 2). trace.nim adds the lock, dismount, update and unlock event arms, emitted here, their producer. Container gate: locking the container's own system volume is refused, and the refusal maps to an exit-2 failure naming the volume. The success path is s11's."

[[slice]]
id    = "s8"
title = "Device write session: the one scope that opens, pins, plans, locks, copies, flushes and releases"
state = "pending"
gate  = "tests/unit/t_device_write_session.nim"
body  = "New module devicewrite.nim (a raises row). It is the only producer of a device endpoint with cWrite. It takes a Confirmed, and nothing else can give it one. openplan adds deviceWritePlan (GENERIC_READ or GENERIC_WRITE, FILE_SHARE_READ only, so a second writer or held handle is a sharing violation, exit 2; no forced FILE_FLAG_WRITE_THROUGH, since oflag=sync stays the user's), and win32device grows the role and caps (rDst, {cRead, cWrite}, no cResize). In order: open; re-read the pin on the write handle and compare it with the Clearance's (a mismatch is wTargetChanged, nothing written); plan (s4's refusal); lock (s7); re-read the volume-GUID set and compare it with the pinned one; copy; and then, in one finally, on every exit: flush (unconditional for a device target; its failure is exit 3), IOCTL_DISK_UPDATE_PROPERTIES, release, close. The endpoint is released before the Held. A Defect (exit 6) skips the finally's ioctls, and process exit closes the handles, which unlocks the volumes: the promise shrinks to the message and exit 6. Two hint rows beside elevationHint: a write-open refused with ERROR_ACCESS_DENIED while elevated names the removable-storage write policy, and ERROR_ACCESS_DENIED at the first write names Controlled Folder Access. ERROR_WRITE_PROTECT names the media's write-protect switch. The container gate drives the session with an in-memory target and a fake lock set: the order of calls, the stop order, and a release on every exit path."

[[slice]]
id    = "s9"
title = "Disk targets through windd.exe: wire the chain into cli and retire the disk-target refusal"
state = "pending"
gate  = "tests/e2e/t_endpoints.nim"
body  = "One commit, as RFC-0007 w12 required. cli's openOperands routes a disk target: probe (zero access), inventory, SystemFacts, guard, confirmation, then devicewrite. --allow-fixed and --yes become Switch rows in operands.nim (RFC-0001 d1 named them) with help lines. Retired in the same commit, for disk targets: the disk half of fDeviceTarget (renamed fVolumeTarget, whose refusal stays until s13), its featureInfo and featureWords text, admit.deviceTargetRefusal for disks, admit.refusedBySpelling and its one caller (the pre-probe refusal in cli.nim's openOperands, with its trace-only probe), the help.nim notSupportedText sentence, the three buildHelp Endpoints lines that end 'a source only' and the line after them, the 'target: a file, or nul' text of the of row in operands.nim, the helpLine row in t_operands, and tests/golden/help.txt. help gains the exit table rows of the Exit classes section. Container e2e: of=disk:999 now reaches the probe and fails there (exit 2), and of=disk:0, the container's own system disk, is refused by the guard (exit 1), with a probe line and no 'open role=dst' or lock line in the trace. t_endpoints and t_copy_aligned are flipped. Afterward, a grep for fDeviceTarget in src and tests finds nothing."

[[slice]]
id    = "s10"
title = "The confirmation through windd.exe: prompt, wrong answer, no console"
state = "pending"
gate  = "tests/host/device_write_e2e.ps1"
body  = "Host vectors on the VHD fixture, through the ConPTY harness (tests/e2e/conpty.nim, as t_interrupt uses it). A wrong answer exits 1, with nothing locked and the VHD's bytes unchanged. The right answer proceeds. Redirected stdin without --yes exits 1 before any write-open. With --yes, the block appears on stderr. The fixture VHD's bus is BusTypeFileBackedVirtual, a fixed disk, so every vector also covers d1: without --allow-fixed it is refused, exit 1."

[[slice]]
id    = "s11"
title = "The load-bearing property end to end: a disk with a mounted NTFS volume, imaged byte-exact through windd.exe"
state = "pending"
gate  = "tests/host/device_write_e2e.ps1"
body  = "The gate of property 1. The fixture is New-FixedVhd's NTFS VHD mounted with a letter, holding known.bin. Test-VhdDiskIdentity agrees before anything is written. A background job reads E:\\ in a loop during the copy. The image is the raw bytes of a second VHD formatted with a different partition offset and label, so the write carries a new partition table. Asserted: exit 0; byte-exact readback through Read-VhdSlice after detach; in the trace, every lock and dismount line before the first write, and flush before update before every unlock; afterward Windows has re-read the table, the new volume mounts and its file reads back, and the old volume and known.bin are gone. The mutation that makes the property causal is measured once and recorded in the RFC's mutation table, as RFC-0001 did: with the lock set removed, the first write inside the mounted volume fails with ERROR_ACCESS_DENIED, exit 3. A host.yml row is added."

[[slice]]
id    = "s12"
title = "Guards and interrupt on the host: the real system disk, self-destruct, too large, read-only, Ctrl+C"
state = "pending"
gate  = "tests/host/device_write_e2e.ps1"
body  = "The gate of property 2: of=disk:N for the host's real system disk, and its \\\\.\\PhysicalDriveN and GLOBALROOT spellings, each exits 1 with the guard's words, a probe role=dst line, no open role=dst line and no lock line. Also verifies the boot-disk producer (s1's told basis). Then: a source file on the fixture's own volume exits 1 (self-destruct); an image larger than the VHD exits 1 with no lock line; Set-Disk -IsReadOnly exits 1 before the prompt; a second windd on the same disk during a copy exits 2 (sharing). Ctrl+C mid-copy (CTRL_BREAK through CreateProcessW, as RFC-0001 s18) exits 4, with the trace order flush, update, unlock, and the volume table re-read."

[[slice]]
id    = "s13"
title = "Volume targets (vol:X, \\\\.\\X:): lock the write handle itself, bounded by the volume's length"
state = "pending"
gate  = "tests/host/device_write_e2e.ps1"
body  = "A volume target is a VolumeSet of one, from s3. The lock and dismount go on the same handle that writes, so any other handle on the volume makes the lock fail, with FSCTL_ALLOW_EXTENDED_DASD_IO for the trailing sectors (already applied to volume sources). The guard runs on the volume's disk. fVolumeTarget and its refusal retire in this slice, and afterward a grep for it finds nothing. t_operands and the help golden move with it."

[[slice]]
id    = "s14"
title = "Lock contention: retry, then say what holds the volume, and stop"
state = "pending"
gate  = "tests/host/device_write_e2e.ps1"
body  = "lockplan's vBusy is rendered: after the retries, exit 2, with the volume named and its holder or holders (d2). The host vector is a PowerShell child that holds a file on E: open during the run. Asserted: exit 2; the message names the child and its PID; the volume still mounted with its data intact; and no byte written. A half-day spike on the host comes first (d2): the handle-table walk on a guard thread, and how it fails; its result is recorded here before the slice is briefed. When the walk fails at run time, the message names the volume and points to Resource Monitor."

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
   and is byte-exact, and it does so because windd locks and dismounts every
   volume on that disk before the first write and holds the locks until the
   last write is flushed.** Observable through windd.exe: exit 0, a
   byte-exact readback, and a trace in which every `lock` and `dismount`
   line comes before the first write and `flush` comes before `update`, which
   comes before every `unlock`. The *because* is shown by a measured
   mutation: without the lock set, the first write inside the mounted volume
   fails with `ERROR_ACCESS_DENIED`. Gate: s11.
2. **windd never writes a byte to a disk that hosts the system, boot,
   pagefile or dump volume.** In the ordinary case it never opens one for
   write: the guard refuses from the zero-access probe. In the race where the
   disk number moves between the probe and the write-open, the pin check on
   the write handle refuses before the first write. Observable: exit 1, the
   guard's words, a `probe role=dst` line, and no `open role=dst` and no
   `lock` line. Gate: s9 in the container (its own system disk) and s12 on
   the host (the real one, by every spelling).

## Definition of done

windd.exe, built in the container, run elevated on a local host and on
host.yml:

- images a file onto a VHD with a mounted NTFS volume, byte-exact, with the
  trace order of property 1, and the new partition table mounts afterward;
- refuses the real system disk with no write handle and no lock;
- carries a mutation table with measured rows, as RFC-0001's does.

A green suite alone is not done.

## Design

### Phase order

resolve → probe (zero access) → inventory and SystemFacts → **guard** →
**confirmation** → write-open (`FILE_SHARE_READ`) → pin check on the write
handle → **plan** (the size refusal) → **lock and dismount** the volume set →
re-check the volume-GUID set → copy → flush → `IOCTL_DISK_UPDATE_PROPERTIES`
→ unlock → close → summary.

Nothing disruptive happens before the user has confirmed. A write-open with
nothing written is harmless, and the pin check needs that handle. The guard
keys on the device number read from a handle, never on the spelling
(RFC-0007 fact; 0007:1581). So `\\.\PhysicalDriveN`, GLOBALROOT and
`\\?\Volume{GUID}` targets meet the same guard as `disk:N`, and the prompt
prints the canonical `disk:N`.

### Types: an unguarded device write cannot be written

As `Ended[R]` can only be minted by `asEnd`, each step mints the next and
nothing else does:

```nim
guard(t: TargetFacts; s: SystemFacts; f: GuardFlags): Result[Clearance, Why]   # s2
confirm(c: Clearance; typed: string): Result[Confirmed, Why]                  # s5
assumeYes(c: Clearance): Confirmed                                            # s5 (--yes)
writeSession(c: Confirmed; ...): Result[..., Setback]                         # s8: Held, endpoint
```

`Clearance` and `Confirmed` are `requiresInit` with private fields. Only
devicewrite.nim (s8) produces a device endpoint with `cWrite`, and only from a
`Confirmed`. `win32device.openDevice` stays source-only.

### Identity pin

The disk the user confirmed must be the disk that is written. A USB replug
or a VHD detach can renumber disks between the probe and the open; the
fixture already knows a disk number can be reused. The pin is:

- the MBR signature or GPT disk GUID;
- the serial;
- the length from `IOCTL_DISK_GET_LENGTH_INFO`;
- the volume-GUID set.

It is captured at the guard and re-read on the write handle before planning.
The volume-GUID set is re-read again once the locks are held. Any mismatch is
`wTargetChanged`, with nothing written. This reuses the file chain's
probe → pin → verify pattern (openplan `exPinned`).

### Volume set

Every volume with an extent on the target disk, from the inventory
RFC-0001 already builds (s3). The rules:

- A volume whose extents could not be read refuses the write.
- So does a volume with extents on another disk: windd will not dismount a
  disk the user did not name.
- So does a Storage Spaces pool member or an LDM dynamic disk, which shows
  no volume of its own (s2).

The direct-write rule this rests on: a write through the disk handle is
allowed outside every volume's extents (the MBR, the GPT headers, the backup
GPT at the end, unrecognised partitions). Inside an extent it is allowed only
if that volume is locked, dismounted or RAW. A dismount without a held lock is
undone by the next opener (Explorer, the indexer, Defender), so the locks are
held for the whole copy. `IOCTL_DISK_UPDATE_PROPERTIES` can remove the old
volumes' devices, so an unlock that then finds no device is not an error.

**Alternative rejected: taking the disk offline**
(`IOCTL_DISK_SET_DISK_ATTRIBUTES`, as diskpart does). It removes every volume
and blocks auto-mount without per-volume handles, but removable media cannot
be taken offline. It would be a second path for the uncommon case. Lock and
dismount work everywhere; offline can be reopened if s14's contention vectors
show the lock path is weak.

### Write

The engine is unchanged (RFC-0001 promised this). A device has no
`cResize`, so the truncate and the end-of-file step are skipped, and
`conv=notrunc` is implied.

- **No forced write-through.** `FILE_FLAG_WRITE_THROUGH` on a disk handle
  sets FUA on every request. USB and SD bridges either ignore it or pay a
  large throughput cost, and it buys nothing over the flush at the end.
  `oflag=sync` stays the user's choice.
- **The flush is unconditional for a device target**, whatever
  `conv=fsync` says, and it comes before the update and the unlock. Its
  failure is exit 3.
- **The last sector.** An image whose length is not a whole number of
  sectors ends with RFC-0001's tail merge: the rest of the last sector
  keeps the disk's old bytes. On a 4Kn target that is up to 4095 bytes.
  The size refusal compares the length rounded up to the unit.
- **Sharing.** The target opens `FILE_SHARE_READ` only. A disk with no
  volumes has nothing to lock, so the sharing violation is what stops a
  second writer.

### Guards

The guard is a pure decision over `TargetFacts` (from the probe handle and the
inventory), `SystemFacts` (s1) and `GuardFlags` (s2). It fails closed: a fact
it could not read refuses, as if the disk were the worst case. How each fact
is found is s1's body. A write larger than the target is refused by plan
(s4), after the write-open and before any lock or byte, and that also covers
`seek=`. The self-destruct check (s3) keys on the source's NT volume device or
its disk, never the volume serial, which clones share.

**An unknown source size** (an RFC-0006 stream: gzip's ISIZE is mod 2^32, and
a zstd frame's size is optional) cannot be checked up front. RFC-0002 has no
such source, since every source here has a length. The first RFC-0006 slice
that writes a stream to a device owns the runtime words for running off the
device's end.

### Exit classes

| Event | Class | Where |
|---|---|---|
| Guard refusal, target too small, source on target | 1, refusal, nothing opened for write (too small: opened, nothing written) | s2, s3, s4 |
| Wrong or empty answer; no console and no `--yes` | 1, refusal | s5 |
| Pin mismatch | 1, `wTargetChanged`, nothing written | s8 |
| Lock or dismount failed after the retries; sharing violation | 2, setup failure (`setupOps`) | s7, s8, s14 |
| Write or flush failed | 3; the target is the confirmed prefix | engine, s8 |
| `IOCTL_DISK_UPDATE_PROPERTIES` failed after a good flush | 0, with a warning line: the bytes are on the media, and a replug re-reads the table | s8 |
| Unlock failed (the device is already gone) | not an error | s7 |
| Ctrl+C | 4: the in-flight write completes, then flush, update and unlock run on the quiet signal (`shielded`), then the summary | s8, s12 |
| Defect | 6: the message only; process exit closes the handles, and that unlocks the volumes | s8 |

### Confirmation

The prompt shows the disk exactly as `windd list` does, its volumes included,
and shows the token to type back (d3). A Ctrl+C at the prompt exits
4. `--yes` skips the prompt but prints the same block to stderr.

### Contention

When the lock still fails after the backoff, windd exits 2 and says what
holds the volume. It walks the system handle table, best effort (d2). The
Restart Manager names the holder of a known file, not of a volume.

### What the user sees

- **Trace** (`WINDD_TRACE`): `lock vol=\\?\Volume{G} disk=N`, `dismount vol=`,
  `update disk=N` and `unlock vol=` lines (s7), beside the existing `probe`,
  `open` and `flush` lines.
- **Stderr**, unless `status=none`: a line such as "locked and dismounted E:
  on disk 3" before the copy.
- **`windd list`**: a GUARD column (s2).

### Out of scope

- `--eject` (`IOCTL_STORAGE_EJECT_MEDIA` after the unlock).
- Explorer's "format this disk?" prompt after writing an image Windows
  cannot mount. help's Notes says it is expected.
- BitLocker To Go and ReFS volumes need no special case, since they lock
  and dismount like NTFS.

## Slicing

s0a comes first (Corey, 2026-11-02). s0b, s0c and s0d then run in their own
worktrees beside s1-s14 and are off its critical path.

The product slices put every pure decision before the first commit that makes
a disk writable:

- **s1-s8:** the inputs, the guard, the volume set, the size refusal, the
  confirmation, the lock plan, the lock adapter, and the write session.
- **s9:** wires disk targets through windd.exe, and in the same commit
  retires the refusal.
- **s10-s12:** prove the properties on the host.
- **s13:** volume targets.
- **s14:** contention.

The guard is live from s2 through `windd list`, and no commit lets windd.exe
write a disk without the guard and the confirmation. Every new module is
classified in rules.list in the slice that creates it:

- **The pure set:** guard, volumeset, confirm, lockplan.
- **A `raises` row:** win32system, win32lock, devicewrite.

## Testing

Host E2E reuses RFC-0001's VHD fixture: `New-FixedVhd` (Storage cmdlets, NTFS,
a letter), `Mount-TestVhd -ReadWrite -WaitForVolume`, and
`Test-VhdDiskIdentity` before anything is written. The image is a second
formatted VHD's bytes, so the write carries a real partition table.

"No handle opened for write" is observed through the trace: a `probe
role=dst` line and no `open role=dst` line, as `Test-Refused` in
tests/host/device_e2e.ps1 already asserts for sources. The open-file case
names the process holding the volume (d2).

## Mutation table

Measured rows are added as s11, s12 and s14 land: the lock set removed, the
guard bypassed against a fixture marked system in SystemFacts, the pin check
removed under a renumber, and the flush made conditional again.
