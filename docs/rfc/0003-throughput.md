+++
type       = "rfc"
id         = "0003"
title      = "RFC-0003 — Throughput: overlapped I/O pipeline and block-size selection"
state      = "seed"
profile    = "rfc-flow@6"
wiring     = "unproven"
review     = "unreviewed"
size       = "l"
value      = "med"
blocked_by = ["0001", "0007"]

[[decision]]
id       = "D-cost-target"
title    = "windd owes at least 95% of diskspd's sequential throughput at the same bs and QD"
resolves = ["cost-target"]
state    = "accepted"
body     = "Corey, 2026-11-15, picking cost-target.A. diskspd (-s sequential, -Su: unbuffered and not write-through, as windd opens without oflag=sync) on the same device, block size and queue depth is the reference; s2's gate fails a copy below 95% of it. At -o1 diskspd does synchronous I/O, so the QD 1 reference is a synchronous loop (IORequestGenerator.cpp:2119 at v2.3). The bench host carries diskspd 2.3 or later. Architecture round 1 made it measurable without changing it: 'bs' is the transfer size windd issues (--transfer-size), 'QD' is each side's depth (--queue-depth), a copy's reference is the slower of diskspd reading the source and writing the target, and the protocol and its exclusions are in Design: the cost-target protocol."

[[decision]]
id       = "D-io-model"
title    = "The copy engine is one thread on an I/O completion port, batched dequeue, skip-on-success and skip-set-event"
resolves = ["io-model"]
state    = "accepted"
body     = "Corey, 2026-11-16, picking io-model.B on s0's figures: events, iocp and ioring tie on copy throughput (NVMe 1M QD 2: 1,703 / 1,708 / 1,713 MB/s; USB stick: all at the device's 10 and 20 MB/s), and only the completion port held diskspd's figure in every cell (events fell to 0.78 at 4K QD 16). IoRing's saving is CPU alone: 0.58 against 0.41 GHz on the NVMe copy at 1M, 3-4% of one core, nothing measurable on a stick, while it would need a second executor on Windows 10 and Server 2022. Corey's bar: resource use matters, but not for a small difference with no speed difference. IoRing returns as its own RFC only with a measurement where a device outruns the port; its bindings would then be their own module (win32ioring.nim), not a separate package."

[[decision]]
id    = "D-completions"
title = "Endpoints issue; a Completions queue owns the wait. Io.wake, poll and the blocking finish leave the Endpoint interface"
state = "accepted"
body  = "Architecture round 1, 2026-11-17. RFC-0001's Endpoint was shaped by per-record events (Io.wake, poll, a finish that blocks on one record); a port dequeues whichever record finished and never reports an inline success. Endpoint keeps issue (start, cancel) and gains attach(q); a Completions object owns reap, post and close. start returning stDone means the result is in the record now: Mem, Null, an issue-time error and a skip-on-success inline completion are one case. Checked against three executors before it freezes: the Windows port (stPending then reap), a POSIX synchronous arm (always stDone, reap never reached), and a ring API such as io_uring or IoRing (start queues, reap submits and waits); the one rule that makes the third fit is that a pending start may be issued to the kernel as late as the next reap. Supersedes RFC-0001's line that RFC-0003 'waits with waitAny on their wake handles'."

[[decision]]
id    = "D-one-executor"
title = "One executor; depth is its parameter, and depth 1 is today's command sequence"
state = "accepted"
body  = "Architecture round 1, 2026-11-17. The synchronous step loop (engine.nim) is deleted in the executor slice, not kept as a second path. Each side's depth is min(requested, the endpoint's maxDepth, what the memory budget allows); a pipe, a buffered fallback, RFC-0005's rescue and a POSIX synchronous endpoint are depth 1 on the same code. Shape(1, 1) must emit exactly today's command sequence, including the stage read overlapping the merge reads, and the ring's tests assert it."

[[decision]]
id    = "D-port-lifetime"
title = "The port is session-scoped at the composition root; attach happens in the executor after every probe; foreign overlapped calls on an attached handle are tagged"
state = "accepted"
body  = "Architecture round 1, 2026-11-17. Port association and the skip flags are permanent, and the data handles have other users: the open probe, devquery's ioctls, the pin re-reads, the device-write flush and set-end, RFC-0004's verify pass. So the port outlives every endpoint (created in cli, closed last); attach runs at copy start, is idempotent for the same port and refuses another; every non-ring overlapped call on an attached handle goes through one win32io helper that sets the low bit of hEvent, so it never posts a packet; a dequeued OVERLAPPED the executor's record table does not hold is a Defect, never a cast. Per handle, the skip mode is recorded from SetFileCompletionNotificationModes' result: a handle where it failed runs always-dequeue, so an inline success is never settled twice."

