+++
type       = "rfc"
id         = "0003"
title      = "RFC-0003 — Throughput: overlapped I/O pipeline, transfer size and depth"
state      = "ready"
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
body     = "Corey, 2026-11-17, picking target-prep.C. Neither setting EOF up front nor SetFileValidData is known to help on s0's data, and setting EOF alone may leave writes past valid data length synchronous. Until t-fast-drive measures them on a drive that can, a new file target is extended as today and compare.ps1 does not gate the extending cell; the trace names the preparation. On those figures a new fork picks between set-EOF and an opt-in SetFileValidData (never a default: a kill exposes stale data), and s19 implements it."

[[decision]]
id       = "D-default-target"
title    = "At default operands windd owes 95% of diskspd's best sequential cell on that device"
resolves = ["default-target"]
state    = "accepted"
body     = "Corey, 2026-11-17, picking default-target.A as the best-in-class design. The same-shape target (D-cost-target) passes a depth-1 engine, so it cannot tell whether the defaults use the pipeline; this one can. With no --transfer-size and no --queue-depth, windd's rate is held against the best median diskspd cell over transfer 64K..16M x depth 1..16 on the same device (for a copy, the slower side's best), at the same 0.95 and with the same inconclusive band. compare.ps1 runs that grid once per device; s14's provisional default (the first reachable through windd.exe) and s18's per-bus table must each earn it."

[[decision]]
id    = "D-settle"
title = "One settle point: finish never waits, and the executor calls it for every completion, inline or reaped"
state = "accepted"
body  = "Architecture round 2, 2026-11-18. Refines D-completions without reversing it: the blocking finish leaves, a non-waiting finish stays. Three things can happen only at the endpoint when a record completes: FaultEndpoint injects .midfail., .ioref. and .indexdefect. over the inner result (faults.nim), the Win32 arm maps a status with the role and spelling it holds, and GetOverlappedResult needs the handle. So finish(e, io): IoResult is legal after stDone or after the record is reaped, never waits, and is forwarded through decorators like every other method. reap returns records, not results (a Completion pair would duplicate Io's result); post(q, io) enqueues a record whose result its poster already set, under its own completion key, so GetOverlappedResult runs only for kernel packets. The executor's two arrival points, stDone at start and a reaped record, meet in one line: pipeline.done(io.rec, e.finish(io))."

[[decision]]
id    = "D-records"
title = "A record is made against its queue: newIo(e, q) attaches on first use, and the Win32 Completions owns the record table"
state = "accepted"
body  = "Architecture round 2, 2026-11-18. Replaces D-completions' separate attach method, whose 'before the first start' ordering nothing enforced. newIo(e, q) is called at copy start, after every probe, so D-port-lifetime's 'attach in the executor' holds: the first call on a handle associates it with q's port and sets the skip flags (idempotent for the same port, refused for another), and the Win32 arm registers the record's OVERLAPPED in q's table, which also keeps the record alive while the kernel holds it. reap demuxes, so the table belongs to the Win32 Completions, not to the portable executor. A record cannot exist without its queue, and a decorator still returns inner.newIo(q), RFC-0001's rule. A port is created only by the commands that copy; its creation failure is an open-class failure (exit 2, before any I/O), as an allocation failure is."

[[decision]]
id    = "D-drain"
title = "drain(q) ends a copy and close(q) ends the session; a normal ending drains through the pipeline, and the finally is only a backstop"
state = "accepted"
body  = "Architecture round 2, 2026-11-18. The port is session-scoped (D-port-lifetime), so the executor's finally cannot close it: a second copy and RFC-0004's verify pass reuse it. drain(q) reaps until q's outstanding count is 0 and never dequeues with nothing outstanding; close(q) runs once at the composition root, asserts nothing is outstanding, unregisters the waker and closes the port. On an error, a stop or the plan running out, the pipeline enters its draining state (cancel commands, no new issue) and the shell keeps feeding done until inFlight is 0, so every write completion reaches the pipeline and bytesOut, the confirmed tap and the traced errors stay exact. Only a Defect unwinding takes the backstop: the finally cancels every pending read record directly (it cannot ask the pipeline) and calls drain. An entry the table does not hold, seen while draining, is recorded and raised once outstanding reaches 0, so the safety rule survives the Defect."

[[decision]]
id    = "D-wake"
title = "reap returns on any wake; the stop is read from the StopSignal at the top of each turn; stop.nim registers an opaque waker"
state = "accepted"
body  = "Architecture round 2, 2026-11-18. Refines D-stop-wake's mechanism (still a posted packet, still under the Region lock). reap(q, into) takes no StopSignal: a second stop channel can disagree with the first, as under shielded(stop, quiet), where RFC-0004's verify runs on the same port. reap settles every entry of a dequeued batch before it returns their count; a wake packet is never outstanding, makes reap return 0 when the batch held nothing else, and a stale one (posted after an earlier copy's last reap) is harmless. The shell's only stop path is 'if stop.stopped: pipeline.stop()' at the top of each turn. stop.nim stays core (RFC-0008): it holds an opaque Waker (a nimcall proc and an env pointer) that the Win32 Completions registers at creation and unregisters at close, and wakeAll runs inside locked from the handler on every round of its cancel loop (a failed PostQueuedCompletionStatus is retried 50 ms later) and from TestStop.trigger, so a test stop wakes a real port. The StopSignal also says whether the stop is a console close (D-close-event)."

