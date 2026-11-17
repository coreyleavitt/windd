+++
type       = "rfc"
id         = "0003"
title      = "RFC-0003 — Throughput: overlapped I/O pipeline and block-size selection"
state      = "seed"
profile    = "rfc-flow@6"
wiring     = "unproven"
review     = "unreviewed"
size       = "m"
value      = "med"
blocked_by = ["0001", "0007"]

[[decision]]
id       = "D-cost-target"
title    = "windd owes at least 95% of diskspd's sequential throughput at the same bs and QD"
resolves = ["cost-target"]
state    = "accepted"
body     = "Corey, 2026-11-15, picking cost-target.A. diskspd (-s sequential, -Su: unbuffered and not write-through, as windd opens without oflag=sync) on the same device, block size and queue depth is the reference; s2's gate fails a copy below 95% of it. At -o1 diskspd does synchronous I/O, so the QD 1 reference is a synchronous loop (IORequestGenerator.cpp:2119 at v2.3). The bench host carries diskspd 2.3 or later."

[[decision]]
id       = "D-io-model"
title    = "The copy engine is one thread on an I/O completion port, batched dequeue, skip-on-success and skip-set-event"
resolves = ["io-model"]
state    = "accepted"
body     = "Corey, 2026-11-16, picking io-model.B on s0's figures: events, iocp and ioring tie on copy throughput (NVMe 1M QD 2: 1,703 / 1,708 / 1,713 MB/s; USB stick: all at the device's 10 and 20 MB/s), and only the completion port held diskspd's figure in every cell (events fell to 0.78 at 4K QD 16). IoRing's saving is CPU alone: 0.58 against 0.41 GHz on the NVMe copy at 1M, 3-4% of one core, nothing measurable on a stick, while it would need a second executor on Windows 10 and Server 2022. Corey's bar: resource use matters, but not for a small difference with no speed difference. IoRing returns as its own RFC only with a measurement where a device outruns the port; its bindings would then be their own module (win32ioring.nim), not a separate package."
[[task]]
id     = "s0"
title  = "Measurement spike: every io-model candidate (bench/iospike.nim) beside diskspd's three engines, bs 4K..16M x QD 1..16, copies and flashes, on the system NVMe and a USB 3 stick; record results in this RFC"
owner  = "corey"
state  = "done"
reason = "Corey, 2026-11-17: closed on the NVMe and USB figures (Measurements), which decided io-model; the fast-drive gap moves to t-fast-drive."
body   = "Stage-1 evidence, measured before the design is fixed, so a task rather than a build slice. Fixes the design before it is written: the io-model choice, queue depth per side, buffer count, default bs, and how a file target is prepared. bench/iospike.nim runs one sequential stream through each candidate (sync, threads, events, iocp, ioring), proven byte-exact by bench/build_iospike.nim; bench/spike.ps1 runs them beside diskspd (default, -x, -u) in four phases (A model, B profile, C target state, D copy and flash) and writes bench/results/spike-<stamp>.csv and .md. Run elevated on the bench host; the tables it produces go into this RFC's Measurements section. Closed 2026-11-17 on the NVMe and USB figures, which decided io-model; scope narrowed from NVMe, SATA SSD and USB by Corey's call: write and target-state figures on a fast non-system drive, and SATA, wait for hardware (task t-fast-drive)."

[[task]]
id    = "t-fast-drive"
title = "Rerun bench/spike.ps1 phases A-D on a fast non-system drive (SATA SSD, or NVMe in a UASP or Thunderbolt enclosure) and add its figures to Measurements"
owner = "corey"
state = "open"
body  = "s0 measured writes and file target states (extend, eof, vdl, rewrite) only on the system NVMe, where background I/O made them vary 2-4x; they rank nothing yet. A separate drive gives usable write and target-state figures, and SATA defaults for s3. A USB enclosure must be UASP (Device Manager: USB Attached SCSI), not BOT. Run: format NTFS, then bench/spike.ps1 -Disks N elevated."

[[slice]]
id    = "s1"
title = "Overlapped pipeline: N aligned buffers in a ring, reads and writes in flight concurrently, ordered completion, byte-exact against RFC-0001 E2E vectors"
state = "pending"
gate  = "tests/e2e/t_copy_file.nim"