[[decision]]
id    = "D-stop-wake"
title = "A stop reaches the port as a posted packet, under the Region lock that already guards the cancellable region"
state = "accepted"
body  = "Architecture round 1, 2026-11-17. GetQueuedCompletionStatusEx cannot wait on the stop event. Options weighed: a timed dequeue polling the flag (bounded latency, wake-ups while a device stalls), NtAssociateWaitCompletionPacket (binds the event to the port; native API), a posted packet. The posted packet is documented, has no latency and no polling, and the handler already takes stop.nim's Region lock to signal the event; the Completions object registers its port there at creation and unregisters it at close under the same lock, so the handler never posts to a closed port. The POSIX analogue is an eventfd the reap also waits on."

[[decision]]
id    = "D-io-size"
title = "Throughput tuning changes the transfer size and the depth, never bs; there is no bs=auto"
state = "accepted"
body  = "Architecture round 1, 2026-11-17. bs is dd's unit for count, skip and seek, resolved when operands are parsed, before any device is open; the I/O size is already its own operand (--transfer-size, default max(ibs, obs, 1 MiB)). Redefining bs by device would change what count=N means. Tuning keys on facts known after open and sets --transfer-size and --queue-depth when the user gave neither. --queue-depth=N is public, beside --transfer-size: the cost target is owed at the depth the user picks, and RFC-0005 needs depth 1."

[[decision]]
id    = "D-taps"
title = "The ring offers two ordered taps: filled (source order, at read completion) and confirmed (plan order, after the write); a slot is free after both"
state = "accepted"
body  = "Architecture round 1, 2026-11-17. Today's Observer fires after the write is confirmed; on one port thread a hash there serialises with completion handling. The ring exposes both points and holds the buffer until both have run, so RFC-0004 chooses where its hash runs without reshaping the ring; progress and today's Observer bind to confirmed. Both are in plan order, so RFC-0004's 'must not reuse a buffer until observers have seen it, in source order' holds either way."

[[decision]]
id       = "D-target-prep"
title    = "Measure first: new file targets keep extending and stay out of the gate until t-fast-drive's figures choose a preparation"
resolves = ["target-prep"]
state    = "accepted"
body     = "Corey, 2026-11-17, picking target-prep.C. Neither setting EOF up front nor SetFileValidData is known to help on s0's data, and setting EOF alone may leave writes past valid data length synchronous. Until t-fast-drive measures them on a drive that can, a new file target is extended as today and compare.ps1 does not gate the extending cell; the trace names the preparation. On those figures a new fork picks between set-EOF and an opt-in SetFileValidData (never a default: a kill exposes stale data), and s10 implements it."

[[decision]]
id       = "D-default-target"
title    = "At default operands windd owes 95% of diskspd's best sequential cell on that device"
resolves = ["default-target"]
state    = "accepted"
body     = "Corey, 2026-11-17, picking default-target.A as the best-in-class design. The same-shape target (D-cost-target) passes a depth-1 engine, so it cannot tell whether the defaults use the pipeline; this one can. With no --transfer-size and no --queue-depth, windd's rate is held against the best median diskspd cell over transfer 64K..16M x depth 1..16 on the same device (for a copy, the slower side's best), at the same 0.95 and with the same inconclusive band. compare.ps1 runs that grid once per device; s8's provisional default and s12's per-bus table must each earn it."

[[task]]
id     = "s0"
title  = "Measurement spike: every io-model candidate (bench/iospike.nim) beside diskspd's three engines, bs 4K..16M x QD 1..16, copies and flashes, on the system NVMe and a USB 3 stick; record results in this RFC"
owner  = "corey"
state  = "done"
reason = "Corey, 2026-11-17: closed on the NVMe and USB figures (Measurements), which decided io-model; the fast-drive gap moves to t-fast-drive."
body   = "Stage-1 evidence, measured before the design is fixed, so a task rather than a build slice. bench/iospike.nim runs one sequential stream through each candidate (sync, threads, events, iocp, ioring), proven byte-exact by bench/build_iospike.nim; bench/spike.ps1 runs them beside diskspd (default, -x, -u) in four phases (A model, B profile, C target state, D copy and flash) and writes bench/results/spike-<stamp>.csv and .md. It fixed io-model; target preparation and the per-bus defaults it did not fix, and they are item target-prep and slice s12. Scope narrowed from NVMe, SATA SSD and USB by Corey's call: write and target-state figures on a fast non-system drive, and SATA, wait for hardware (task t-fast-drive)."