[[decision]]
id    = "D-depth-one"
title = "Per-side depth 1 is one read and one write in flight, as diskspd -o1 on each side; there is no serial shape"
state = "accepted"
body  = "Architecture round 2, 2026-11-18. Supersedes D-one-executor's sentence that Shape(1, 1) emits today's command sequence; the rest of D-one-executor (one executor, the step loop deleted) stands. D-cost-target owes 95% of the slower of diskspd reading at -o1 and writing at -o1, and a serial copy runs near 1/(1/r + 1/w): s0 measured 509 MB/s for the serial loop against 1,708 at depth 2, so a serial depth 1 would fail its own gate by construction. RFC-0005 needs read depth 1 (one command on failing media) and write depth 1 (the target is exactly the confirmed prefix), and this keeps both. Equivalence with today is asserted on outcomes, not on command order: t_pipeline holds every shape's error, bytesIn, bytesOut and target bytes to a pure serial reference model of RFC-0001's engine over the same plan and fault script."

[[decision]]
id    = "D-error-ending"
title = "A failure at window f still copies every window below f; error, bytesIn and bytesOut equal the serial model's under every completion order"
state = "accepted"
body  = "Architecture round 2, 2026-11-18. Cancelling every pending read on any ending would drop readable windows below an early failure, so bytesOut would depend on timing and fall short of what depth 1 writes. On a failure at window f, reads above f are cancelled, reads below f complete and their writes issue in plan order, and a write failure at j < f then supersedes, as it would serially. A stop still cancels every pending read. A read the engine cancelled carries a cancel-requested bit in the pipeline: ERROR_OPERATION_ABORTED on it is abandoned (not an error, not traced as one); on any other read it keeps today's meaning (a stop, or an ordinary error when there is none)."

[[decision]]
id    = "D-tune"
title = "tune runs before plan and fixes the transfer size and depths; shapeFor runs after it and fits the ring to the budget"
state = "accepted"
body  = "Architecture round 2, 2026-11-18. The transfer size is part of CopyPlan, so a function of the finished plan cannot choose it. tune(asked, src, dst): Tuned is pure and runs on the opened endpoints' facts before plan(): when the user gave neither --transfer-size nor --queue-depth it takes the default (s13) or the per-bus table (s18), keyed on the slower side's bus, and an unknown bus takes the default. shapeFor(plan, depths, budget) is pure and runs after: per-side depth is min(tuned, the endpoint's maxDepth), then reduced until the ring fits the budget. maxDepth is a fact of the opened endpoint beside maxTransfer: 1 for a pipe, the buffered fallback, a compressed or EFS file on either side (KB156932), and a POSIX synchronous endpoint. A depth the user asked for and the budget or maxDepth reduced is named in a stderr notice and in the trace, never silently: the cost target is owed at the depth the user picks."

[[decision]]
id    = "D-close-event"
title = "A console close cancels in-flight writes too; Ctrl+C and Ctrl+Break never do"
state = "accepted"
body  = "Architecture round 2, 2026-11-18. interrupt.nim gives a CTRL_CLOSE_EVENT 4.5 s (closeWaitMs) before the system ends the process, and in-flight writes can take longer on a slow device at a user-chosen shape (writeDepth windows: 128 MiB at 16 MiB x 8 is about 13 s on the measured 10 MB/s stick). The kernel cancels them at termination anyway, and then the flush, the unlock and the summary never run. So on a close the executor cancels pending writes as well as reads and drains; the bytes beyond bytesOut are then indeterminate, as after a failed write, and the summary says so. Ctrl+C and Ctrl+Break keep today's rule that writes are never cancelled."

[[task]]
id     = "s0"
title  = "Measurement spike: every io-model candidate (bench/iospike.nim) beside diskspd's three engines, bs 4K..16M x QD 1..16, copies and flashes, on the system NVMe and a USB 3 stick; record results in this RFC"
owner  = "corey"
state  = "done"
reason = "Corey, 2026-11-17: closed on the NVMe and USB figures (Measurements), which decided io-model; the fast-drive gap moves to t-fast-drive."
body   = "Stage-1 evidence, measured before the design is fixed, so a task rather than a build slice. bench/iospike.nim runs one sequential stream through each candidate (sync, threads, events, iocp, ioring), proven byte-exact by bench/build_iospike.nim; bench/spike.ps1 runs them beside diskspd (default, -x, -u) in four phases (A model, B profile, C target state, D copy and flash) and writes bench/results/spike-<stamp>.csv and .md. It fixed io-model; target preparation and the per-bus defaults it did not fix, and they are item target-prep and slice s18. Scope narrowed from NVMe, SATA SSD and USB by Corey's call: write and target-state figures on a fast non-system drive, and SATA, wait for hardware (task t-fast-drive)."

[[task]]
id    = "t-fast-drive"
title = "Rerun bench/spike.ps1 phases A-D on a fast non-system drive (SATA SSD, or NVMe in a UASP or Thunderbolt enclosure) and add its figures to Measurements"
owner = "corey"
state = "open"
body  = "s0 measured writes and file target states (extend, eof, vdl, rewrite) only on the system NVMe, where background I/O made them vary 2-4x; they rank nothing yet. Its figures decide item target-prep, fill s18's SATA rows, and give compare.ps1 its write and copy cells. A USB enclosure must be UASP (Device Manager: USB Attached SCSI), not BOT. Run: format NTFS, then bench/spike.ps1 -Disks N elevated."