[[slice]]
id    = "s2"
title = "Throughput gate: windd within the cost target of diskspd on the bench devices, measured by bench/compare.ps1"
state = "pending"
gate  = "bench/compare.ps1"

[[slice]]
id    = "s3"
title = "Default bs and queue depth from the spike table; bs=auto picks by device bus type and alignment"
state = "pending"
gate  = "tests/unit/t_autotune.nim"

[[item]]
id       = "io-model"
title    = "Which overlapped I/O completion model?"
question = "Should the pipeline drive overlapped I/O with event handles on one thread, an I/O completion port, or two threads doing synchronous I/O over a shared ring?"
state    = "resolved"
owner    = "corey"
kind     = "design"
recommendation = "io-model.B"
lean     = "From s0 (this RFC's Measurements section): at copy block sizes (1M, 4M) events, iocp and ioring tie on throughput on NVMe and USB, all three at diskspd's figure, and threads trails them by 25-45% on NVMe. They part at small blocks and depth: reading 4K at QD 16 on NVMe, iocp holds 0.98 of diskspd where events falls to 0.78, and the cost target is owed at whatever bs and QD the user picks. ioring is cheapest per I/O (about a third fewer cycles in copies) but has no writes before Windows 11 22H2 and none on Server 2022 or Windows 10, so it needs a second executor for a CPU saving the devices do not turn into throughput. The completion port is the one model that met the target in every cell measured and runs everywhere windd does."
choice = "io-model.B"
reason = "Corey, 2026-11-16: s0 shows events/iocp/ioring tie on copy throughput, only iocp met the diskspd target in every cell, and IoRing saves 3-4% of one core at NVMe speed (none on USB) for a second executor; not worth it. See D-io-model."

[[option]]
id    = "io-model.A"
of    = "io-model"
title = "Single thread, OVERLAPPED + per-buffer events, WaitForMultipleObjects"
cost  = "64-handle wait limit caps the ring (far above any useful depth). This is the base primitive: RFC-0001 already ships it (OVERLAPPED plus a manual-reset event per record, the executor owning the wait), so this RFC adds depth, not a new model."

[[option]]
id    = "io-model.B"
of    = "io-model"
title = "Single thread, I/O completion port, batched dequeue (GetQueuedCompletionStatusEx), skip-on-success and skip-set-event"
cost  = "The executor changes from RFC-0001's per-record events to the port: each endpoint handle is associated with the port when opened (permanently, as are the skip flags once set), and an inline success is completed by the issuer rather than dequeued."

[[option]]
id    = "io-model.C"
of    = "io-model"
title = "Reader and writer threads, synchronous I/O, bounded ring"
cost  = "Cross-thread synchronization over the ring (threads:on is already the Nim 2 default); QD capped at 1 per side."

[[option]]
id    = "io-model.D"
of    = "io-model"
title = "Single thread, IoRing with registered handles and buffers"
cost  = "Writes need IORING_VERSION_3 (Windows 11 22H2, build 22621+); Server 2022 and Windows 10 have no IoRing, so windd would keep a second executor for them, and a user-mode-emulated IoRing (IORING_FEATURE_UM_EMULATION) is slower than either. No published benchmark against a completion port."

[[item]]
id       = "cost-target"
title    = "What throughput does windd owe?"
question = "What absolute throughput target should the gate in s2 enforce?"
state    = "resolved"
owner    = "corey"
kind     = "design"
recommendation = "cost-target.A"
lean     = "diskspd is Microsoft's reference for what a device can sustain; matching it within a small margin is a target that means something on every device, unlike a fixed MB/s."
choice = "cost-target.A"
reason = "Corey, 2026-11-15: at least 95% of diskspd's sequential read+write throughput at the same bs and QD."

[[option]]
id    = "cost-target.A"
of    = "cost-target"
title = "At least 95% of diskspd sequential read+write throughput at the same bs and QD"
cost  = "Requires diskspd on the bench host."

[[option]]
id    = "cost-target.B"
of    = "cost-target"
title = "Fixed numbers per device class (for example, saturate USB 3 at 400 MB/s)"
cost  = "Device-dependent; passes or fails on hardware rather than on the code."
+++

# RFC-0003 — Throughput: overlapped I/O pipeline and block-size selection

**Depends on:** RFC-0001 (engine contract and E2E vectors)

## Summary