[[task]]
id    = "t-fast-drive"
title = "Rerun bench/spike.ps1 phases A-D on a fast non-system drive (SATA SSD, or NVMe in a UASP or Thunderbolt enclosure) and add its figures to Measurements"
owner = "corey"
state = "open"
body  = "s0 measured writes and file target states (extend, eof, vdl, rewrite) only on the system NVMe, where background I/O made them vary 2-4x; they rank nothing yet. Its figures decide item target-prep, fill s12's SATA rows, and give compare.ps1 its write and copy cells. A USB enclosure must be UASP (Device Manager: USB Attached SCSI), not BOT. Run: format NTFS, then bench/spike.ps1 -Disks N elevated."

[[slice]]
id    = "s1"
title = "bench/compare.ps1: the cost-target verdict (pass, fail, inconclusive) for windd.exe against diskspd, per the protocol in Design"
state = "pending"
gate  = "bench/compare_selftest.ps1"
body  = "First, so the load-bearing property is measured from slice 1 and every later slice is judged by it. Cut from spike.ps1's Invoke-Windd and Invoke-DiskSpd; runs bin/windd.exe at the shape its trace reports, diskspd at the same transfer size and per-side depth, interleaved repeats, and prints a verdict per cell. The selftest feeds canned CSV (pass, fail, an inconclusive spread, a copy's min-of-two reference) in the style of tests/host/*_selftest.ps1. The first live run on today's exe is recorded in Measurements as the red baseline. Modules: bench/compare.ps1, bench/compare_selftest.ps1."

[[slice]]
id    = "s2"
title = "Completion-port bindings and owner: CreateIoCompletionPort, GetQueuedCompletionStatusEx, PostQueuedCompletionStatus, SetFileCompletionNotificationModes; an Owned port; win32port.nim"
state = "pending"
gate  = "tests/unit/t_port.nim"
body  = "OVERLAPPED_ENTRY with an sdkLayout assert; a port handle kind in win32own; win32port.nim creates a port, associates a handle and sets the skip flags (returning which mode took), reaps a batch, posts. Gate, in the container: an inline success on an attached buffered file posts no packet; a named-pipe read forced pending posts exactly one; a call whose hEvent carries the low bit posts none; a second association to another port is refused. Modules: win32.nim, win32types.nim, win32own.nim, win32port.nim (new; rules.list rows including raises)."

[[slice]]
id    = "s3"
title = "ring.nim: the sans-I/O pipeline state machine (slots, joins, in-order write issue, ordered taps, stop and error latch)"
state = "pending"
gate  = "tests/unit/t_ring.nim"
body  = "Pure, per Design: the ring. initRing(plan, shape), next() yields commands, done(slot, kind, res) feeds results, stop(), inFlight(), outcome(). Needs a plan cursor: plan.nim exports first(p) and after(p, t), the schedule itself unchanged. Gate: over enumerated and randomised completion orders, inline and deferred, a failure at slot k and a stop at step j: writes issue in plan order, write k only after reads 0..k completed, in-flight never exceeds the shape, filled and confirmed run in plan order, bytesOut is the contiguous confirmed prefix, inFlight is 0 at the end; Shape(1, 1) emits today's command sequence; a same-file notrunc copy with the target behind the source matches a Mem oracle. Modules: ring.nim (new; pure rows: raises, tags, noSideEffect), plan.nim (cursor)."

[[slice]]
id    = "s4"
title = "The Completions contract on Endpoint (attach, start's stDone meaning, reap, post, close) and its test consumers"
state = "pending"
gate  = "tests/unit/t_completions.nim"
body  = "Per Design: the executor contract. A ScriptedCompletions in tests/support holds stPending records and releases them in a scripted order through post; ManualEndpoint and the fHang fault complete through post instead of setEvent; Mem and Null stay inline. Gate: an inline start is never reaped; a scripted out-of-order release reaps in that order; close() with records pending drains them all; a stop posted while reaping returns the stop. Modules: endpoint.nim, faults.nim, tests/support/manualendpoint.nim."

[[slice]]
id    = "s5"
title = "Win32 Completions: the port behind the contract, record-table demux, per-handle skip mode, settle through GetOverlappedResult(bWait=FALSE)"
state = "pending"
gate  = "tests/unit/t_overlapped.nim"
body  = "win32io's records lose their per-record event; a dequeued entry is found in the executor's record table (an unknown OVERLAPPED is a Defect) and settled through GetOverlappedResult(bWait=FALSE), so the Win32 error codes in RFC-0001's vectors keep one mapping. Gate extends t_overlapped: inline, pending through a pipe, a handle in always-dequeue mode never settles twice, close() drains. Modules: win32io.nim, win32port.nim."