[[slice]]
id    = "s1"
title = "Trace: the xfer line names each side's depth, the executor and the target preparation, and a closing line gives the transfer loop's elapsed time and byte counts, at today's values"
state = "pending"
gate  = "tests/e2e/t_golden_trace.nim"
body  = "First, because the protocol reads windd's shape and rate from the trace and today's xfer line is 'xfer size=N' only (trace.nim). Values now: rdepth=1 wdepth=1 exec=step prep=extend|rewrite|device|null; the closing line carries bytesIn, bytesOut and the loop's own nanoseconds (lock, dismount and the final flush outside it). Later slices change values, never the format. Gate: t_trace (rendering) and t_golden_trace (the contract grows the fields; the elapsed figure masked). Modules: trace.nim, cli.nim, devicewrite.nim."

[[slice]]
id    = "s2"
title = "bench/compare.ps1: same-shape and default-target verdicts (pass, fail, inconclusive) for windd.exe against diskspd, per the protocol in Design; the red baseline"
state = "pending"
gate  = "bench/compare_selftest.ps1"
body  = "Cut from spike.ps1's Invoke-DiskSpd; windd's rate and shape come from s1's trace, not a stopwatch. Runs the same-shape cell and the default-target grid (best median diskspd cell over transfer 64K..16M x depth 1..16, cached per device in bench/results with the diskspd version and date, refreshed by -Regrid). Prints windd --version and refuses a -dirty exe, so a verdict names its sha. The selftest feeds canned CSV: pass, fail, inconclusive by diskspd's spread and by windd's, a copy's min-of-two reference, and a best-of-grid default-target case. The first live run is recorded in Measurements as the red baseline: default-target on disk:0 to null, which today's depth-1 exe fails (the same-shape cells at depth 1 it already passes). compare_selftest joins host.yml's selftest list. Modules: bench/compare.ps1, bench/compare_selftest.ps1, .github/workflows/host.yml."

[[slice]]
id    = "s3"
title = "Completion-port bindings and owner: CreateIoCompletionPort, GetQueuedCompletionStatusEx, PostQueuedCompletionStatus, SetFileCompletionNotificationModes; an Owned port; win32port.nim"
state = "pending"
gate  = "tests/unit/t_port.nim"
body  = "OVERLAPPED_ENTRY with an sdkLayout assert; a port handle kind in win32own; win32port.nim creates a port, associates a handle and sets the skip flags (returning which mode took, with a forced-mode parameter for tests), reaps a batch, posts under a key. Bindings only. Gate, in the container (overlapped named pipes already run there, t_cancel_real): an inline success on an attached buffered file posts no packet in skip mode and one in always-dequeue mode; a named-pipe read forced pending posts exactly one; a call whose hEvent carries the low bit posts none; a message-mode pipe read returning ERROR_MORE_DATA (a warning status) is counted in both modes, pinning the rule in Design: the Windows completion port; a second association to another port is refused. Modules: win32.nim, win32types.nim, win32own.nim, win32port.nim (new; rules.list rows including raises)."

[[slice]]
id    = "s4"
title = "pipeline.nim: the sans-I/O state machine (records, joins, in-order write issue, tap commands, draining, stop and error latch) and the serial reference model"
state = "pending"
gate  = "tests/unit/t_pipeline.nim"
body  = "Pure, per Design: the pipeline. Declares Shape and Rec. Commands carry Pos[rSrc] and Pos[rDst], so RFC-0007's position rules hold on them. Short-read, short-write and target-shorter checks move into done. Needs a plan cursor: plan.nim exports first(p) and after(p, t), the schedule unchanged. A pure serial reference model of RFC-0001's engine (outcome and target bytes for a plan and a fault script) is the oracle. Gate: over enumerated and randomised completion orders, inline and deferred, a failure at window f and a stop at step j: writes issue in plan order, write k only after reads 0..k completed, in flight per side never exceeds the shape, merge reads count against the target's depth, filled and confirmed run in plan order, every shape's error, bytesIn, bytesOut and target bytes equal the serial model's, a cancel-requested ABORTED is abandoned, next() is non-empty or inFlight > 0 until the end, inFlight is 0 at the end; a same-file notrunc copy with the target behind the source matches a Mem oracle. Modules: pipeline.nim (new; pure rows: raises, tags, noSideEffect), plan.nim (cursor)."

[[slice]]
id    = "s5"
title = "The Completions contract, added beside the old methods: newIo(e, q), the non-waiting finish, reap, post, drain, close; Scripted and Deferred fakes; one conformance suite"
state = "pending"
gate  = "tests/unit/t_completions.nim"
body  = "Additive: Io.wake, poll and the waiting finish stay until s10, so the tree and the exe stay green. tests/support gains ScriptedCompletions (holds stPending records, releases them in a scripted order through post) and DeferredCompletions (issues a pending start only at the next reap, the ring-API rule of D-completions). t_completions is one conformance suite instantiated over each Completions arm (s6 adds the port): an inline start is never reaped; a scripted release reaps in that order; a batch is settled whole; a wake returns 0 and is never outstanding; drain returns only at outstanding 0 and never dequeues with none; finish forwards through a decorator. The contract freezes at s9, when an executor has run on it. Modules: endpoint.nim, tests/support/completions.nim (new), tests/support/manualendpoint.nim."

[[slice]]
id    = "s6"
title = "Win32 Completions, added beside the record events: the port behind the contract, the record table, per-handle skip mode, settle by severity"
state = "pending"
gate  = "tests/unit/t_overlapped.nim"
body  = "Per Design: the Windows completion port. newIo(e, q) attaches and registers; reap demuxes through the table, settles kernel packets through GetOverlappedResult(bWait=FALSE) and returns records; a non-pending FALSE return is stDone or stPending by the severity of ov.Internal and the handle's mode. Records keep their event until s10 (an attached handle still posts), so the step loop still runs. Gate: t_overlapped (inline; pending through a pipe; a forced always-dequeue handle never settles twice; drain) and t_completions instantiated over the port. Modules: win32io.nim, win32port.nim."

