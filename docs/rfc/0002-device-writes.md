+++
type       = "rfc"
id         = "0002"
title      = "RFC-0002 — Safe device writes: lock, dismount, guard"
state      = "seed"
profile    = "rfc-flow@6"
wiring     = "unproven"
review     = "unreviewed"
size       = "m"
value      = "high"
blocked_by = ["0001", "0007"]

[[slice]]
id    = "s0a"
title = "nelli as a test-only dependency: properties for plan and for operand parsing"
state = "pending"
gate  = "tests/unit/t_plan_props.nim"
body  = "Decided by Corey, 2026-11-02: coreyleavitt/nelli joins as a test-only dependency, pinned, reachable in the container, and never imported from src/. Properties before real disk writes: a plan's windows stay aligned and cover exactly the bytes asked for, whatever the offsets, count and unit; operands either parse or refuse, including at suffix and int64 limits. This slice does not import nelli's Z3 layer. The load-bearing property is still s1's: this slice hardens the logic it relies on and does not stand in for it."

[[slice]]
id    = "s0b"
title = "Fuzz the engine under injected faults: the target is exactly the confirmed prefix"
state = "pending"
gate  = "tests/unit/t_engine_fuzz.nim"
body  = "Decided by Corey, 2026-11-02. A nelli coverage-guided target chooses short reads, errors at chosen offsets, stops and odd alignments on the in-memory test endpoints, and asserts the confirmed-prefix promise and the exit class after each run. Faults come from test endpoints: RFC-0005 s1 owns the product's fault site table. Only in-memory endpoints and temporary files, never a physical disk: the harness cannot name a device path, by construction. Long runs stay outside the gate; the gate replays the saved corpus, and each crash found becomes a permanent test."

[[slice]]
id    = "s0c"
title = "Differential against GNU dd on ordinary files"
state = "pending"
gate  = "tests/e2e/t_dd_differential.nim"
body  = "Decided by Corey, 2026-11-02. The same operands go through windd and GNU dd on temporary files; the output bytes and whether each succeeded are compared. Each difference is a bug or a deviation the docs state. Git for Windows ships a dd on the host; the container needs its own copy, or the long run stays on the host and the gate replays the saved cases."

[[slice]]
id    = "s0d"
title = "Timeboxed Z3 spike: can symbolic execution crash plan or break its invariants?"
state = "pending"
gate  = "tests/unit/t_plan_props.nim"
body  = "Decided by Corey, 2026-11-02: half a day, after s0b and s0c, run outside the gate. Asks nelli's symbolic execution for accepted operands that overflow int64 in plan and offset arithmetic. nelli's symex CI is mingw and windd builds with MSVC, so whether pure plan compiles there is part of the question. Any witness is kept as a seed in t_plan_props, so the gate needs no Z3. Kept as an occasional check if it finds a real bug or runs reliably, dropped otherwise. The guards are not a target: their inputs are few enough for s2 to try every combination."

[[slice]]
id    = "s1"
title = "Image a file onto an attached VHD that has a mounted NTFS volume, byte-exact, through windd.exe (lock + dismount every volume first)"
state = "pending"
gate  = "tests/host/device_write_e2e.ps1"
body  = "Produces the load-bearing property first. Enumerate volumes on the target disk (FindFirstVolumeW + IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS), open each, FSCTL_LOCK_VOLUME then FSCTL_DISMOUNT_VOLUME, hold the handles for the whole copy, write, IOCTL_DISK_UPDATE_PROPERTIES, release. E2E: VHD formatted NTFS and assigned a letter, then overwritten with a pattern image; readback must match."

[[slice]]
id    = "s1a"
title = "Device targets are accepted: fDeviceTarget and its refusal retire"
state = "pending"
gate  = "tests/unit/t_operands.nim"
body  = "Added by RFC-0007 w12 (the base refuses a disk or volume target with a Feature row that this RFC owns). When s1 makes a disk:N or vol:X target writable, the row that refused it goes in the same commit, not later: `fDeviceTarget` in refusal.nim, its `featureInfo` row, its `featureWords` branch, `admit.deviceTargetRefusal` and its use before the source probe, the `helpLine` row in t_operands, the sentence in help.nim's `notSupportedText` that says writing to a disk or volume is planned for RFC-0002, the three Endpoints lines of help.nim's `buildHelp` that end `a source only` (and the line after them that says the raw spellings are also accepted as sources), the `of` row's `target: a file, or nul` text in operands.nim's `operandRows`, `admit.refusedBySpelling` (its one caller is the pre-probe refusal in cli.nim's `openOperands`, which goes with it, trace-only probe included), and tests/golden/help.txt. A grep for fDeviceTarget in src and tests finds nothing afterward, and every test that asserts the refusal or the help text is run."