[[slice]]
id    = "s6"
title = "The executor at depth N: engine.nim as a shell over ring and Completions; the step loop deleted; the stop wake posted under the Region lock"
state = "pending"
gate  = "tests/unit/t_engine_depth.nim"
body  = "engine.nim: perform ring commands until none, reap, feed done, with one try/finally that closes the queue (the safety rule, now in close). The shell checks the stop between commands, so an all-inline stream still sees it. stop.nim gains the port registration; interrupt.nim posts the stop packet. Gate: two or more reads started before the first completes; reverse-order completion is byte-exact; a fault at slot k drains every record; a Defect leaves every record finished; t_engine_slots and t_engine_fuzz run at depths 1, 2 and 8, the fuzz's 'target is exactly the confirmed prefix' restated per Design: failure at depth. Modules: engine.nim, stop.nim, interrupt.nim."

[[slice]]
id    = "s7"
title = "Foreign overlapped calls on an attached handle: one tagged helper in win32io; devquery and the open probe use it; no file-object waits after attach"
state = "pending"
gate  = "tests/unit/t_ioctl_call.nim"
body  = "devquery's ioctl and settled path and win32file's open probe build their OVERLAPPED through the helper (hEvent low bit set, an owned event to wait on). The host vector proves the synchronous calls too: FlushFileBuffers and SetEndOfFile on an attached device handle complete, and no stray packet reaches the next reap (tests/host/device_write_e2e.ps1 gains the case). Modules: win32io.nim, devquery.nim, win32file.nim."

[[slice]]
id    = "s8"
title = "Shape: shape.nim (requested depth, endpoint maxDepth, 256 MiB ring budget, default depth 2) and the --queue-depth=N switch"
state = "pending"
gate  = "tests/unit/t_shape.nim"
body  = "Pure shapeFor(plan, src, dst, asked): Shape, per Design: memory and shape. The default is phase D's best copy cell (transfer 1 MiB, depth 2 per side) until s12's table replaces it. --queue-depth=N beside --transfer-size, with its help row and goldens. Gate: t_shape (budget reduces depth before failing; one slot that does not fit is the allocation failure it is today; a staged plan counts its stage per slot) and t_operands. Modules: shape.nim (new, pure), operands.nim, help.nim."

[[slice]]
id    = "s9"
title = "Wiring: the Completions at cli's composition root, both copy call sites (cli, devicewrite) on the new executor, depth and executor on the trace's xfer line"
state = "pending"
gate  = "tests/e2e/t_copy_depth.nim"
body  = "The property becomes reachable through windd.exe with default operands here. Gate: t_copy_depth runs the golden vectors through windd.exe at --queue-depth 1, 2 and 8 and asserts the trace's depth fields; t_golden_trace's contract grows the fields; tests/host/device_write_e2e.ps1 and device_e2e.ps1 pass on the host; compare.ps1's read cell turns green on the bench host. Modules: cli.nim, devicewrite.nim, trace.nim."

[[slice]]
id    = "s10"
title = "File target preparation, per item target-prep"
state = "pending"
gate  = "tests/unit/t_engine_presize.nim"
body  = "Per D-target-prep: waits on t-fast-drive's figures and the fork they settle (set-EOF or opt-in SetFileValidData). Whatever is chosen, the target's length after a fault, a stop and a Defect is finalEof's (the confirmed prefix), and the trace names the preparation used. Modules: engine.nim, plan.nim."

[[slice]]
id    = "s11"
title = "The bus fact on the opened endpoint (EndpointInfo), for shape and trace"
state = "pending"
gate  = "tests/unit/t_devicecap.nim"
body  = "Today bus type reaches only the inventory rows. A file endpoint joins its volume to its disk. Lands after RFC-0008 s6c's BusType rename or adopts its name. Modules: openinfo.nim, win32device.nim."

[[slice]]
id    = "s12"
title = "Per-bus defaults: autotune.nim's table (transfer size and depth by bus) behind shapeFor, from s0 and t-fast-drive's figures"
state = "pending"
gate  = "tests/unit/t_autotune.nim"
body  = "Pure table, consulted only when the user gave neither --transfer-size nor --queue-depth. The NVMe and USB rows come from s0; the SATA rows wait on t-fast-drive. Done when compare.ps1 at default operands passes per default-target on each measured bus class. Modules: autotune.nim (new, pure), shape.nim."