[[slice]]
id    = "s7"
title = "Foreign overlapped calls on an attached handle: one tagged helper in win32io; devquery and the open probe use it; an attached handle is its own type"
state = "pending"
gate  = "tests/unit/t_ioctl_call.nim"
body  = "devquery's ioctl and settle and win32file's open probe build their OVERLAPPED through the helper (hEvent low bit set, an owned event to wait on), and leave the record events. Attaching yields a distinct handle type that win32handle's settled (a file-object wait whose cancel is CancelIoEx(h, nil)) and the ntQuery calls do not accept, so 'no file-object wait after attach' is a type error, not a convention. Gate, in the container: t_ioctl_call gains an attached-port case (the ioctl completes and the next reap sees no packet); t_overlapped_handle gains SetEndOfFile and FlushFileBuffers on an attached file handle after a pending write (finalEof and conv=fsync); t_stop_wait stays green. Modules: win32io.nim, devquery.nim, win32file.nim."

[[slice]]
id    = "s8"
title = "The stop wake: an opaque Waker in stop.nim, wakeAll from the handler's cancel loop and TestStop.trigger, the close flag on StopSignal"
state = "pending"
gate  = "tests/unit/t_interrupt_handler.nim"
body  = "Per D-wake and D-close-event; independent of the executor. Gate: t_interrupt_handler (each round of a held press calls the waker under the lock; a CTRL_CLOSE_EVENT sets the close flag) and t_port (a thread blocked in reap on a real port wakes on a TestStop.trigger; a wake under shielded(stop, quiet) and a stale wake are discarded). Modules: stop.nim, interrupt.nim, tests/support/teststop.nim."

[[slice]]
id    = "s9"
title = "The executor switch at Shape(1, 1): engine.nim as a shell over pipeline and Completions; the port at cli's composition root; both copy call sites; faults through finish"
state = "pending"
gate  = "tests/unit/t_engine_slots.nim"
body  = "copy takes the queue and the shape; the step loop is deleted; the Observer becomes Taps (filled, confirmed). cli creates the port for copy commands only and closes it last; cli.nim and devicewrite.nim pass it. fHang posts through the queue; .midfail., .ioref. and .indexdefect. stay in FaultEndpoint.finish. t_compile_rules' engine anchors (posEdits, xferAnchor, endEdits) move to the shell and pipeline.nim, and the rules sweep's time bound is re-measured. Gate: the whole existing e2e suite and certify unchanged (the regression net), t_engine_slots and t_engine_aligned rewritten on the shell, a Defect leaves every record finished, and on the host device_write_e2e gains flush and set-end on an attached device handle with no stray packet. Modules: engine.nim, cli.nim, devicewrite.nim, faults.nim; tests/unit/t_compile_rules.nim."

[[slice]]
id    = "s10"
title = "Contract cleanup: Io.wake, setWake, poll, the waiting finish, the record events and stopwait's (Endpoint, Io) adapter leave"
state = "pending"
gate  = "tests/unit/t_faultmethods.nim"
body  = "After s9 nothing reaches them. t_manual_wait is deleted, and t_engine_slots' 'no usable wake' case with it; t_nobuf, t_faultmethods, t_cancel_real, t_overlapped and tests/support/golden_vectors.nim move to the contract. Gate: t_faultmethods on the contract alone, certify green, and a source check that poll, setWake and wake( are absent from src/windd. Modules: endpoint.nim, win32io.nim, stopwait.nim."

[[slice]]
id    = "s11"
title = "Depth N: the shell at any shape, one carved arena, Mem in deferred mode so the fuzz reorders"
state = "pending"
gate  = "tests/unit/t_engine_depth.nim"
body  = "alignedbuf carves every slot from one aligned allocation before the first transfer (t_engine_aligned's allocation sequence and the error-alloc-failure golden follow). memendpoint.nim gains a deferred mode that completes through DeferredCompletions in an order the fuzzer picks; without it t_engine_fuzz at depth is vacuous. Gate: two or more reads in flight before the first completes; reverse-order completion is byte-exact; a failure at window f writes every window below f; a fault drains every record; a Defect leaves every record finished; t_engine_slots and t_engine_fuzz at shapes (1,1), (2,2), (8,8), the fuzz's prefix property restated per Design: failure at depth. Modules: engine.nim, alignedbuf.nim, tests/support/memendpoint.nim."

[[slice]]
id    = "s12"
title = "maxDepth: the opened endpoint's depth limit beside maxTransfer"
state = "pending"
gate  = "tests/unit/t_open_plan.nim"
body  = "Per D-tune: 1 for a pipe, the buffered fallback and a compressed or EFS file on either side; unbounded otherwise. Gate: t_open_plan and t_nobuf over each case. Modules: openinfo.nim, win32file.nim, nullendpoint.nim."

[[slice]]
id    = "s13"
title = "shape.nim (tune and shapeFor, the 256 MiB budget, default transfer 1 MiB and depth 2) and the --queue-depth=N switch"
state = "pending"
gate  = "tests/unit/t_shape.nim"
body  = "Pure, per D-tune and Design: memory and shape. Gate: t_shape (tune's defaults and the user's choices; maxDepth clamps; the budget reduces depth before failing and reports the reduction; one slot that does not fit is the allocation failure it is today; a staged slot is two windows and a unit) and both t_operands (range, zero, beside --transfer-size). Modules: shape.nim (new, pure; rules.list rows), operands.nim, help.nim (and tests/golden/help.txt)."