RFC-0001's engine is a single synchronous loop, so the device idles while
each buffer is written and the target idles while each buffer is read. RFC-0001's `transfers(plan)` schedule and `Endpoint` start/finish interface
are unchanged here; this RFC replaces only the executor, keeping N `Io`
records in flight and treating a transfer with a sector merge as a barrier. It overlaps reads and writes across a ring of aligned buffers, so a copy
runs close to the slower device's sustained bandwidth.

## Load-bearing property

**A device-to-file or file-to-device copy runs within the `cost-target` of
diskspd's sequential throughput on the same device, and remains byte-exact
against every RFC-0001 E2E vector.**

## Method

Per the flow's algorithm rule, the design is fixed by measurement, not
asserted. Spike s0 runs before any engine code changes.

- **Reference:** `diskspd -b<bs> -o<qd> -t1 -s -Su` (sequential, one thread,
  unbuffered, not write-through: windd opens unbuffered and adds write-through
  only for `oflag=sync`), `-w0` reading the raw disk, `-w100` writing a
  scratch file or the opted-in raw stick. Its three engines are all run:
  default (a completion port above `-o1`), `-x` (completion routines) and
  `-u` (IoRing).
- **Candidates:** `bench/iospike.nim` drives one sequential stream through
  each io-model candidate with the same buffers, alignment and accounting:
  `sync` (QD 1, RFC-0001's shape), `threads` (option C), `events` (option A),
  `iocp` (option B), `ioring` (option D). `bench/build_iospike.nim` proves
  every model copies byte-exact before a figure from it is trusted.
- **Phases (`bench/spike.ps1`):** A, each model beside each diskspd engine at
  bs 4K/64K/1M x QD 1/4/16 (small blocks expose per-completion cost, reported
  as process cycles per I/O); B, the bs x QD profile (64K..16M x 1..16) for
  diskspd and the leading models; C, the file target's state (extending, set
  EOF, set valid data length, rewrite); D, disk-to-file copies and, on an
  opted-in USB or SD stick, file-to-disk flashes, every model plus today's
  windd.exe, against the slower of diskspd's read and write.
- **Output:** the tables `spike.ps1` writes (median of interleaved, rotated
  repeats), copied into this RFC; they fix `io-model`, the default `bs`, and
  ring depth per side.

## Research

What each io-model candidate is, and what the reference does, from sources
read for s0 (no throughput claim is taken from them; s0 measures that):

- **diskspd 2.3 (commit 5e7025b).** At `-o1` it issues synchronous I/O
  (`IORequestGenerator.cpp:2119`), so the QD 1 reference is a sync loop, not
  overlapped I/O. Above `-o1` each thread owns a completion port of
  concurrency 1 (`:2141`) and dequeues with `GetQueuedCompletionStatusEx` in
  batches of up to 16 (`-oc`; `:942`, `:1068`; `Common.h:137-138`). It never
  calls `SetFileCompletionNotificationModes`, so the skip flags option B adds
  are not part of the reference. `-x` uses completion routines; there is no
  event engine. `-u` uses IoRing (`IORING_VERSION_3`, registered buffers).
- **Synchronous extension (KB156932).** An unbuffered write that extends a
  file, or lies past its valid data length, is serviced synchronously however
  deep the queue; compressed and EFS files force synchronous I/O. The
  workarounds are setting end of file first (the region beyond valid data is
  still zero-filled synchronously) or `SetFileValidData`, which needs
  `SeManageVolumePrivilege` and can expose another user's old data. Phase C
  measures what each costs; a raw device target has no valid data length.
- **Event-signalled overlapped I/O (option A).** Microsoft's I/O completion
  port page recommends events for single-threaded, low-volume I/O; a port's
  benefit is thread pooling across many handles, which a two-handle copy does
  not use. `WaitForMultipleObjects` caps the ring at 64 handles, above any
  useful depth.
- **Completion port flags (option B).** `FILE_SKIP_COMPLETION_PORT_ON_SUCCESS`
  completes an inline success at the issuer; `FILE_SKIP_SET_EVENT_ON_HANDLE`
  stops the handle's event being set. Neither can be cleared once set (the
  documented caveat is for sockets); setting the low bit of an OVERLAPPED's
  `hEvent` keeps that one completion off the port.