[[item]]
id       = "target-prep"
title    = "How is a new file target prepared, given that extending unbuffered writes are synchronous?"
question = "A copy to a new file today truncates the target and extends it with every write, which Windows services synchronously at any queue depth (KB156932), so the overlapped pipeline may collapse to depth 1 on the write side for windd's default device-to-file shape. Should windd set the file's end up front, use SetFileValidData when the privilege is held, or keep extending and leave extending targets out of the cost-target gate until t-fast-drive's figures show which preparation works?"
state    = "resolved"
owner    = "corey"
kind     = "design"
recommendation = "target-prep.C"
lean     = "Neither preparation is known to help on this data: s0's one extending figure (1,024 against 1,735 MB/s) is on the drive whose writes vary 2-4x, and setting the end of file alone may still leave every write beyond valid data length synchronous. C ships the pipeline without guessing, keeps today's on-disk behaviour, and decides A or B on a drive that can measure them; B is never a default either way, because a kill exposes another user's old data."
choice = "target-prep.C"
reason = "Corey, 2026-11-17: measure first; keep extending and leave extending file targets out of the gate until t-fast-drive's figures decide between setting EOF and SetFileValidData. See D-target-prep."

[[option]]
id    = "target-prep.A"
of    = "target-prep"
title = "Set the end of file to the planned length before the first write; cut back to the confirmed prefix on every exit"
cost  = "Disk-full fails before any byte moves (exit 2), a hard kill leaves a full-length file, an unbounded source cannot be pre-sized, and RFC-0006's conv=sparse must skip it; may not remove the synchronous servicing if writes past valid data length are still synchronous."

[[option]]
id    = "target-prep.B"
of    = "target-prep"
title = "SetFileValidData up to the planned length when SeManageVolumePrivilege is held, behind an explicit opt-in"
cost  = "Needs elevation plus the privilege enabled before open; until a write lands, the file's tail holds whatever the disk held before, so a kill or a short copy exposes stale data. Only ever opt-in."

[[option]]
id    = "target-prep.C"
of    = "target-prep"
title = "Keep extending; the gate excludes extending file targets until t-fast-drive's figures decide between A and B"
cost  = "The default device-to-file copy may run at write depth 1 until then, and the load-bearing property holds for device, null and rewrite targets only in the meantime."

[[claim]]
id    = "target-prep.c1"
of    = "target-prep"
text  = "With eof=truncate, the executor truncates the target to its start before the first transfer, so every write extends the file."
basis = "read"
ev    = ["src/windd/engine.nim#L177-L181"]

[[claim]]
id    = "target-prep.c2"
of    = "target-prep.C"
text  = "s0's only extending-target figure is iocp at 1M QD 8: 1,024 MB/s against 1,735 rewriting, on the system NVMe whose writes vary 2-4x between runs."
basis = "ran"
ev    = ["docs/rfc/0003-throughput.md#L663-L664"]

[[claim]]
id    = "target-prep.c3"
of    = "target-prep.A"
text  = "Setting end of file first still leaves the region beyond valid data length to be zero-filled synchronously, per KB156932 as read for s0."
basis = "read"
ev    = ["docs/rfc/0003-throughput.md#L594-L598"]

[[item]]
id       = "default-target"
title    = "What does windd owe at its default operands?"
question = "The decided cost target compares windd with diskspd at the same transfer size and queue depth, and at depth 1 the reference is a synchronous loop, so a depth-1 engine already meets it: nothing in the target fails if the defaults never use the pipeline. Should the defaults owe more: windd with no --transfer-size or --queue-depth reaching 95% of diskspd's best sequential cell on that device, or only beating windd's own depth 1, or nothing beyond the same-shape target?"
state    = "resolved"
owner    = "corey"
kind     = "design"
recommendation = "default-target.A"
lean     = "The user-visible claim (3-5x on fast devices) lives entirely in the defaults, and A is the only option that turns a gate red if the defaults regress to depth 1. It is device-relative like the decided target, it reuses the same 95%, and it is measured by the same compare.ps1; the grid it searches is bounded (transfer 64K..16M, depth 1..16) so the reference is a finite set of diskspd runs."
choice = "default-target.A"
reason = "Corey, 2026-11-17: the best-in-class design; at default operands windd owes 95% of diskspd's best sequential cell on the device. See D-default-target."

[[option]]
id    = "default-target.A"
of    = "default-target"
title = "At default operands windd reaches 95% of diskspd's best sequential cell on that device (transfer 64K..16M x depth 1..16)"
cost  = "compare.ps1 runs the grid once per device to find the best cell (minutes per device); s12's table must earn it per bus class."