[[slice]]
id    = "s2"
title = "Guards: refuse the disk hosting the system, boot, pagefile or hiberfile volume; refuse writes larger than the target"
state = "pending"
gate  = "tests/unit/t_guards.nim"
body  = "Guard decision is a pure function over the RFC-0001 disk inventory plus a SystemFacts record (system volume, boot volume, pagefile volumes); unit-tested exhaustively. The host E2E asserts the real system disk is refused without any handle opened for write."

[[slice]]
id    = "s3"
title = "Confirmation: show model, size, bus and volumes, require the disk number typed back; --yes for scripts; non-interactive stdin without --yes is refused"
state = "pending"
gate  = "tests/e2e/t_confirm.nim"

[[slice]]
id    = "s4"
title = "Volume targets (\\\\.\\X:): lock + dismount that one volume, bounded by its length"
state = "pending"
gate  = "tests/host/device_write_e2e.ps1"

[[slice]]
id    = "s5"
title = "Lock contention: retry FSCTL_LOCK_VOLUME with backoff, then name the processes holding open handles (Restart Manager) and stop"
state = "pending"
gate  = "tests/host/device_write_e2e.ps1"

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
+++

# RFC-0002 — Safe device writes: lock, dismount, guard

**Depends on:** RFC-0001 (engine, endpoint classification, disk inventory)

## Summary

RFC-0001 refuses device targets. This RFC lifts that refusal safely. The
reason Windows `dd` ports fail partway through writing a USB stick is that
since Vista the storage stack blocks writes to sectors inside a mounted
volume. The writer has to lock and dismount every volume on the disk first,
and hold those locks for the whole copy. windd does this, and adds the guards
a tool that can wipe disks owes its user.

## Load-bearing property

**Writing an image to a physical disk that has mounted volumes succeeds and is
byte-exact, because windd locks and dismounts every volume on that disk before
the first write and holds the locks until the last write is flushed.** And
**windd never opens the system disk for write.**

## Design sketch

- **Volume set.** Enumerate all volumes, map each to its disk extents, and
  keep those that touch the target disk. Lock each one, retrying with
  backoff, then dismount it. Keep the handles open until the copy finishes.
- **Write.** Use RFC-0001's engine with `FILE_FLAG_WRITE_THROUGH` added,
  then `FlushFileBuffers`, then `IOCTL_DISK_UPDATE_PROPERTIES` so Windows
  re-reads the new partition table.
- **Guards.** Writes to the disk hosting the system, boot, pagefile or
  hiberfile volume are always refused. A write larger than the target is
  refused before anything is opened for write. Fork `guard-policy` covers
  fixed disks.
- **Self-destruct.** Refuse when the source file lives on a volume of the
  target disk (the source handle's volume serial against the target's
  volume set).
- **Unknown source size.** RFC-0006 streams cannot be size-checked up front
  (gzip ISIZE is mod 2^32; a zstd frame's size is optional), so running off
  the end of the device is also a defined runtime error, not only a
  pre-check.
- **Interrupt.** On Ctrl+C the in-flight write completes, then flush,
  `IOCTL_DISK_UPDATE_PROPERTIES`, and the locks are released before the
  exit-4 summary.
- **Confirmation.** Show the target exactly as `windd list` would. The user
  types the disk number back to confirm; `--yes` skips the prompt for
  scripts.
- **Contention.** When a lock fails, use the Restart Manager API to name the
  process holding the volume, instead of a bare "access denied".

## Testing

Host E2E reuses RFC-0001's VHD fixture: format the VHD as NTFS, assign it a
letter, open a file on it, then image over it. The test asserts the readback
is byte-exact and that the open-file case reports the holding process.