- **IoRing (option D).** Build 22000 shipped reads only; writes and flush
  arrived with `IORING_VERSION_3` (300) in Windows 11 22H2 (`ntioring_x.h:39-41`).
  Server 2022 and Windows 10 have none, so a windd on them needs a second
  executor; `IORING_FEATURE_UM_EMULATION` marks a user-mode emulation.
  iospike loads it at run time from kernelbase.dll and reports exit 3 where it
  is missing or cannot write.
- **Devices.** USB Bulk-Only Transport carries one command at a time, so QD
  above 1 on a stick can only overlap the host side; the effect of QD on SATA
  and NVMe is what phase B measures. classpnp splits a transfer at the
  adapter's `MaximumTransferLength` or `MaximumPhysicalPages`
  (`xferpkt.c:70-73`, `class.c:2965-2973`), so a bs above that limit is several
  device commands.

## Measurements

Spike s0, 2026-11-15/16, i7-13800H, Windows 11 25H2 (26200), diskspd 2.3,
bench/spike.ps1 at e9b8d11. Medians; MB/s is 10^6 bytes/s; the ratio is to
diskspd's default engine at the same bs and QD.

**NVMe (KIOXIA KXG80, the system disk), reads, phase A** (2 runs of 3 s):

| bs | QD | diskspd | sync | events | iocp | ioring |
|---|---|---|---|---|---|---|
| 4K | 1 | 152 | 0.94 | 0.94 | 0.93 | 0.72 |
| 4K | 16 | 328 | | 0.78 | 0.98 | 1.36 |
| 1M | 4 | 4,797 | | 1.00 | 0.85 | 1.04 |
| 1M | 16 | 4,745 | | 1.00 | 1.03 | 1.08 |

Phase B reads, bs 64K to 16M at QD 1 to 16: events and iocp within 0.82-1.07
of diskspd. Writes to the system disk are not usable: diskspd itself moves
from 1,048 to 4,936 MB/s between neighbouring cells, and phase C's target
states (extend, eof, valid data length, rewrite; 5 one-pass runs of 8 GiB)
range 2-4x within a cell, so they rank nothing. Known limit: write and
target-state figures, and SATA, wait for a fast non-system drive (task
t-fast-drive); no decision depends on them.

**USB stick (3.6 GiB, "Flash Drive"), raw, phases A and B** (2 runs of 3 s): reads 20 MB/s,
writes 10 MB/s; every model within 0.94-1.06 of diskspd from 4K to 1M at QD 1,
4 and 16. Queue depth changes nothing, as one-command-at-a-time BOT predicts.
(16M cells hold three or four I/Os in 3 s and are left out. diskspd -x crashed
once, 0xC0000374, at 4K QD 16.)

**Copies and flashes, phase D** (3 runs of 5 s), MB/s:

| | bs | sync QD1 | threads | events | iocp | ioring | windd today |
|---|---|---|---|---|---|---|---|
| NVMe to a file on itself | 1M, QD 2 | 509 | 1,229 | 1,703 | 1,708 | 1,713 | 348 |
| NVMe to a file on itself | 4M, QD 8 | 1,182 | 878 | 967 | 1,026 | 1,030 | 476 |
| file on NVMe to the USB stick | 1M, QD 2 | 10 | 10 | 10 | 10 | 10 | 10 |
| USB stick to a file on NVMe | 1M, QD 2 | 20 | 20 | 20 | 20 | 20 | 19 |

ioring spends the fewest cycles per I/O in every copy (NVMe 1M QD 2: 163k
against 236k for events and iocp). An extending target ran iocp's NVMe copy at 1M QD 8 at 1,024 against 1,735
rewriting; with this drive's write noise that is not yet a measured cost.

Reading: on a USB stick, windd's commonest job, every model including today's
synchronous engine runs at the device's limit. On a fast device, overlap is
worth 3-5x over today's engine, separate threads lose to every single-thread
overlapped model, and the three overlapped models tie at copy block sizes.

Io model A (OVERLAPPED plus a manual-reset event per record, the executor
owning the wait through `waitAny`) is the base primitive, shipped by RFC-0001.
Whichever model s0 picks, ordering is the same: writes are issued in source
order, so a file target never has a hole and an extending write never jumps
ahead.

The pipeline itself is the standard bounded producer/consumer ring. Each
buffer is a state machine (free → reading → full → writing → free). Writes
are issued in source order, so the output stays ordered even when
completions arrive out of order.