[[option]]
id    = "default-target.B"
of    = "default-target"
title = "At default operands windd beats its own --queue-depth 1 by a stated margin on fast devices; no absolute reference"
cost  = "Catches a regression to depth 1 but not a default that is merely poor; the margin is a number with no device meaning."

[[option]]
id    = "default-target.C"
of    = "default-target"
title = "Nothing beyond the same-shape target; the defaults are tuned but not gated"
cost  = "A default of depth 1 passes every gate; the throughput this RFC exists for is never asserted."

[[claim]]
id    = "default-target.c1"
of    = "default-target"
text  = "Today's executor runs depth 1."
basis = "read"
ev    = ["src/windd/engine.nim#L6"]

[[claim]]
id    = "default-target.c2"
of    = "default-target.C"
text  = "At QD 1 the cost target's reference is diskspd's synchronous loop, and s0's sync model ran at 0.94 of it reading NVMe at 4K and at the device's limit on the stick."
basis = "ran"
ev    = ["docs/rfc/0003-throughput.md#L585-L587", "docs/rfc/0003-throughput.md#L633"]

[[claim]]
id    = "default-target.c3"
of    = "default-target.A"
text  = "On the NVMe copy, depth 2 ran at 1,708 MB/s against 509 for the synchronous loop and 348 for today's windd."
basis = "ran"
ev    = ["docs/rfc/0003-throughput.md#L657"]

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
cost  = "The executor changes from RFC-0001's per-record events to the port: each endpoint handle is associated with the port (permanently, as are the skip flags once set), and an inline success is completed by the issuer rather than dequeued."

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

RFC-0001's engine runs depth 1: the source idles while each buffer is
written and the target idles while each buffer is read. This RFC keeps
RFC-0001's schedule (`transfers(plan)`, the windows, the merges) and replaces
the executor: a pure ring decides what to issue, one thread issues it and
reaps completions from an I/O completion port (D-io-model), and a copy keeps
several reads and writes in flight. The Endpoint interface changes with it:
endpoints still issue, but a completion queue, not a per-record event, tells
the executor what finished (D-completions). There is one executor; depth is
its parameter (D-one-executor).

## Load-bearing property

**`windd.exe` copying device to null, device to file, and file to an
opted-in raw device reaches at least 95% of diskspd's sequential throughput
at the transfer size and per-side queue depth its trace reports (the
protocol below), and stays byte-exact against every RFC-0001 E2E vector.**
What it owes at its default operands is item `default-target`; which file
targets the gate covers before `target-prep` is decided is that item's
answer.

Done is an end-to-end run, not a passing suite: see Definition of done.

## Design

### The executor contract (D-completions)

```nim
type
  Completions* = ref object of RootObj      # the port (Windows), a FIFO (tests)
  Completion* = object
    io*: Io
    res*: IoResult
method attach*(e: Endpoint; q: Completions): VoidResult {.base.}  # before the first start; idempotent
method start*(e: Endpoint; io: Io; rq: Xfer): Started {.base.}    # stDone: result is in io now
method cancel*(e: Endpoint; io: Io) {.base.}
method reap*(q: Completions; into: var openArray[Completion];
             stop: StopSignal): Answer[int] {.base.}             # >= 1 completion, or the stop
method post*(q: Completions; io: Io; res: IoResult) {.base.}     # decorators, fakes
proc close*(q: Completions)                                      # drains every pending record
```

`Io.wake`, `poll` and the blocking `finish` leave the interface. `stDone`
covers every completion the executor learns of at issue: Mem and Null, an
issue-time error, and a skip-on-success inline completion. A pending start
may reach the kernel as late as the next `reap`, which is the rule that lets
a submission-ring backend (io_uring, IoRing) implement the same contract.
`awaitOrStop` stays for probes and ioctls, which are not ring I/O.

### The ring (pure, `ring.nim`)

The ring owns no I/O: `initRing(plan, shape)`, `next()` yields the next
command (read, merge read, compose, write, retire, cancel), `done(slot, kind,
res)` feeds a result, `stop()` latches, `outcome()` reports. The executor is
a shell of a few dozen lines: perform commands until `next` has none, `reap`,
feed `done`, checking the stop between commands (an all-inline stream, such
as a cached file to null, never reaches a `reap`), all inside one
`try/finally` that calls `close`.