[[slice]]
id    = "s14"
title = "Depth wiring: both call sites run tune before plan and shapeFor after, so windd.exe copies at depth 2 by default; the trace carries the values"
state = "pending"
gate  = "tests/e2e/t_copy_depth.nim"
body  = "The property becomes reachable through windd.exe with default operands here. Gate: t_copy_depth runs the golden vectors at --queue-depth 1, 2 and 8 and asserts the trace's depth fields, and asserts depth 2 at default operands (the container's red for 'default depth 1'); t_golden_trace's values; on the bench host compare.ps1 passes the same-shape cells at depth 2 and 8 and default-target on disk:0 to null. Modules: cli.nim, devicewrite.nim, trace.nim."

[[slice]]
id    = "s15"
title = "Endings at depth, reported: windows written beyond bytesOut, a reduced depth, drained errors"
state = "pending"
gate  = "tests/e2e/t_summary.nim"
body  = "Outcome gains the bytes written beyond bytesOut and a bounded list of drained errors; cli renders a notice beside the buffered notices (the three-line summary is unchanged) and traces each drained error; a depth the budget or maxDepth reduced is a notice. A notrunc file target that grew is cut to max(its old length, dstOff + bytesOut). Gate: t_summary with a fault at window k at depth 2 on a notrunc device-like target and on a growing notrunc file; t_summary_render. Modules: outcome.nim, summary.nim, cli.nim."

[[slice]]
id    = "s16"
title = "The bus fact on the opened endpoint (EndpointInfo), pure, with its trace field"
state = "pending"
gate  = "tests/unit/t_devicecap.nim"
body  = "Today bus type reaches only the inventory rows. A disk endpoint carries its bus; the open trace line names it. Lands after RFC-0008 s6c's BusType rename or adopts its name. Modules: openinfo.nim, win32device.nim, trace.nim."

[[slice]]
id    = "s17"
title = "The file endpoint's bus: join a file's volume to its disk"
state = "pending"
gate  = "tests/host/device_e2e.ps1"
body  = "Host-only: the container cannot see a disk. A file on a single-disk volume takes that disk's bus; a spanned, network or virtual volume is unknown and tune takes the default. Modules: win32file.nim, sysfacts.nim."

[[slice]]
id    = "s18"
title = "Per-bus defaults: autotune.nim's table (transfer size and depth by bus) behind tune, from s0's figures"
state = "pending"
gate  = "tests/unit/t_autotune.nim"
body  = "Pure table, consulted only when the user gave neither --transfer-size nor --queue-depth; a mixed pair takes the slower side's row, an unknown bus the default. The NVMe and USB rows come from s0; the SATA rows wait on t-fast-drive. Gate: t_autotune (rows, mixed pairs, unknown) and t_shape with a row that differs from the default, so 'table ignored' turns a container gate red; done when compare.ps1 at default operands passes per default-target on each measured bus class. Modules: autotune.nim (new, pure; rules.list rows), shape.nim."

[[slice]]
id    = "s19"
title = "File target preparation, per D-target-prep"
state = "pending"
gate  = "tests/unit/t_engine_presize.nim"
body  = "Blocked on t-fast-drive and the fork its figures settle (set-EOF or opt-in SetFileValidData). Whatever is chosen, the target's length after a fault, a stop and a Defect is finalEof's (the confirmed prefix), and the trace's prep field names it. Modules are fixed by the fork; likely win32file.nim, endpoint.nim, trace.nim."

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
ev    = ["docs/rfc/0003-throughput.md#L845-L846"]

[[claim]]
id    = "target-prep.c3"
of    = "target-prep.A"
text  = "Setting end of file first still leaves the region beyond valid data length to be zero-filled synchronously, per KB156932 as read for s0."
basis = "read"
ev    = ["docs/rfc/0003-throughput.md#L776-L780"]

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
ev    = ["docs/rfc/0003-throughput.md#L767-L769", "docs/rfc/0003-throughput.md#L815"]

[[claim]]
id    = "default-target.c3"
of    = "default-target.A"
text  = "On the NVMe copy, depth 2 ran at 1,708 MB/s against 509 for the synchronous loop and 348 for today's windd."
basis = "ran"
ev    = ["docs/rfc/0003-throughput.md#L839"]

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

# RFC-0003 — Throughput: overlapped I/O pipeline, transfer size and depth

**Depends on:** RFC-0001 (engine contract and E2E vectors) and RFC-0007 (the
typed positions and compile rules the pipeline's commands keep).

## Summary

RFC-0001's engine runs depth 1: the source idles while each buffer is
written and the target idles while each buffer is read. This RFC keeps
RFC-0001's schedule (`transfers(plan)`, the windows, the merges) and replaces
the executor: a pure pipeline decides what to issue, one thread issues it and
reaps completions from an I/O completion port (D-io-model), and a copy keeps
several reads and writes in flight. The Endpoint interface changes with it:
endpoints still issue and settle, but a completion queue, not a per-record
event, tells the executor what finished (D-completions, D-settle). There is
one executor; depth is its parameter (D-one-executor, D-depth-one).

## Load-bearing property

**`windd.exe` copying device to null, device to file, and file to an
opted-in raw device reaches at least 95% of diskspd's sequential throughput
at the transfer size and per-side queue depth its trace reports, and at its
default operands 95% of diskspd's best cell on that device (the protocol
below), and stays byte-exact against every RFC-0001 E2E vector.** Extending
file targets join the gate when `target-prep`'s follow-up fork is decided
(D-target-prep).

Done is an end-to-end run, not a passing suite: see Definition of done.

## Design

### The executor contract (D-completions, D-settle, D-records, D-drain, D-wake)

```nim
type
  Completions* = ref object of RootObj      # the port (Windows), fakes (tests)
method newIo*(e: Endpoint; q: Completions): Result[Io, WinddError] {.base.}
  ## at copy start, after every probe; the first call on a handle attaches it
method start*(e: Endpoint; io: Io; rq: Xfer): Started {.base.}
  ## stDone: complete now, call finish; stPending: q will return it from reap
method finish*(e: Endpoint; io: Io): IoResult {.base.}
  ## never waits; the one settle and decorate point, after stDone or a reap
method cancel*(e: Endpoint; io: Io) {.base.}
method reap*(q: Completions; into: var openArray[Io]): int {.base.}
  ## blocks until a record completes or a wake; settles the whole batch;
  ## 0 means woken with nothing (check the stop)
method post*(q: Completions; io: Io) {.base.}   # its result already set
method drain*(q: Completions) {.base.}          # per copy: reap to outstanding 0
method close*(q: Completions) {.base.}          # once, at the composition root
```

`Io.wake`, `setWake`, `poll` and the waiting `finish` leave the interface
(s10). `stDone` covers every completion the executor learns of at issue:
Mem and Null, an issue-time error, and a skip-on-success inline completion.
A pending start may reach the kernel as late as the next `reap`, which lets a
submission-ring backend (io_uring, IoRing) implement the same contract;
`DeferredCompletions` in tests/support is that backend's stand-in, so the
contract is exercised by two arms before it freezes (s9). `awaitOrStop` stays
for probes and ioctls, which are not pipeline I/O.

### The pipeline (pure, `pipeline.nim`)

The pipeline owns no I/O.

```nim
type
  Rec* = distinct int32                      # a record's dense id; the shell
                                             # keeps it on the Io (user_data)
  Shape* = object
    readDepth*, writeDepth*: int
  CmdKind* = enum
    cRead, cMergeRead, cCompose, cWrite, cCancel, cFilled, cConfirmed
  Cmd* = object
    kind*: CmdKind
    rec*: Rec
    t*: Transfer                             # Pos[rSrc] / Pos[rDst], RFC-0007
func initPipeline*(p: CopyPlan; s: Shape): Pipeline
func records*(s: Shape): int
func next*(x: var Pipeline): Opt[Cmd]
func done*(x: var Pipeline; rec: Rec; res: IoResult)
func stop*(x: var Pipeline; close: bool)
func inFlight*(x: Pipeline): int
func outcome*(x: Pipeline): Outcome
```

The short-read, short-write and target-shorter checks live in `done`, so the
first-error-in-plan-order rule has one home. Taps are commands carrying a
resolved view, so the shell runs them without knowing slots.

A slot moves free → reading → filled → writing → written → free, and on an
ending a reading slot may be cancelled (dropped). *reading* is a join: the
window read plus, on the first and last windows of a merged plan, the merge
reads of the target's kept sectors, then a compose. *filled* fires in source
order once a slot's read is complete and every earlier slot's has fired;
*confirmed* fires in plan order after the write; the slot is free after both
(D-taps). Progress and the Observer bind to *confirmed*.

**The shell** (`engine.nim`) owns: the carved arena (one aligned allocation,
`alignedbuf.carve`), the records and their failure exits, the stop check at
the top of each turn, the truncate, one arm per command kind, the single
feed line `pipeline.done(io.rec, e.finish(io))` for both arrival points, the
final set-end, and the backstop `finally`. Its length is whatever those take;
the decisions live in the pipeline.

**Invariants** (each a `t_pipeline` property):

- Target windows are pairwise disjoint and kept sectors occur only in the
  first and last windows, so a merge read conflicts with no other window's
  write: there is no cross-window barrier, only the join inside one slot.
- Writes are issued in plan order, and write *k* only after reads 0..*k*
  completed. That makes an admitted same-file `notrunc` copy with the target
  behind the source safe at any depth: write *k* lands below every source
  byte not yet completed.
- In flight per side never exceeds the shape; merge reads count against the
  target's depth.
- Liveness: until the end, `next` yields a command or `inFlight > 0`, so the
  shell never reaps with nothing outstanding.
- Every shape's error, `bytesIn`, `bytesOut` and target bytes equal the
  serial reference model's (D-depth-one, D-error-ending).
- Every issued record is reaped before `drain` returns.

### The Windows completion port (D-port-lifetime, D-records)

One port per process, created at the composition root (`cli`) for the copy
commands only, and closed after the last endpoint. The first `newIo` on a
handle associates it, sets `FILE_SKIP_COMPLETION_PORT_ON_SUCCESS |
FILE_SKIP_SET_EVENT_ON_HANDLE`, and records which mode took; the trace's
open line names the mode. A handle where the flags failed runs
always-dequeue: its inline successes are reaped, never settled at issue.
Attaching the same handle again is a no-op, which RFC-0004's verify pass and
a second `copy` on one endpoint rely on.