A slot moves free → reading → filled → writing → written → free. *reading*
is a join: the window read plus, on the first and last windows of a merged
plan, the merge reads of the target's kept sectors, then a compose. A
written slot waits for its predecessors before it retires, because the taps
run in plan order (D-taps): *filled* fires in source order once a slot's
read is complete and every earlier slot's has fired; *confirmed* fires in
plan order after the write; the slot is free after both. Progress and the
Observer bind to *confirmed*.

**Invariants** (each a `t_ring` property):

- Target windows are pairwise disjoint and kept sectors occur only in the
  first and last windows, so a merge read conflicts with no other window's
  write: there is no cross-window barrier, only the join inside one slot.
- Writes are issued in plan order, and write *k* only after reads 0..*k*
  completed. That is what makes an admitted same-file `notrunc` copy with
  the target behind the source safe at any depth: write *k* lands below
  every source byte not yet read.
- In flight never exceeds the shape's per-side depth.
- Every issued record is reaped before `close` returns.

`Shape(readDepth: 1, writeDepth: 1)` emits exactly today's command sequence.

### The Windows completion port (D-port-lifetime)

One port per process, created at the composition root (`cli`) before any
endpoint and closed after the last. `attach` runs in the executor after every
probe: it associates the handle, sets `FILE_SKIP_COMPLETION_PORT_ON_SUCCESS |
FILE_SKIP_SET_EVENT_ON_HANDLE`, and records per handle which mode took. A
handle where the flags failed runs always-dequeue: its inline successes are
reaped, never settled at issue. Attaching the same handle again is a no-op,
which is what RFC-0004's verify pass and the second `copy` on one endpoint
rely on.

A dequeued entry is looked up in the executor's record table; an OVERLAPPED
the table does not hold is a Defect. Each entry is settled through
`GetOverlappedResult(bWait=FALSE)`, so a status reaches the error vectors
through the same mapping as today. Every overlapped call on an attached
handle that is not ring I/O (devquery's ioctls and its settle, the open
probe, the pin re-reads) goes through one win32io helper that sets the low
bit of `hEvent` and waits on its own event, so it posts no packet; nothing
waits on the file object after attach. The synchronous calls a device write
makes afterwards (`FlushFileBuffers`, `SetEndOfFile`) are proven on an
attached handle by a host vector (s7).

### Stop and drain (D-stop-wake)

The interrupt handler, holding the Region lock it already takes, signals the
stop event and posts a reserved-key packet to the registered port; `reap`
returns the stop on that key. A Completions object registers its port with
the Region at creation and unregisters it at close under the same lock.

On any ending (the plan ran out, an error, a stop, a Defect unwinding) the
ring issues nothing more, the executor cancels every pending read
(`CancelIoEx` per record), and `close` reaps until nothing is outstanding.
`close` never dequeues with nothing outstanding, so a stream that completed
everything inline cannot hang there. Writes are never cancelled, as today;
the stop latency is the in-flight write bytes over the device's write rate:
2 MiB at the default shape, at most the 256 MiB ring budget on a user-chosen
shape (about 25 s on the measured 10 MB/s stick).

### Failure at depth

- The error reported is the first in plan order. Later completions are
  drained, and their errors are traced, not reported.
- `bytesIn` is the contiguous completed-read prefix and `bytesOut` the
  contiguous confirmed-write prefix (`bytesIn >= bytesOut`). Both are
  deterministic under any completion order.
- A resizable target is cut to `finalEof` of `bytesOut`, as today.
- A device or `notrunc` target may hold up to `writeDepth - 1` written
  windows beyond `bytesOut`, never a hole below it. The summary says so when
  it happens. RFC-0005, which needs "the target is exactly the confirmed
  prefix", runs at write depth 1.
- On a stop, filled but unwritten buffers are dropped, so `bytesIn >
  bytesOut` is expected.

### Memory and shape

`shapeFor(plan, src, dst, asked)` is pure.

- **Per-side depth:** `min(asked or the default, the endpoint's maxDepth)`.
  A pipe, a buffered fallback, a compressed or EFS target, and a POSIX
  synchronous endpoint are depth 1.
- **Slots:** `readDepth + writeDepth + 1`, each one window plus, for a
  staged plan, one stage.
- **Budget:** depth is reduced until the ring fits 256 MiB (16 MiB x 16
  slots). Only a single slot that does not fit is the allocation failure it
  is today (exit 2, before any I/O).
- **Allocation:** all slots are carved from one aligned allocation made
  before the first transfer.