**Settle by severity.** A non-pending FALSE return is not always free of a
packet: the I/O manager queues a completion whose status is a warning
(`NT_WARNING`: `STATUS_BUFFER_OVERFLOW`, `STATUS_VERIFY_REQUIRED`,
`STATUS_MEDIA_CHANGED` and kin, the statuses removable media raise) and
suppresses one only for an error. So `start` decides stDone or stPending from
the severity in `ov.Internal` and the handle's mode, and a record is never
re-armed while a packet for it may be queued. s3's gate pins this with a
message-mode pipe read returning `ERROR_MORE_DATA` in both modes.

**Demux.** The Win32 Completions owns the record table: a dequeued entry with
the kernel key is looked up, an OVERLAPPED the table does not hold is a
Defect (raised after a drain reaches 0, D-drain), and the record is settled
through `GetOverlappedResult(bWait=FALSE)`, so a status reaches the error
vectors through the same mapping as today. A posted record (its own key) and
a wake (a third key) are never passed to `GetOverlappedResult`.

**Foreign calls.** Every overlapped call on an attached handle that is not
pipeline I/O (devquery's ioctls and settle, the open probe, the pin re-reads)
goes through one win32io helper that sets the low bit of `hEvent` and waits
on its own event, so it posts no packet. Attaching yields a distinct handle
type that `win32handle.settled` (a file-object wait whose cancel is
`CancelIoEx(h, nil)`, which would abort pipeline writes) does not accept. The
synchronous calls made afterwards (`FlushFileBuffers`, `SetEndOfFile`, the
final EOF) are proven on attached handles in the container (s7) and on a
device on the host (s9).

### Stop and drain (D-stop-wake, D-wake, D-drain, D-close-event)

The interrupt handler, on every round of its cancel loop and inside the
Region lock, calls the registered waker, which posts a wake packet to the
port; `reap` returns 0 on it, and the shell reads the stop from the
StopSignal at the top of its next turn. A wake is never outstanding and a
stale one is harmless.

Endings:

- **The plan ran out:** the pipeline issues nothing more and the shell feeds
  completions until `inFlight` is 0.
- **A failure at window *f*:** reads above *f* are cancelled, reads below *f*
  complete and their writes issue in order (D-error-ending).
- **A stop:** every pending read is cancelled (`CancelIoEx` per record);
  writes are not, except on a console close, which cancels them too
  (D-close-event). Filled but unwritten buffers are dropped.
- **A Defect unwinding:** the `finally` cancels every pending read record and
  calls `drain`.

In every case `drain` returns only when nothing is outstanding and never
dequeues with nothing outstanding, so a stream that completed everything
inline cannot hang there. Without a close, the stop latency is the in-flight
write bytes over the device's write rate: 2 MiB at the default shape, at most
`writeDepth` windows on a user-chosen shape.

### Failure at depth

- The error reported is the first in plan order. Later completions are
  drained; their errors are traced and listed (s15), not reported.
- `bytesIn` is the contiguous completed-read prefix up to the first failing
  window, and `bytesOut` the contiguous confirmed-write prefix (`bytesIn >=
  bytesOut`). Both equal the serial model's under any completion order.
- A resizable target is cut to `finalEof` of `bytesOut`, as today. A
  `notrunc` file target that grew is cut to max(its old length, `dstOff +
  bytesOut`), so no zero-filled gap a failed write left can survive.
- A device or `notrunc` target may hold up to `writeDepth - 1` written
  windows beyond `bytesOut`, and the failed window itself is indeterminate;
  never a hole below `bytesOut`. A notice says so when it happens (s15).
  RFC-0005, which needs "the target is exactly the confirmed prefix", runs
  at write depth 1.
- On a stop, filled but unwritten buffers are dropped, so `bytesIn >
  bytesOut` is expected.

### Memory and shape (D-tune)

`tune(asked, src, dst)` runs before `plan` and fixes the transfer size and
per-side depth; `shapeFor(plan, depths, budget)` runs after it. Both are
pure (`shape.nim`).

- **Per-side depth:** `min(tuned, the endpoint's maxDepth)`. A pipe, the
  buffered fallback, a compressed or EFS file on either side, and a POSIX
  synchronous endpoint have maxDepth 1.
- **Depth 1:** one read and one write in flight (D-depth-one).
- **Slots:** `readDepth + writeDepth + 1`, each one window, plus for a staged
  plan a stage of one window and one unit.
- **Budget:** depth is reduced until the ring fits 256 MiB (at a 16 MiB
  transfer, 16 slots, depth 7 and 8). A reduction of a depth the user asked
  for is a notice and a trace field. Only a single slot that does not fit is
  the allocation failure it is today (exit 2, before any I/O).
- **Allocation:** every slot is carved from one aligned allocation made
  before the first transfer.
- **Default:** transfer 1 MiB (today's default) and depth 2 per side, phase
  D's best copy cell, until s18's per-bus table replaces it; a mixed pair
  takes the slower side's row and an unknown bus the default.

### Operands, trace and progress (D-io-size)

`--queue-depth=N` sits beside `--transfer-size=N`; `bs` keeps its dd meaning.
The trace's xfer line names each side's depth, the executor and the target
preparation, and a closing line gives the transfer loop's elapsed time and
byte counts (s1, at today's values; later slices change values, never the
format). Progress ticks on *confirmed*, as today's meter ticks in the
Observer; it does not tick while every write is stalled, as today.

### The cost-target protocol (`bench/compare.ps1`)

- **Shapes:** windd runs at the shape its trace reports; diskspd runs at the
  same transfer size (`-b`) and depth (`-o`), `-s -Su -t1`.
- **Copy reference:** the slower of diskspd reading the source (`-w0`) and
  writing the target (`-w100`).
- **Default operands:** windd with no `--transfer-size` and no
  `--queue-depth` against diskspd's best median cell over transfer 64K..16M
  x depth 1..16 on the device (for a copy, the slower side's best). The grid
  is cached per device in `bench/results` with the diskspd version and date;
  `-Regrid` refreshes it.
- **Repeats and statistic:** at least 5 interleaved repeats of each, rotated;
  the statistic is the median.
- **Verdict:**
  - *pass* at or above 0.95;
  - *fail* below it;
  - *inconclusive* when diskspd's or windd's own spread in that cell (max
    over min, minus 1) exceeds 5%. An inconclusive cell is rerun; it never
    counts toward done.
- **windd's rate** is the transfer loop's own elapsed time, from the trace's
  closing line. Lock, dismount and the final flush are outside it, as
  diskspd has none.
- **Provenance:** compare.ps1 prints `windd --version` and refuses a
  `-dirty` exe, so every verdict names a sha.
- **Gated cells:**
  - `disk:N` to null;
  - `disk:N` to a file being rewritten, on a non-system disk;
  - a file to an opted-in raw USB or SD disk;
  - a new, extending file target, once D-target-prep's follow-up fork is
    decided.
- **Outside the gate:** writes to the system disk, `oflag=sync` (its
  reference would be `-Sh`), the buffered fallback, staged (unaligned
  skip/seek) plans and compressed or EFS files. These are traced, not
  gated.

s0's own prototype read 0.85 of diskspd at 1M QD 4 and 0.82-1.07 across
phase B on the system disk; the windd-spread rule makes such a run
inconclusive rather than a fail.

### Other RFCs

- **RFC-0001:** its line that RFC-0003 "waits with `waitAny` on their `wake`
  handles" is superseded by D-completions. Its fuzz property "the target is
  exactly the confirmed prefix" holds as stated for resizable targets and at
  write depth 1. Its rule that a decorator returns `inner.newIo()` becomes
  `inner.newIo(q)`.
- **RFC-0004:** chooses *filled* or *confirmed* for its hash (D-taps); the
  Observer it cites becomes the confirmed tap of `Taps`. Its verify pass
  reuses the attached handle (D-port-lifetime) and runs under a quiet shield
  without seeing a stop (D-wake).
- **RFC-0005:** runs the same executor at depth 1 per side (amended in
  0005). Continuing past a read error is its own pipeline policy, which 0005
  adds to `done`'s error latch without reshaping the pipeline.
- **RFC-0006:** a pipe cannot be attached and has no offsets, so it is a
  maxDepth-1, always-`stDone` endpoint on this executor. `conv=sparse` skips
  target preparation.
- **RFC-0007:** pipeline commands carry `Pos[rSrc]` and `Pos[rDst]`, and
  t_compile_rules' engine anchors move to the shell and pipeline.nim (s9).
- **RFC-0008:** `Completions` is a platform facade
  (`platform/completions`); the port stays in the Windows adapter, and the
  pipeline, the shell and stop.nim's opaque waker stay core. 0008's s2 wait
  facade (`Waitable`, `waitAny`) should be validated against this contract,
  not against the event executor this RFC retires, so 0003's s3-s10 land
  before 0008's s2. 0008 s6c's `BusType` rename precedes s16.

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

Everything below runs on one sha: the container-built `windd.exe`, elevated
on the bench host, with compare.ps1 naming that sha.

**Done now** (the hardware at hand: the system NVMe and a USB stick):

- `disk:0` to null passes compare.ps1 at the traced shape (depth 1, 2 and 8)
  and at default operands per `default-target`. This is the one cell
  available today where depth changes the figure.
- The USB stick: a file to the opted-in raw stick, and the stick to null,
  pass at the traced shape and at default operands. They pass at any depth
  (one command at a time), so they guard against regression only.
- `tools/certify.ps1`, `tests/host/device_e2e.ps1` and
  `tests/host/device_write_e2e.ps1` are green at the same sha.

**Done on t-fast-drive** (a fast non-system drive):

- `disk:N` to a rewritten file on that drive passes at the traced shape and
  at default operands.
- s18's SATA rows, and s19 per the fork its figures settle; a new file target
  then passes as that fork decides.

The RFC reaches `implemented` only when both lists are green.

Each mutation below must turn a named gate red:

| Mutation | Gate that fails |
|---|---|
| default depth 1 | t_copy_depth (trace at default operands); compare.ps1 default-target |
| writes issued in completion order | t_pipeline |
| write *k* issued before read *k* completes | t_pipeline (same-file oracle) |
| every pending read cancelled on a failure | t_pipeline (serial model), t_engine_depth |
| an ending drained by the backstop, not the pipeline | t_pipeline (bytesOut), t_engine_depth |
| `drain` returns with a record outstanding | t_completions, t_engine_depth |
| a warning-status FALSE return settled at issue | t_port, t_overlapped |
| `newIo` before the probes (attach at open) | t_ioctl_call (attached-port case), device_write_e2e |
| foreign ioctl without the `hEvent` tag | t_ioctl_call (attached-port case) |
| a file-object wait on an attached handle | compile error (s7's handle type) |
| the waker not called from `TestStop.trigger` | t_port, t_completions |
| a stop read from the wake packet, not the signal | t_port (quiet shield) |
| decorator faults bypassed on reaped records | t_faultmethods, t_errors |
| autotune table ignored | t_autotune, t_shape (a row unlike the default) |
| target preparation skipped (after t-fast-drive) | t_engine_presize, compare.ps1 extending cell |