- **Default:** transfer 1 MiB (today's default) and depth 2 per side, phase
  D's best copy cell, until s12's per-bus table replaces it.

### Operands and trace (D-io-size)

`--queue-depth=N` sits beside `--transfer-size=N`; `bs` keeps its dd meaning.
The trace's xfer line gains each side's depth, the executor and the target
preparation used, so every gate asserts what ran. While a copy is in flight,
progress ticks on a `reap` timeout as well as on *confirmed*, so the meter
does not stall between bursts.

### The cost-target protocol (`bench/compare.ps1`)

- **Shapes:** windd runs at the shape its trace reports; diskspd runs at the
  same transfer size (`-b`) and depth (`-o`), `-s -Su -t1`.
- **Copy reference:** the slower of diskspd reading the source (`-w0`) and
  writing the target (`-w100`).
- **Repeats and statistic:** at least 5 interleaved repeats of each, rotated;
  the statistic is the median.
- **Verdict:**
  - *pass* at or above 0.95;
  - *fail* below it;
  - *inconclusive* when diskspd's own spread in that cell (max over min,
    minus 1) exceeds 5%, as on the system disk's writes.
- **windd's rate** is the transfer loop's own elapsed time, from the trace.
  Lock, dismount and the final flush are outside it, as diskspd has none.
- **Gated cells:**
  - `disk:N` to null;
  - `disk:N` to a file being rewritten;
  - a file to an opted-in raw USB or SD disk;
  - a new, extending file target, once `target-prep` is decided.
- **Outside the gate:** writes to the system disk, `oflag=sync` (its
  reference would be `-Sh`), the buffered fallback, staged (unaligned
  skip/seek) plans and compressed or EFS targets. These are traced, not
  gated.

s0's own prototype read 0.85 of diskspd at 1M QD 4 and 0.82-1.07 across
phase B on the system disk. The inconclusive band exists for that disk's
noise, and the gated cells are judged on t-fast-drive's drive.

### Other RFCs

- **RFC-0001:** its line that RFC-0003 "waits with `waitAny` on their `wake`
  handles" is superseded by D-completions. Its fuzz property "the target is
  exactly the confirmed prefix" holds as stated for resizable targets and
  at write depth 1.
- **RFC-0004:** chooses *filled* or *confirmed* for its hash (D-taps). Its
  verify pass reuses the attached handle (D-port-lifetime).
- **RFC-0005:** runs the same executor at depth 1 (amended in 0005).
- **RFC-0006:** a pipe cannot be attached and has no offsets, so it is a
  depth-1, always-`stDone` endpoint on this executor. `conv=sparse` skips
  target preparation.
- **RFC-0008:** `Completions` is a platform facade
  (`platform/completions`). The port stays in the Windows adapter and the
  ring and the executor shell stay core. 0008's s2 wait facade
  (`Waitable`, `waitAny`) should be validated against this contract, not
  against the event executor this RFC retires, so 0003's s2-s6 land before
  0008's s2. 0008 s6c's `BusType` rename precedes s11.

## Method

Per the flow's algorithm rule, the design is fixed by measurement, not
asserted. Spike s0 ran before any engine code changes.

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
  repeats), copied into this RFC. They fixed `io-model` and the provisional
  default shape. Target preparation and the per-bus table wait on
  t-fast-drive.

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
t-fast-drive). They decide item target-prep and s12's SATA rows; io-model
does not depend on them.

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
At 4M QD 8 the overlapped models ran below the synchronous loop on this
drive (about 1,000 against 1,182), another reading the write noise leaves
open; the default shape is 1M at depth 2.

Reading: on a USB stick, windd's commonest job, every model including today's
synchronous engine runs at the device's limit. On a fast device, overlap is
worth 3-5x over today's engine, separate threads lose to every single-thread
overlapped model, and the three overlapped models tie at copy block sizes.

## Definition of done

The container-built `windd.exe`, elevated on the bench host with default
operands:

- `disk:N` to null, `disk:N` to a rewritten file, and a file to an opted-in
  raw stick each pass compare.ps1 at the traced shape, and at default
  operands as `default-target` decides;
- a new file target passes as `target-prep` decides;
- `tools/certify.ps1` is green at the same sha.

Each mutation below must turn a named gate red:

| Mutation | Gate that fails |
|---|---|
| default depth 1 | compare.ps1 at default operands (per `default-target`) |
| writes issued in completion order | t_ring |
| write *k* issued before read *k* completes | t_ring (same-file oracle) |
| `close` returns with a record outstanding | t_completions, t_engine_depth |
| attach at open instead of in the executor | t_ioctl_call, device_write_e2e |
| foreign ioctl without the `hEvent` tag | t_port, t_ioctl_call |
| target preparation skipped | t_engine_presize, compare.ps1 extending cell |
| autotune table ignored | t_autotune, compare.ps1 per bus |
