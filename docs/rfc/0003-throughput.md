+++
type       = "rfc"
id         = "0003"
title      = "RFC-0003 — Throughput: overlapped I/O pipeline, transfer size and depth"
state      = "in-progress"
profile    = "rfc-flow@6"
wiring     = "proven"
review     = "floor"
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
body  = "Architecture round 1, 2026-11-17. RFC-0001's Endpoint was shaped by per-record events (Io.wake, poll, a finish that blocks on one record); a port dequeues whichever record finished and never reports an inline success. Endpoint keeps issue (start, cancel); a record is made with its queue (newIo(e, q)), and a Completions object owns reap, post and close. start returning stDone means the result is in the record now: Mem, Null, an issue-time error and a skip-on-success inline completion are one case. Checked against three executors before it freezes: the Windows port (stPending then reap), a POSIX synchronous arm (always stDone, reap never reached), and a ring API such as io_uring or IoRing (start queues, reap submits and waits); the one rule that makes the third fit is that a pending start may be issued to the kernel as late as the next reap. Supersedes RFC-0001's line that RFC-0003 'waits with waitAny on their wake handles'. Amended in code review round 1, 2026-11-24 (text brought to the code): Endpoint has no attach method and no queue-less newIo(e). A pipeline record is made with its queue: newRecord(q) in endpoint.nim for Mem, Null and decorators, newWin32Io(q, mode) in win32io.nim for a handle on the port. The open's probe is no record: it is a foreign call (issueForeign and foreignResult on a ForeignCall in win32io.nim), never an Io."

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
body  = "Architecture round 1, 2026-11-17. GetQueuedCompletionStatusEx cannot wait on the stop event. Options weighed: a timed dequeue polling the flag (bounded latency, wake-ups while a device stalls), NtAssociateWaitCompletionPacket (binds the event to the port; native API), a posted packet. The posted packet is documented, has no latency and no polling, and the handler already takes stop.nim's Region lock to signal the event; the Completions object is created bound to its stop (newWin32Completions(stop); cli's runCopy makes it through seam.nim's newQueue(dst, stop)): it registers its port on the Region at creation, and close clears it under the same lock before the port is closed, so the handler never posts to a closed port. There is no arm or disarm call. The POSIX analogue is an eventfd the reap also waits on. Amended in code review round 1, 2026-11-24 (text brought to the code): the creation-time binding above replaces a separate registration step."

[[decision]]
id    = "D-io-size"
title = "Throughput tuning changes the transfer size and the depth, never bs; there is no bs=auto"
state = "accepted"
body  = "Architecture round 1, 2026-11-17. bs is dd's unit for count, skip and seek, resolved when operands are parsed, before any device is open; the I/O size is already its own operand (--transfer-size, default max(ibs, obs, 1 MiB)). Redefining bs by device would change what count=N means. Tuning keys on facts known after open and sets the queue depth whenever --queue-depth is absent, including when --transfer-size or bs= is given (shape.nim tune: the default depth, 8, clamped to each endpoint's maxDepth); tune does not yet choose a transfer size, which stays the operands' value clamped by plan. --queue-depth=N is public, beside --transfer-size: the cost target is owed at the depth the user picks, and RFC-0005 needs depth 1. Amended in code review round 1, 2026-11-24: text brought to the code (the earlier wording applied tuning only when neither operand was given)."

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
body     = "Corey, 2026-11-17, picking target-prep.C. Neither setting EOF up front nor SetFileValidData is known to help on s0's data, and setting EOF alone may leave writes past valid data length synchronous. Until t-fast-drive measures them on a drive that can, a new file target is extended as today and compare.ps1 does not gate the extending cell; the trace names the preparation. On those figures a new fork picks between set-EOF and an opt-in SetFileValidData (never a default: a kill exposes stale data), and s25 implements it."

[[decision]]
id       = "D-default-target"
title    = "At default operands windd owes 95% of diskspd's best sequential cell on that device"
resolves = ["default-target"]
state    = "accepted"
body     = "Corey, 2026-11-17, picking default-target.A as the best-in-class design. The same-shape target (D-cost-target) passes a depth-1 engine, so it cannot tell whether the defaults use the pipeline; this one can. At default operands (no --transfer-size, no bs= and no --queue-depth; the default depth also applies when only --transfer-size or bs= is given, which is not this cell), windd's rate is held against the best median diskspd cell over transfer 64K..16M x depth 1..16 on the same device (for a copy, the slower side's best), at the same 0.95 and with the same inconclusive band. compare.ps1 runs that grid once per device; s20's provisional default and, after t-fast-drive, s24's per-bus table must each earn it."

[[decision]]
id    = "D-settle"
title = "One settle point: finish never waits, and the executor calls it for every completion, inline or reaped"
state = "accepted"
body  = "Architecture round 2, 2026-11-18. Refines D-completions without reversing it: the blocking finish leaves, a non-waiting finish stays. Three things can happen only at the endpoint when a record completes: FaultEndpoint injects .midfail., .ioref. and .indexdefect. over the inner result (faults.nim), the Win32 arm maps a status with the role and spelling it holds, and GetOverlappedResult needs the handle. So finish(e, io): IoResult is legal after stDone or after the record is reaped, never waits, and is forwarded through decorators like every other method. reap returns records, not results (a Completion pair would duplicate Io's result); post(q, io) enqueues a record whose result its poster already set, under its own completion key, so GetOverlappedResult runs only for kernel packets. The executor's two arrival points, stDone at start and a reaped record, meet in one line: pipeline.done(io.rec, e.finish(io))."

[[decision]]
id    = "D-records"
title = "A record is made against its queue: newIo(e, q) attaches on first use, and the Win32 Completions owns the record table"
state = "accepted"
body  = "Architecture round 2, 2026-11-18. Replaces D-completions' separate attach method, whose 'before the first start' ordering nothing enforced. newIo(e, q) is called at copy start, after every probe, so D-port-lifetime's 'attach in the executor' holds: the first call on a handle associates it with q's port and sets the skip flags (idempotent for the same port, refused for another), and the Win32 arm registers the record's OVERLAPPED in q's table, which also keeps the record alive while the kernel holds it. reap demuxes, so the table belongs to the Win32 Completions, not to the portable executor. A record cannot exist without its queue, and a decorator still returns inner.newIo(q), RFC-0001's rule. A record is constructed with its queue in one expression: newRecord(q) (endpoint.nim) for Mem, Null and decorators, newWin32Io(q, mode) (win32io.nim) for an overlapped handle; there is no queue-less newIo(e) and no attach on Endpoint (code review round 1, 2026-11-24: text brought to the code). A port is created only by the commands that copy; its creation failure is an open-class failure (exit 2, before any I/O), as an allocation failure is."

[[decision]]
id    = "D-drain"
title = "drain(q) ends a copy and close(q) ends the session; a normal ending drains through the pipeline, and the finally is only a backstop"
state = "accepted"
body  = "Architecture round 2, 2026-11-18. The port is session-scoped (D-port-lifetime), so the executor's finally cannot close it: a second copy and RFC-0004's verify pass reuse it. drain(q) reaps until q's outstanding count is 0 and never dequeues with nothing outstanding; close(q) runs once at the composition root: it clears the waker under the Region lock, asserts nothing is outstanding and closes the port (the queue was created bound to its stop, so there is no separate arm or disarm; code review round 1, 2026-11-24: text brought to the code). On an error, a stop or the plan running out, the pipeline enters its draining state (cancel commands, no new issue) and the shell keeps feeding done until inFlight is 0, so every write completion reaches the pipeline and bytesOut, the confirmed tap and the traced errors stay exact. Only a Defect unwinding takes the backstop: the finally cancels every pending read record directly (it cannot ask the pipeline) and calls drain. An entry the table does not hold, seen while draining, is recorded and raised once outstanding reaches 0, so the safety rule survives the Defect."

[[decision]]
id    = "D-wake"
title = "reap returns on any wake; the stop is read from the StopSignal at the top of each turn; stop.nim registers an opaque waker"
state = "accepted"
body  = "Architecture round 2, 2026-11-18. Refines D-stop-wake's mechanism (still a posted packet, still under the Region lock). reap(q, into) takes no StopSignal: a second stop channel can disagree with the first, as under shielded(stop, quiet), where RFC-0004's verify runs on the same port. reap settles every entry of a dequeued batch before it returns their count; a wake packet is never outstanding, makes reap return 0 when the batch held nothing else, and a stale one (posted after an earlier copy's last reap) is harmless. The shell's only stop path is 'if stop.stopped: pipeline.stop()' at the top of each turn. stop.nim stays core (RFC-0008): it holds an opaque Waker (a nimcall proc and an env pointer) that the Win32 Completions registers at creation (it is made bound to its stop) and clears at close, and wakeAll runs inside locked from the handler on every round of its cancel loop (a failed PostQueuedCompletionStatus is retried 50 ms later) and from TestStop.trigger, so a test stop wakes a real port. The StopSignal also says whether the stop is a console close (D-close-event)."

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
title = "tune runs before plan and fixes the depths; fit runs after it and fits the ring to the budget"
state = "accepted"
body  = "Architecture round 2, 2026-11-18. The transfer size is part of CopyPlan, so a function of the finished plan cannot choose it. tune(ask, maxSrc, maxDst: Option[Depth]): Tuned is pure and runs on the opened endpoints' maxDepth before plan(): when --queue-depth is absent it takes the default (s20), later the per-bus table (s24), keyed on the slower side's bus, and an unknown bus takes the default; per-side depth is then min(tuned, the endpoint's maxDepth). fit(tuned, plan, budget) (shape.nim) is pure and runs after plan: it reduces the ring until it fits the budget. copyphase.nim's resolveShape runs tune, plan, fit in that order for both targets. maxDepth is a fact of the opened endpoint beside maxTransfer: 1 for a pipe, the buffered fallback, a compressed or EFS file on either side (KB156932), and a POSIX synchronous endpoint. A depth the user asked for and the budget or maxDepth reduced is named in a stderr notice and in the trace, never silently: the cost target is owed at the depth the user picks. Amended in code review round 1, 2026-11-24: text brought to the code (the names tune(ask, maxSrc, maxDst) and fit replace tune(asked, src, dst) and shapeFor, and the default depth applies whenever --queue-depth is absent)."

[[decision]]
id    = "D-close-event"
title = "A console close cancels in-flight writes too; Ctrl+C and Ctrl+Break never do"
state = "accepted"
body  = "Architecture round 2, 2026-11-18. interrupt.nim gives a CTRL_CLOSE_EVENT 4.5 s (closeWaitMs) before the system ends the process, and in-flight writes can take longer on a slow device at a user-chosen shape (writeDepth windows: 128 MiB at 16 MiB x 8 is about 13 s on the measured 10 MB/s stick). The kernel cancels them at termination anyway, and then the flush, the unlock and the summary never run. So on a close the executor cancels pending writes as well as reads and drains; the bytes beyond bytesOut are then indeterminate, as after a failed write, and the summary says so. Ctrl+C and Ctrl+Break keep today's rule that writes are never cancelled."

[[decision]]
id    = "D-io-states"
title = "reap releases a record and finish settles it; pend is the only way to say stPending; a record carries an opaque tag and retires at copy end"
state = "accepted"
body  = "Architecture round 3, 2026-11-18. Removes a contradiction between D-settle (finish settles) and D-wake and the Demux text (reap settles). An Io moves idle -> pending -> completed -> settled. reap only marks a record completed (kernel-released: the kernel no longer touches its OVERLAPPED or buffer) and decrements its queue's outstanding count, in one generic proc over the queue implementation's collect, which returns the records it released: reap checks each belongs to the queue and was pended, releases its count, marks it completed, then calls the implementation's audit (Win32Completions' stray-packet check). No queue implementation sets the state or the count itself, and markCompleted is gone. finish, which holds the handle, role and spelling, is the only writer of the result (GetOverlappedResult with bWait=FALSE, so today's mapping) and the only place a decorator overrides. A Defect backstop can therefore promise 'every record completed', never 'finished'. Outstanding is base-class state: proc pend(io): Started is the one way any layer returns stPending (a pending Started is made by nothing else), and it increments io's queue's count, so FaultEndpoint's .hang. (which pends without touching its inner endpoint) is counted; drain is a plain proc over reap, not a per-arm method; the shell asserts outstanding == pipeline.inFlight each turn. Io keeps its queue from newIo and carries an opaque tag: int32 the shell sets, so endpoint.nim never names a pipeline type. retire(io) removes a record from its queue's table at copy end, so a second copy and RFC-0004's verify on the same queue start from an empty table. During s6-s13 a record made by the legacy newIo(e) keeps today's waiting finish; one made by newIo(e, q) never waits; s14 removed the legacy constructor. Amended in code review round 1, 2026-11-24 (text brought to the code): a record is made with its queue (newRecord(q), newWin32Io(q, mode)), and the open's probe is a foreign call (issueForeign and foreignResult on a ForeignCall), never an Io."

[[decision]]
id    = "D-inline-status"
title = "A FALSE non-pending return is never predicted to post or not: an error with no IOSB is settled from GetLastError, a warning is settled and its OVERLAPPED tombstoned"
state = "accepted"
body  = "Architecture round 3, 2026-11-18. Supersedes round 2's 'decide from the severity in ov.Internal and the handle's mode'. A synchronously failed call never writes the IOSB, so Internal still holds the STATUS_PENDING the API stored (win32io.nim already notes this): that case is an error with no packet, coded from GetLastError as today, including ERROR_HANDLE_EOF at end of file (ok(0)). Internal holding a warning status (NT_WARNING: STATUS_BUFFER_OVERFLOW, STATUS_VERIFY_REQUIRED and kin) is settled at issue, and because whether skip-on-success posts for it is not documented, the record's OVERLAPPED is moved to a tombstone set in the table and the record gets a fresh one; a packet for a tombstone is discarded, never a Defect, and a tombstone is freed on its packet or at close. Predicting wrong in one direction hangs drain and in the other aliases a re-armed record; the tombstone costs one OVERLAPPED per rare event and removes both. s3 records what the kernel actually does in each mode as a characterization test."

[[decision]]
id    = "D-error-key"
title = "The reported error is the minimum (window, phase) key; bytesIn is the payload of whole joins below it; serial equivalence holds for failures, prefix consistency for stops"
state = "accepted"
body  = "Architecture round 3, 2026-11-18. Makes D-error-ending exact against engine.nim's serial order. The error key is (window, phase) with phases ordered head merge (including its short read, target shorter), tail merge (including its short read), source, short source read, write; the pipeline latches the minimum key seen, and a late failure with a lower key lowers the latch and cancels the windows between. bytesIn is the payload of the windows below the key whose whole join (source read and merge reads) succeeded, so a write failure at j counts j's read and a read failure at f does not count f, exactly as serially. A stop cancels every pending read; the ending is failed only if a key was latched from an operation completed before the stop, otherwise stopped. Equivalence with the serial model is three properties, not one: on a failure, the error, bytesIn and bytesOut are equal, and the target is equal on the confirmed prefix and outside every issued window (fully equal at write depth 1 or on a truncating copy; a notrunc file keeps its beyond-windows below its old length); on a stop, bytesOut is a confirmed prefix, the target equals the source on it, bytesIn >= bytesOut and no write issues after the stop; a console close is its own row (D-stop-kind). The windows written past bytesOut are bounded by slots - 1, not writeDepth - 1, since a slow write holds the confirmed prefix while later writes land; Outcome.beyond reports the exact count (writes issued minus confirmed) and nothing throttles it. At write depth 1 beyond is at most 1 (the failed window), which RFC-0005 relies on. Amended in s5, 2026-11-21: a short merge read keys as that merge read, so the order is head merge (with its short read) < tail merge (with its short read) < source < short source read < write; beyond is bounded by slots - 1 and reported exactly. Amended in s17, 2026-11-21: beyond (writes issued minus confirmed) counts the failed window, so it is bounded by slots; the windows that landed past bytesOut, the failed one aside, are bounded by slots - 1, as the depth fuzz confirmed; target equality after a failure holds fully only at write depth 1 or on a truncating copy."

[[decision]]
id    = "D-stop-kind"
title = "StopSignal carries a kind (none, interrupt, close) set before the flag; a close escalates an interrupt in progress; a write the engine cancelled is a stop, not a failure"
state = "accepted"
body  = "Architecture round 3, 2026-11-18. Completes D-close-event's mechanism. StopKind = skNone, skInterrupt, skClose lives in a pure leaf (stopkind.nim), since stop.nim imports win32; kind(s) is one atomic load, stored before flag.store(true) so the shell never reads stopped-but-not-close for a close. The pipeline's halt(x, why) is idempotent and only escalates. A CTRL_CLOSE_EVENT that arrives while a Ctrl+C is being handled no longer falls through to immediate termination: it sets the kind, wakes and waits closeWaitMs, since that sequence is the motivating case. The cancel-requested bit covers writes the engine cancelled on a close: their ERROR_OPERATION_ABORTED ends the copy stopped (exit 4) with bytesOut the confirmed prefix and a notice that bytes beyond it are indeterminate. The final flush still runs, and on a device target so does the unlock, and the handler's cancel loop does not reach them; a close is bounded by the system's close timeout (amended by Corey, 2026-11-24, after the wiring audit; cancelling a device flush part-way would trade that bound for an unflushed disk). Corrected in code review round 1, 2026-11-24: text brought to the code, the mechanism per path. Device target: devicewrite's cleanup runs the flush, the verify and the unlocks inside shielded, which holds the cancellable region closed. File or nul target: cli's copyToFile runs the flush after the copy, outside any cancellable region (only the pre-copy phase's blocking calls open one), so the handler's cancel never reaches it; there is no shield there. How long CancelIoEx takes on an in-flight USB bulk write is measured on the stick (s10) and recorded."

[[decision]]
id    = "D-waker"
title = "One waker slot in Region, whose env is the raw port handle value, posted at most once until reaped"
state = "accepted"
body  = "Architecture round 3, 2026-11-18. Refines D-wake. The handler runs on a system-created thread, so the env must not be a ref (no non-atomic ORC refcount from that thread): it is the port handle's value and the proc a win32port nimcall. D-port-lifetime gives one port, so Region holds one slot: setWaker asserts it empty, clearWaker runs under the lock before the port closes, and wake(region) runs inside locked. A posted-and-not-yet-reaped flag bounds the 50 ms re-posts to one packet in the queue. noStop() has no region and so no waker; the shell asserts a signal with a region whenever its queue is a real port."

[[decision]]
id    = "D-ring-floor"
title = "The budget reduces depth to (1, 1), then slots from 3 to 1; one source stage per in-flight source read"
state = "accepted"
body  = "Architecture round 3, 2026-11-18. At (1, 1) the ring is 3 windows, so a --transfer-size above about 85 MiB would exceed the 256 MiB budget with nothing left to reduce, and a 1 GiB transfer would allocate 3 GiB where today allocates 1. So Shape carries slots beside the depths: the budget reduces depth first, then slots 3 -> 2 -> 1, each reduction a notice and a trace field; a one-slot ring is serial by necessity, the only serial shape (amending D-depth-one's 'no serial shape' for this case), and it is today's memory. Only a single slot that does not fit is the allocation failure it is today. A staged plan (non-zero skew stages every window) needs one stage per in-flight source read, readDepth stages of one window and one unit, not one per slot; the budget counts them."

[[decision]]
id    = "D-protocol"
title = "A verdict is an interval test on interleaved repeats of one cell; the grid only nominates; both tools read the same extent"
state = "accepted"
body  = "Architecture round 3, 2026-11-18. Replaces round 1's 5%-spread band, which s0's own read spreads (0.25-0.36 on the system disk) make unreachable and which would call a 0.41 baseline inconclusive. With at least 5 interleaved, rotated repeats of windd and diskspd in one sitting: pass when windd's minimum over diskspd's maximum is at least 0.95; fail when windd's maximum over diskspd's minimum is below 0.95; otherwise inconclusive, rerun up to 3 times, after which the cell becomes a task for Corey. Each run lasts at least 10 s and at least 64 I/Os. Both tools read the same LBA extent from offset 0 (windd's count sized to diskspd's), since unmapped NVMe ranges read faster. For default-target, the cached grid (best median over transfer 64K..16M x depth 1..16) only nominates a cell; the verdict is that cell rerun interleaved with windd at defaults, so the maximum of many noisy medians never becomes the reference. On a device whose profile is flat within its own spread (the BOT stick) the grid stops after depth 1..4 at 1M. The bench host is quiesced first (Windows Search and Defender scans paused, on mains power) and compare.ps1 records that it was."

[[decision]]
id    = "D-provisional-default"
title = "The provisional default is taken from s2's measured disk:0 read grid, not from phase D's copy cell"
state = "accepted"
body  = "Architecture round 3, 2026-11-18. Phase B has no 1M QD 2 read row and diskspd reads 1M at 2,122 (QD 1), 5,001 (QD 4), 5,190 (QD 16) on disk:0, so 1 MiB x depth 2, from the copy cell on the system disk's unusable writes, very likely fails default-target where it is first judged. s2's baseline run records the full read grid on disk:0 and the stick; s20 sets the default to the smallest (transfer, depth) whose diskspd median is within 2% of the best, which is likely 1 MiB at depth 4 (4 MiB in flight per side; about 0.4 s of stop latency on the stick). The per-bus table later replaces it only where a measured bus disagrees. Amended in s20, 2026-11-21: s20 changes the depth only (its module list is shape.nim); the transfer default is unchanged (max(ibs, obs, 1 MiB), clamped by plan.nim to the endpoints' maxTransfer). On the bench NVMe the 1 MiB default is clamped to the adapter's 512 KiB, so the default runs at 512 KiB, and at 512 KiB the smallest depth within 2% of the grid's best (5,083.5 MB/s) is 8 (5,020.7, 98.8%; depth 4 is 84.1%). The default depth is therefore 8; 'likely 1 MiB at depth 4' assumed no clamp, and the rule over free (transfer, depth) pairs ranks cells s20 cannot set. compare.ps1 applies the rule at the transfer windd traced in its -Default probe. A depth the user did not ask for is clamped to an endpoint's maxDepth and reduced to the budget without a notice (D-tune names reductions of a depth the user asked for); ring cuts are noticed whether or not depth was asked."

[[decision]]
id    = "D-bus-scope"
title = "Per-bus defaults move behind t-fast-drive; Null and Mem carry no bus constraint; the Bus enum moves to a pure leaf now"
state = "accepted"
body  = "Architecture round 3, 2026-11-18. With the provisional default chosen from the NVMe read grid (D-provisional-default) and the BOT stick indifferent to depth, no cell on the hardware at hand fails with one constant and passes with a table, so the bus fact, the file-to-disk join and the table have no done-now consumer: they join target preparation in the t-fast-drive group, whose SATA rows are their first consumer. Null and Mem carry 'no constraint', distinct from unknown, and tune keys on the constrained side, so disk:N to null takes the disk's row. The bus enum moves out of inventory.nim (which imports openinfo) to a pure leaf in s22, and RFC-0008 s6c inherits that name rather than 0003 waiting on 0008."

[[task]]
id     = "s0"
title  = "Measurement spike: every io-model candidate (bench/iospike.nim) beside diskspd's three engines, bs 4K..16M x QD 1..16, copies and flashes, on the system NVMe and a USB 3 stick; record results in this RFC"
owner  = "corey"
state  = "done"
reason = "Corey, 2026-11-17: closed on the NVMe and USB figures (Measurements), which decided io-model; the fast-drive gap moves to t-fast-drive."
body   = "Stage-1 evidence, measured before the design is fixed, so a task rather than a build slice. bench/iospike.nim runs one sequential stream through each candidate (sync, threads, events, iocp, ioring), proven byte-exact by bench/build_iospike.nim; bench/spike.ps1 runs them beside diskspd (default, -x, -u) in four phases (A model, B profile, C target state, D copy and flash) and writes bench/results/spike-<stamp>.csv and .md. It fixed io-model; target preparation and the per-bus defaults it did not fix, and they are item target-prep and slice s24. Scope narrowed from NVMe, SATA SSD and USB by Corey's call: write and target-state figures on a fast non-system drive, and SATA, wait for hardware (task t-fast-drive)."

[[task]]
id    = "t-fast-drive"
title = "Rerun bench/spike.ps1 phases A-D on a fast non-system drive (SATA SSD, or NVMe in a UASP or Thunderbolt enclosure) and add its figures to Measurements"
owner = "corey"
state = "open"
body  = "s0 measured writes and file target states (extend, eof, vdl, rewrite) only on the system NVMe, where background I/O made them vary 2-4x; they rank nothing yet. Its figures decide item target-prep, fill s24's SATA rows, and give compare.ps1 its write and copy cells. A USB enclosure must be UASP (Device Manager: USB Attached SCSI), not BOT. Run: format NTFS, then bench/spike.ps1 -Disks N elevated."

[[task]]
id    = "t-s12-disk0-null"
title = "Decide s12's disk:0 to null depth-1 compare cell with a quiesced rerun"
owner = "corey"
state = "open"
body  = "The 2026-11-21 bench session (windd 0.0.0-749-g48696a2) left s12's disk:0-to-null same-shape cell inconclusive after 3 reruns per D-protocol: windd min / diskspd max 0.921, windd max / diskspd min 1.001 (medians 1,312.9 against 1,386.6 MB/s). Windows Search and Defender real-time protection were on. A quiesced rerun (Windows Search stopped, Defender real-time off) decides it. Rerun 2026-11-23 (session-20261123-123931, windd 0.0.0-760-g1b2e38e, with --queue-depth 1 explicit, since the default is 8 after s20): PASS, 0.971 and 1.019 (1,347.6 against 1,371.3 MB/s), with Windows Search and Defender real-time on again by then. Evidence for Corey to close."

[[task]]
id    = "t-s20-file-to-stick"
title = "Decide s20's file-to-stick default cell (inconclusive after 3 reruns)"
owner = "corey"
state = "open"
body  = "The 2026-11-23 bench session (windd 0.0.0-760-g1b2e38e) left compare.ps1 -Default file to disk:1 (the USB stick) inconclusive after 3 reruns per D-protocol: 0.915 and 1.021 (medians 9.3 against 9.7 MB/s). Windows Search was running. The same cell passed on 2026-11-21 (0.959 and 1.012). A rerun with the host quiet for the whole cell decides it. Rerun 2026-11-23 (session-20261123-165425, windd 0.0.0-763-gffcaf50, session.ps1 -Quiesce, quiet for every cell): PASS, 0.969 and 1.021. Evidence for Corey to close."

[[task]]
id    = "t-s19-depth2"
title = "Decide s19's disk:0 depth-2 cell (inconclusive after 3 reruns, previously FAIL)"
owner = "corey"
state = "open"
body  = "The 2026-11-21 session measured disk:0 to null at 512 KiB x 2 FAIL (0.862 and 0.946; 2,502.9 against 2,777.2 MB/s). The 2026-11-23 session (windd 0.0.0-760-g1b2e38e) measured it inconclusive after 3 reruns: 0.941 and 1.033 (2,663.6 against 2,717.2 MB/s, a median ratio of 0.980), with Windows Search and Defender real-time on. A rerun with the host quiet for the whole cell decides it; a FAIL there reopens the per-I/O cost question at shallow depth. Rerun 2026-11-23 (session-20261123-165425, windd 0.0.0-763-gffcaf50, session.ps1 -Quiesce, quiet for every cell): PASS, 0.975 and 1.065. Evidence for Corey to close."

[[slice]]
id    = "s1"
title = "Trace: every depth-era field declared now at today's values, a closing 'done' line with the loop's time and bytes, and exact-line asserts made field reads"
state = "done"
gate  = "tests/e2e/t_golden_trace.nim"
body  = "First, because the protocol reads windd's shape and rate from the trace and today's xfer line is 'xfer size=N' only (trace.nim). The xfer line gains rdepth, wdepth, asked (the user's depth or none), slots, exec=step and prep=extend|rewrite|device|null; the open line gains bus=unknown. A closing line, whose first word is not 'xfer' (the host scripts count Get-TraceLine 'xfer '), carries bytesIn, bytesOut, the loop's nanoseconds and each side's completion mode (none until s12). The closing line's ns is the copy loop's: cli and devicewrite time the copy call itself, so lock, dismount and the final flush stay outside it. Amended in code review round 1, 2026-11-24 (F11, decided by Corey 2026-11-24): the summary's elapsed time and rate cover the copy loop plus the final flush on both targets (Finished carries flushNs; elapsed is copy plus flush), and the trace's flush line gains ns=; the done line's ns stays the copy loop only, and compare.ps1 measures that. Later slices change values only. The exact-line asserts become field reads here, so s12, s19 and s20 do not redo them: t_copy_aligned, t_operands (unit and e2e), t_endpoints' event list, t_device_write_session's sequences, t_trace, trace_vectors' maskedKeys and t_golden_trace's pin of it; the 10 trace goldens are regenerated. Modules: trace.nim, cli.nim, devicewrite.nim."

[[slice]]
id    = "s2"
title = "compare.ps1: same-shape and default-target verdicts per D-protocol; the red baseline and the read grid recorded"
state = "done"
gate  = "tests/host/compare_selftest.ps1"
body  = "bench/Compare.psm1 holds the verdict logic (interval test, rerun cap, grid nomination, same extent, quiesce record, windd --version with -dirty refused); bench/compare.ps1 drives it; tests/host/compare_selftest.ps1 feeds canned rows: pass, fail, inconclusive by straddle, a rerun-capped cell, a copy's min-of-two reference, a nominated default-target cell. It lives in tests/host because host.yml enumerates that directory exactly; host.yml gains its marker and its step and job limits grow for a seventeenth script, as the file's own comment prescribes. The first live run, recorded in Measurements: the full read grid on disk:0 and the stick (it fixes s20's default), and the red baseline, default-target on disk:0 to null, which today's depth-1 exe fails at about 0.41. Modules: bench/Compare.psm1, bench/compare.ps1, tests/host/compare_selftest.ps1, .github/workflows/host.yml."

[[slice]]
id    = "s3"
title = "Completion-port bindings and owner, with a characterization of inline statuses in both modes"
state = "done"
gate  = "tests/unit/t_port.nim"
body  = "OVERLAPPED_ENTRY with an sdkLayout assert; a port handle kind in win32own; win32port.nim creates a port, associates a handle and sets the skip flags (returning which mode took, with a forced-mode parameter for tests), reaps a batch, posts under a key. Gate, in the container (overlapped named pipes already run there, t_cancel_real): an inline success on an attached buffered file posts no packet in skip mode and one in always-dequeue mode; a named-pipe read forced pending posts one; a call whose hEvent carries the low bit posts none; a second association to another port is refused; and, as characterization for D-inline-status, the packets posted for an inline ERROR_HANDLE_EOF and for a message-mode pipe read returning ERROR_MORE_DATA (a warning) in each mode are recorded, whatever they are. Modules: win32.nim, win32types.nim, win32own.nim, win32port.nim (new; rules.list rows including raises)."

[[slice]]
id    = "s4"
title = "The serial reference model and the plan cursor, proven equal to today's engine while it still exists"
state = "done"
gate  = "tests/unit/t_serial_model.nim"
body  = "plan.nim exports first(p) and after(p, t), the schedule unchanged. tests/support/serialmodel.nim computes, for a plan and a fault script, the outcome and target bytes RFC-0001's step loop produces. The gate is a differential against engine.copy over t_engine_fuzz's generators, so the oracle every later slice trusts is anchored to the code it replaces. Modules: plan.nim, tests/support/serialmodel.nim (tests only, no rules rows)."

[[slice]]
id    = "s5"
title = "pipeline.nim: the sans-I/O state machine; Outcome's depth fields; IoResult moves to a pure module"
state = "done"
gate  = "tests/unit/t_pipeline.nim"
body  = "Per Design: the pipeline, D-error-key, D-stop-kind and D-ring-floor's stages. IoResult, VoidResult and aborted(Cause) move to ioresult.nim, a pure module of their own (re-exported by endpoint.nim, and by stop.nim for aborted), so pipeline.nim stays pure and errors.nim stays free of vendor/results. Outcome gains beyond and later. Gate, over enumerated and randomised completion orders, inline and deferred: writes issue in plan order and write k only after the joins 0..k; in flight per side and merge reads within the shape; filled and confirmed in plan order; D-error-key's three properties against s4's model (failures, stops, close); a cancel-requested ABORTED on a read or a close-cancelled write is abandoned and the ending is stopped; liveness (next yields or inFlight > 0); inFlight 0 at the end; a same-file notrunc copy with the target behind the source matches a Mem oracle. Modules: pipeline.nim, shape.nim, stopkind.nim and ioresult.nim (new; plan.nim's row set: raises, tags, effect, poison, strict), outcome.nim, errors.nim, endpoint.nim, stop.nim; t_pipeline joins t_compile_rules' pureTests."

[[slice]]
id    = "s6"
title = "The Completions contract beside the old methods: newIo(e, q), pend, finish per record mode, reap, post, drain, retire, close; three fakes; one conformance suite"
state = "done"
gate  = "tests/unit/t_completions.nim"
body  = "Additive, per D-io-states: a record made by newIo(e) keeps the waiting finish until s14, one made by newIo(e, q) never waits. Io gains its queue, its tag and the completed state. tests/support/completions.nim holds InlineCompletions (reap is a Defect: for the Mem-only callers), ScriptedCompletions (releases pended records in a scripted order through post) and DeferredCompletions (issues a pended start only at the next reap, the ring-API rule). t_completions is one suite over every arm (s7 adds the port): an inline start is never reaped; a scripted release reaps in that order; a batch is settled whole; a wake returns 0 and is never outstanding; drain returns at outstanding 0 and never dequeues with none; a decorator-pended record is counted and drained after a Defect; finish forwards through a decorator; the table is empty after retire. Modules: endpoint.nim, tests/support/completions.nim (new), tests/support/manualendpoint.nim."

[[slice]]
id    = "s7"
title = "Win32 Completions beside the record events: the port behind the contract, the table and tombstones, the wake key"
state = "done"
gate  = "tests/unit/t_overlapped.nim"
body  = "Per Design: the Windows completion port and D-inline-status. newIo(e, q) attaches and registers; reap demuxes by key (kernel, posted record, wake), marks kernel records completed, discards tombstone packets; finish settles through GetOverlappedResult(bWait=FALSE). Records keep their event until s14, so the step loop still runs. Gate: t_overlapped (inline; pending through a pipe; a forced always-dequeue handle never settles twice; an EOF read inline and pending in both modes; a warning return tombstones; drain) and t_completions instantiated over the port. Modules: win32io.nim, win32port.nim."

[[slice]]
id    = "s8"
title = "Foreign overlapped calls through one tagged helper: devquery, the open probe and the pin re-reads"
state = "done"
gate  = "tests/unit/t_ioctl_call.nim"
body  = "devquery's ioctl and settle, win32file's open probe and devicewrite's pin re-reads build their OVERLAPPED through the helper (hEvent low bit set, an owned event to wait on) and leave the record events; the (WinFileHandle, ptr Overlapped) adapter's wake masks the tag bit. Gate, in the container: t_ioctl_call gains an attached-port case (the ioctl completes and the next reap sees no packet); t_overlapped_handle gains SetEndOfFile and FlushFileBuffers on an attached file handle after a pending write (finalEof and conv=fsync); t_stop_wait stays green. Modules: win32io.nim, devquery.nim, win32file.nim, devicewrite.nim."

[[slice]]
id    = "s9"
title = "DataHandle: an endpoint's data handle is its own type from open onward, so no file-object wait can take it"
state = "done"
gate  = "tests/unit/t_compile_rules.nim"
body  = "Mechanical but wide, so its own slice. OverlappedEndpoint.fh goes private behind a distinct DataHandle; settled, the ntQuery calls, queryHandleInfo and reclassify keep the raw WinFileHandle, which every caller holds before established. Post-attach users take DataHandle: win32file (setInfoEx, flushFileBuffers), devicewrite (handleOf, realFlush, realUpdate, DeviceOpener.handle), win32lock (the unlock on the lent handle), devquery's entry points. Gate: a rules.list row and a t_compile_rules mutant that passes a DataHandle to settled and must fail to compile. Modules: win32io.nim, win32handle.nim, win32file.nim, win32device.nim, devquery.nim, devicewrite.nim, win32lock.nim, rules.list."

[[slice]]
id    = "s10"
title = "Stop kind and waker: StopKind in a pure leaf, one waker slot in Region, a close escalating an interrupt"
state = "done"
gate  = "tests/unit/t_interrupt_handler.nim"
body  = "Per D-stop-kind and D-waker; needs s7's wake key. Gate: t_interrupt_handler (each round of a held press wakes once until reaped; the kind is stored before the flag; a close during a Ctrl+C escalates and waits closeWaitMs instead of terminating) and t_port (a thread blocked in reap on a real port wakes on TestStop.trigger; a wake under shielded(stop, quiet) and a stale wake are discarded). On the host, the CancelIoEx latency of an in-flight 16 MiB write on the stick is measured and recorded in Measurements. Modules: stopkind.nim (new, pure), stop.nim, interrupt.nim, win32port.nim; tests/support/teststop.nim."

[[slice]]
id    = "s11"
title = "The executor shell beside the step loop"
state = "done"
gate  = "tests/unit/t_engine_shell.nim"
body  = "A new copy entry in engine.nim drives pipeline.nim over a Completions (the arena, records per side, the stop check, one arm per command, the single feed line, the backstop), while the step loop still serves every caller. Gate: t_engine_shell over Inline, Scripted and Deferred fakes and Mem: byte-exact against s4's model at shapes (1,1,3) and (1,1,1); a Defect leaves every record completed; the filled tap fires in source order. Modules: engine.nim."

[[slice]]
id    = "s12"
title = "The switch: windd.exe runs the shell at (1, 1) on a session port; faults through finish; port failure and completion mode reported"
state = "done"
gate  = "tests/e2e/t_errors.nim"
body  = "cli creates the port for copy commands only (windd list creates none) and closes it last; cli and devicewrite pass it; AfterFlush gains the queue so RFC-0004's verify can run a second copy on it. fHang pends and posts; .midfail., .ioref. and .indexdefect. stay in FaultEndpoint.finish. A port-creation fault (as faultAlloc) gives tests/golden/error-port-failure.txt. The closing trace line's mode values and exec=pipeline change. Gate: t_errors (port failure), the e2e suite with goldens changed only in exec, mode and slots (D-ring-floor: 3 at (1, 1); amended in s12, 2026-11-21), t_device_write_session (a second copy dst-to-Null on the same queue and handle), host device_write_e2e (flush and set-end on an attached device handle, no stray packet); compare.ps1's same-shape depth-1 cells (disk:0 to null, both stick cells) and the ungated disk:0-to-file figure against s0's 348 MB/s, recorded in Measurements. Modules: cli.nim, devicewrite.nim, faults.nim."

[[slice]]
id    = "s13"
title = "The step loop deleted; its tests and the compile-rule anchors ported to the shell"
state = "done"
gate  = "tests/unit/t_engine_slots.nim"
body  = "t_engine_slots, t_engine_aligned (the allocation sequence is now the arena's), t_plan_engine (F26's 'a stop mid-transfer still writes it' becomes D-error-key's stop property), t_engine_fuzz, t_device_write_session and golden_vectors move to the shell; t_compile_rules' engine anchors (posEdits, xferAnchor, endEdits) move to the shell and pipeline.nim, and the rules sweep's time is re-measured. Modules: engine.nim, tests/unit/t_compile_rules.nim."

[[slice]]
id    = "s14"
title = "Contract cleanup: Io.wake, setWake, poll, the waiting finish, newIo(e), the record events and stopwait's (Endpoint, Io) adapter leave"
state = "done"
gate  = "tests/unit/t_faultmethods.nim"
body  = "Nothing reaches them after s13; deleting them is the gate, the compiler holds it. t_manual_wait is deleted, and t_engine_slots' 'no usable wake' case; t_nobuf, t_faultmethods, t_cancel_real, t_overlapped, t_overlapped_handle, t_issue_end, t_stop_wait (its setWake and newIo(e) uses) and golden_vectors move to the contract. awaitOrStop and the (WinFileHandle, ptr Overlapped) adapter stay for probes. Modules: endpoint.nim, win32io.nim, stopwait.nim, faults.nim."

[[slice]]
id    = "s15"
title = "maxDepth: a pure function of the opened endpoint's facts"
state = "done"
gate  = "tests/unit/t_open_plan.nim"
body  = "Per D-tune: 1 for the buffered fallback and a compressed or EFS file on either side, derived from OpenInfo (kind, buffered, attrs); unbounded otherwise; Null and Mem unbounded. Pipes are RFC-0006 s1's. Modules: openinfo.nim, nullendpoint.nim."

[[slice]]
id    = "s16"
title = "shape.nim (tune, fit, Shape with slots, the 256 MiB budget and its floor) and the --queue-depth=N switch"
state = "done"
gate  = "tests/unit/t_shape.nim"
body  = "Pure, per D-tune, D-ring-floor and Design: memory and shape; the default stays (1, 1) until s20. Gate: t_shape (tune keeps the user's choices and clamps to maxDepth with the reduction reported; fit reduces depth then slots 3 -> 2 -> 1 and reports each; a single slot that does not fit is the allocation failure; a staged plan counts readDepth stages) and both t_operands (range 1..64, zero refused, beside --transfer-size). allocRemedy and error-alloc-failure.txt name --queue-depth. Modules: shape.nim (new, pure; rows as plan.nim's; t_shape joins pureTests), operands.nim, help.nim, errors.nim."

[[slice]]
id    = "s17"
title = "Depth N in the shell: the carved arena, Mem in deferred mode so the fuzz reorders, close-cancelled writes"
state = "done"
gate  = "tests/unit/t_engine_depth.nim"
body  = "alignedbuf carves every slot and stage from one aligned allocation. memendpoint gains a deferred mode completing through DeferredCompletions in an order the fuzzer picks; without it t_engine_fuzz at depth is vacuous. Gate: two or more reads in flight before the first completes; reverse order byte-exact; a failure at window f writes every window below f; a close cancels writes and Ctrl+C does not; a notrunc file that grew is cut to max(old length, dstOff + bytesOut) by finalEof after the drain; a Defect leaves every record completed; t_engine_slots and t_engine_fuzz at (1,1), (2,2), (8,8) against s4's model. Modules: engine.nim, alignedbuf.nim, tests/support/memendpoint.nim."

[[slice]]
id    = "s18"
title = "Endings at depth, reported: windows beyond bytesOut, a reduced depth or ring, drained errors, a close"
state = "done"
gate  = "tests/e2e/t_summary.nim"
body  = "Before depth is reachable, so no ending at depth is ever silent. cli renders notices beside the buffered notices (the three-line summary unchanged) and a trace line per drained error. Gate: t_summary with a fault at window k at depth 2 on a device-like and a growing notrunc target; t_summary_render; t_errors' stderr goldens for every .midfail. vector. Modules: summary.nim, cli.nim, trace.nim."

[[slice]]
id    = "s19"
title = "Depth through windd.exe: both call sites run tune before plan and fit after, --queue-depth honoured, default still (1, 1)"
state = "done"
gate  = "tests/e2e/t_copy_depth.nim"
body  = "The earliest point depth above 1 runs through the real entry point, with the default flip kept apart (s20) so a shortfall here is localised to the executor. Gate: t_copy_depth runs the golden vectors at --queue-depth 1, 2 and 8 asserting the trace's fields, and a compressed file target asserting wdepth=1 and the notice; on the bench host compare.ps1's same-shape cells at depth 2 and 8 on disk:0 to null pass, recorded. Modules: cli.nim, devicewrite.nim."

[[slice]]
id    = "s20"
title = "The provisional default from s2's grid: windd.exe at default operands owes default-target on disk:0"
state = "done"
gate  = "tests/e2e/t_copy_depth.nim"
body  = "Per D-provisional-default. Gate: t_copy_depth asserts the trace's depth at default operands (the container's red for 'default depth 1'); compare.ps1's default-target on disk:0 to null and on both stick cells passes, recorded. Modules: shape.nim."

[[slice]]
id    = "s21"
title = "Every done-now mutation-table row measured red"
state = "done"
gate  = "tests/host/MutationVerdict_selftest.ps1"
body  = "As RFC-0002 s19: each row is a throwaway mut/<row> branch with one mutation; container rows run their named gate in a worktree at that sha; host rows dispatch mutation.yml. Each row records its slice, mutation and the run that measured it red. Rows whose gates belong to s22-s25 are measured in s25. Modules: none in src; the RFC's table."

[[slice]]
id    = "s22"
title = "t-fast-drive group: the bus fact on the opened endpoint, with Bus moved to a pure leaf"
state = "pending"
gate  = "tests/unit/t_trace.nim"
body  = "Per D-bus-scope; after t-fast-drive. The enum leaves inventory.nim for a pure leaf (bus.nim); a disk endpoint carries its bus, Null and Mem carry none, the open line's bus= gets its value. RFC-0008 s6c inherits the name. Gate: t_trace, t_golden_trace, t_devicecap. Modules: bus.nim (new, pure), openinfo.nim, inventory.nim, devdesc.nim, win32device.nim."

[[slice]]
id    = "s23"
title = "t-fast-drive group: a file endpoint's bus, joined from its volume to its disk"
state = "pending"
gate  = "tests/host/device_e2e.ps1"
body  = "A file on a single-disk volume takes that disk's bus; a spanned, network or virtual volume is unknown and tune takes the default. A pure join over extents is unit-tested in the container (t_volume_map); the real query is host-only. Modules: win32file.nim, win32place.nim."

[[slice]]
id    = "s24"
title = "t-fast-drive group: autotune.nim's per-bus table behind tune"
state = "pending"
gate  = "tests/unit/t_autotune.nim"
body  = "Pure table, consulted only when the user gave neither --transfer-size nor --queue-depth; keyed on the constrained side; an unknown bus takes the default. Rows from s2's grid (NVMe, USB) and t-fast-drive (SATA, and the enclosure). Gate: t_autotune (rows, mixed pairs, no-constraint sides, unknown) and t_shape with a row unlike the default; compare.ps1 at default operands passes per default-target on each measured bus class. Modules: autotune.nim (new, pure; t_autotune joins pureTests), shape.nim."

[[slice]]
id    = "s25"
title = "t-fast-drive group: file target preparation, per D-target-prep; the remaining mutation rows"
state = "pending"
gate  = "tests/unit/t_engine_presize.nim"
body  = "Waits on t-fast-drive's figures and the fork they settle (set-EOF or opt-in SetFileValidData). Whatever is chosen, the target's length after a fault, a stop and a Defect is finalEof's, and the trace's prep field names it. The mutation rows of s22-s25 are measured here, as in s21. Modules are fixed by the fork; likely win32file.nim, endpoint.nim, trace.nim."

[[slice]]
id    = "s26"
title = "A copy holds a system power request, so idle sleep does not stall it"
state = "done"
gate  = "tests/e2e/t_copy_awake.nim"
body  = "Corey, 2026-11-23, after the factorial bench (a copy stalled ~30 min when the laptop entered Modern Standby): the copy holds one power request (PowerCreateRequest with a simple reason string naming the source, PowerSetRequest SystemRequired and ExecutionRequired) from just before copy() to just after it, cleared and closed by its owner on every ending (a fault, a stop and a Defect included). Mains only by intent: Windows caps these requests at about 5 minutes on battery and user-initiated sleep (power button, lid) always wins; windd does not hold the display and does not warn. Failing to create or set the request never fails the copy; the trace's awake line records ok or the Win32 error. Gate: t_copy_awake (the trace line, through the real entry point) and a host check that powercfg /requests lists windd during a copy. Modules: win32types.nim (REASON_CONTEXT, layout asserts), win32.nim, win32own.nim (the request's owner), trace.nim, cli.nim (file and nul targets), devicewrite.nim (disk and volume targets)."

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
ev    = ["docs/rfc/0003-throughput.md#L992-L993"]

[[claim]]
id    = "target-prep.c3"
of    = "target-prep.A"
text  = "Setting end of file first still leaves the region beyond valid data length to be zero-filled synchronously, per KB156932 as read for s0."
basis = "read"
ev    = ["docs/rfc/0003-throughput.md#L923-L927"]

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
cost  = "compare.ps1 runs the grid once per device to find the best cell (minutes per device); s24's table must earn it per bus class."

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
ev    = ["docs/rfc/0003-throughput.md#L914-L916", "docs/rfc/0003-throughput.md#L962"]

[[claim]]
id    = "default-target.c3"
of    = "default-target.A"
text  = "On the NVMe copy, depth 2 ran at 1,708 MB/s against 509 for the synchronous loop and 348 for today's windd."
basis = "ran"
ev    = ["docs/rfc/0003-throughput.md#L986"]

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

[[audit]]
id = "wiring-1"
closes = "wiring"
verdict = "proven"
at = "1bed414f9a4ea05a136438a8767bca2153252a6d"
owner = "corey"
date = 2026-11-24
reason = "Wiring audit W1-W13 closed: W2-W13 fixed (80ff3da..1bed414), certify PASS at 1bed414 (98 test files, rules 288/288); W1 session-20261124-130121 at 1bed414 ran device_e2e, device_write_e2e (raw-device write at default depth 8 via the pipeline executor, byte-exact) and awake_e2e PASS, and every timed cell traced the probe's shape from windd.exe on both copy call sites (cli.copyToFile, devicewrite.steps); the two file-to-stick cells are inconclusive (no fail) and stay with t-s20-file-to-stick."

[[audit]]
id = "review-1"
closes = "review"
verdict = "pending"
at = "ad9ff08bb06abd15dfa8fabb6f3b4473861e92f5"
owner = "corey"
date = 2026-11-24
reason = "RFC-0003 code review opens: slices s1-s21 and s26 landed and wiring proven at 1bed414 (W1-W13); surface cbf1917..ad9ff08"
ledger = "0003-review"

[[audit]]
id = "review-2"
closes = "review"
verdict = "floor"
at = "97664f61c900404060616d6f1590aaf26f4e6132"
owner = "corey"
date = 2026-11-25
reason = "round 5 verify-only, 0 C/H/M; round-4 head certified at 4ac8c6b, R5-1 fixed and verified at fa6512c"
ledger = "0003-review"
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
event, tells the executor what finished (D-completions, D-settle,
D-io-states). There is one executor; depth is its parameter
(D-one-executor, D-depth-one).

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

### The executor contract (D-completions, D-settle, D-records, D-drain, D-wake, D-io-states)

`Completions` belongs to the Endpoint interface family in `endpoint.nim`
(`newIo` names it). RFC-0008's facade is only its constructor,
`platform/completions.newCompletions(stop)`.

```nim
type
  Completions* = ref object of RootObj   # the port (Windows), fakes (tests)
    outstanding: int                     # base state; only pend and reap move it
  IoState* = enum ioIdle, ioPending, ioCompleted, ioSettled
method newIo*(e: Endpoint; q: Completions): Result[Io, WinddError] {.base.}
  ## at copy start, after every probe; the first call on a handle attaches it;
  ## a record is made with its queue (newRecord(q), newWin32Io(q, mode))
method start*(e: Endpoint; io: Io; rq: Xfer): Started {.base.}
  ## stDone: complete now; stPending only through pend(io)
proc pend*(io: Io): Started              # the one way to say stPending
method finish*(e: Endpoint; io: Io): IoResult {.base.}
  ## never waits; from ioCompleted or stDone; the one writer of the result
method cancel*(e: Endpoint; io: Io) {.base.}
method collect*(q: Completions; into: var openArray[Io]): int {.base.}
  ## the implementation's part: blocks until a record completes or a wake and
  ## returns the records it released; 0 means woken with nothing
method audit*(q: Completions) {.base.}          # the implementation's own check
proc reap*(q: Completions; into: var openArray[Io]): int
  ## collect, then for each record released: release its count, mark it
  ## completed; then audit. 0 means woken with nothing (check the stop)
method post*(q: Completions; io: Io) {.base.}   # a pended record, result set
method retire*(q: Completions; io: Io) {.base.} # copy end: leaves the table
method close*(q: Completions) {.base.}          # once, at the composition root
proc drain*(q: Completions)                     # reap until outstanding is 0
func outstanding*(q: Completions): int
proc tagged*(io: Io; tag: int32): Io            # the shell's id, opaque here
func tag*(io: Io): int32
```

`Io.wake`, `setWake`, `poll`, the waiting `finish` and `newIo(e)` left the
interface (s14); the open's probe is a `ForeignCall` (win32io.nim), not an `Io`. `stDone` covers every completion the executor learns of at
issue: Mem and Null, an issue-time error, and a skip-on-success inline
completion. A pending start may reach the kernel as late as the next `reap`,
which lets a submission-ring backend (io_uring, IoRing) implement the same
contract; `DeferredCompletions` in tests/support is that backend's stand-in,
`InlineCompletions` serves the Mem-only callers, and the contract is
exercised by those arms and the port before it freezes (s12). `awaitOrStop`
stays for probes and ioctls, which are not pipeline I/O. `IoResult`,
`VoidResult` and `aborted(Cause)` live in `errors.nim`, so the pipeline
stays pure.

### The pipeline (pure, `pipeline.nim`)

The pipeline owns no I/O. It knows the shape and the window size, so it
names buffers as offsets into the carved arena and never leaks slots.

```nim
type
  Rec* = distinct int32                 # source records first, then target
  Span* = object                        # a view of the arena, by offset
    at*, len*: int
  CmdKind* = enum
    cRead, cMergeRead, cCompose, cWrite, cCancel, cFilled, cConfirmed
  Cmd* = object
    rec*: Rec
    buf*: Span                          # bytes issued, or the tap's payload
    case kind*: CmdKind
    of cRead: srcOff*: Pos[rSrc]
    of cMergeRead, cWrite, cFilled, cConfirmed: dstOff*: Pos[rDst]
    of cCompose:
      how*: Composition                 # the window's composition, by value
                                        # (plan.nim; built by composition(t))
      stage*: Span                      # the source read's bytes; empty when direct
    of cCancel: discard
func initPipeline*(p: CopyPlan; s: Shape): Pipeline
func records*(s: Shape): tuple[src, dst: int]
func side*(x: Pipeline; r: Rec): Role
func next*(x: var Pipeline; c: var Cmd): bool     # while pipe.next(c): ...
func done*(x: var Pipeline; r: Rec; res: IoResult)
func halt*(x: var Pipeline; why: range[skInterrupt .. skClose])  # escalates only
func inFlight*(x: Pipeline): int
func outcome*(x: Pipeline): Outcome               # only at the end, asserted
```

The short-read, short-write and target-shorter checks live in `done`, and
the error latch is D-error-key's minimum (window, phase), so the
first-error-in-plan-order rule has one home. Tap commands are always
emitted, so `t_pipeline` sees one command sequence whether or not a tap is
installed. `Outcome` gains `beyond` (windows possibly on the target past
`bytesOut`) and `later` (drained, unreported errors).

A slot moves free → reading → filled → writing → written → free, and on an
ending a reading slot may be cancelled. *reading* is a join: the window read
plus, on the first and last windows of a merged plan, the merge reads of the
target's kept sectors, then a compose. *filled* fires in source order once a
slot's join is complete and every earlier slot's has fired; *confirmed*
fires in plan order after the write; the slot is free after both (D-taps).
Progress and the Observer bind to *confirmed*: `Taps = object filled,
confirmed: Observer`, with `onConfirmed(o)` for today's two call sites.

**The shell** (`engine.nim`) owns the carved arena, one `seq[Io]` per side,
the stop check at the top of each turn (`halt(pipe, stop.kind)`), the
truncate, one arm per command kind, the single feed line
`pipe.done(Rec(io.tag), e.finish(io))` for both arrival points, the final
set-end, `retire` at the end, the backstop `finally`, and
`doAssert q.outstanding == pipe.inFlight` each turn. Decisions live in the
pipeline.

**Invariants** (each a `t_pipeline` property):

- Target windows are pairwise disjoint and kept sectors occur only in the
  first and last windows, so a merge read conflicts with no other window's
  write: there is no cross-window barrier, only the join inside one slot.
- Writes are issued in plan order, and write *k* only after the joins 0..*k*
  completed. That makes an admitted same-file `notrunc` copy with the target
  behind the source safe at any depth: write *k* lands below every source
  byte not yet completed.
- In flight per side never exceeds the shape; merge reads count against the
  target's depth.
- Liveness: until the end, `next` yields a command or `inFlight > 0`, so the
  shell never reaps with nothing outstanding.
- D-error-key's three properties against the serial model: failures (error,
  `bytesIn`, `bytesOut` equal; target equal on the confirmed prefix and
  outside every issued window; fully equal only at write depth 1 or on a
  truncating copy), stops (prefix consistency; no write after
  the stop), a close (writes cancelled, ending stopped).
- Every pended record is reaped before `drain` returns.

### The Windows completion port (D-port-lifetime, D-records, D-inline-status)

One port per process, created at the composition root (`cli`) for the copy
commands only, and closed after the last endpoint; a creation failure is
exit 2. The first `newIo` on a handle associates it, sets
`FILE_SKIP_COMPLETION_PORT_ON_SUCCESS | FILE_SKIP_SET_EVENT_ON_HANDLE`, and
records which mode took; the closing trace line names each side's mode.
A handle where the flags failed runs always-dequeue: its inline successes are
reaped, never settled at issue. Attaching the same handle again is a no-op.

**Inline returns.** TRUE is stDone in skip mode and a pend in always-dequeue
mode. FALSE with `ERROR_IO_PENDING` is a pend. Any other FALSE is never
predicted: with `Internal` still `STATUS_PENDING` (the IOSB was never
written) it is an error with no packet, coded from `GetLastError`, and
`ERROR_HANDLE_EOF` is `ok(0)`; with a warning status in `Internal` it is
settled at issue and the OVERLAPPED is tombstoned (D-inline-status). s3
records what the kernel does in each case.

**Demux.** The Win32 Completions owns the record table and the tombstones.
`reap` dispatches on the completion key: kernel packets are looked up (a
tombstone's is discarded; an OVERLAPPED the table never held is a Defect,
raised after a drain reaches 0) and returned by `collect`, which `reap` releases and marks completed; a posted record is
already settled; a wake is counted nowhere. `finish` then settles a kernel
record through `GetOverlappedResult(bWait=FALSE)`, so a status reaches the
error vectors through the same mapping as today.

**Foreign calls.** Every overlapped call on an attached handle that is not
pipeline I/O (devquery's ioctls and settle, the open probe, the pin re-reads)
goes through one win32io helper that sets the low bit of `hEvent` and waits
on its own event, so it posts no packet (s8). An endpoint's data handle is a
distinct `DataHandle` from open onward, which `win32handle.settled` (a
file-object wait whose cancel is `CancelIoEx(h, nil)`, which would abort
pipeline writes) does not accept (s9). The synchronous calls made afterwards
(`FlushFileBuffers`, `SetEndOfFile`, the final EOF) are proven on attached
handles in the container (s8) and on a device on the host (s12).

### Stop and drain (D-stop-wake, D-wake, D-waker, D-drain, D-stop-kind)

The interrupt handler stores the stop's kind, sets the flag, and on every
round of its cancel loop, inside the Region lock, calls the one registered
waker, which posts a wake unless one is already queued; `reap` returns 0 on
it, and the shell reads `stop.kind` at the top of its next turn. A close
arriving during a Ctrl+C escalates it.

Endings:

- **The plan ran out:** the pipeline issues nothing more and the shell feeds
  completions until `inFlight` is 0.
- **A failure:** D-error-key. Windows above the latched key are cancelled;
  those below complete and are written in order.
- **A stop (Ctrl+C, Ctrl+Break):** every pending read is cancelled
  (`CancelIoEx` per record); writes are not. Filled but unwritten buffers
  are dropped.
- **A close:** reads and writes are cancelled; a write the engine cancelled
  ends the copy stopped, and a notice says bytes beyond `bytesOut` are
  indeterminate. The flush still runs and the handler's cancel does not reach
  it, so the system's close timeout bounds it: on a device the flush and
  unlock run shielded, on a file the flush is outside any cancellable region
  (D-stop-kind).
- **A Defect unwinding:** the `finally` cancels every pending read record and
  calls `drain`. Like today's blocking finish it waits on a stalled write;
  if a dequeue itself fails with records outstanding, its assert raises a
  second Defect from the `finally`, which ends the process without freeing
  the arena.

In every case `drain` returns only when nothing is outstanding and never
dequeues with nothing outstanding. Without a close, the stop latency is the
in-flight write bytes over the device's write rate: 4 MiB at the likely
default shape, at most `writeDepth` windows on a user-chosen shape.

### Failure at depth (D-error-key)

- The error reported is the minimum (window, phase) key. Later completions
  are drained; their errors are traced and kept in `Outcome.later`, not
  reported.
- `bytesIn` is the payload of the windows below the key whose whole join
  succeeded; `bytesOut` the contiguous confirmed-write prefix (`bytesIn >=
  bytesOut`). Both equal the serial model's under any completion order.
- A resizable target is cut to `finalEof` of `bytesOut`, as today; for a
  `notrunc` file that grew that is max(its old length, `dstOff + bytesOut`),
  applied after the drain, so no zero-filled gap a failed write left can
  survive. A same-file copy never grows the file, so the cut never touches
  source bytes.
- A device or `notrunc` target may hold up to `slots - 1` written windows
  beyond `bytesOut` besides the failed one (so `beyond`, which counts the
  failed window, is at most `slots`; amended in s17) (`Outcome.beyond`): a slow write holds the confirmed
  prefix while later writes land, so the bound is the ring, not
  `writeDepth - 1`. `beyond` is the exact count, writes issued minus
  confirmed, and nothing throttles it. The failed window itself is
  indeterminate; never a hole below `bytesOut`. A notice says so (s18). At
  write depth 1 `beyond` is at most 1, the failed window, which RFC-0005,
  which needs "the target is exactly the confirmed prefix", relies on.
- Target equality with the serial model after a failure holds fully only at
  write depth 1 or on a truncating copy: a `notrunc` file keeps its
  beyond-windows below its old length, which the cut to `finalEof` does not
  remove.
- On a stop, filled but unwritten buffers are dropped, so `bytesIn >
  bytesOut` is expected.

### Memory and shape (D-tune, D-ring-floor, D-provisional-default)

```nim
type
  Depth* = range[1 .. 64]
  Shape* = object
    readDepth*, writeDepth*: Depth
    slots*: range[1 .. 129]              # readDepth + writeDepth + 1 unless reduced
  Tuned* = object
    transfer*: int
    want*: Shape                         # clamped to each side's maxDepth
    clamped*: Option[Shape]              # the user's ask, when clamped
  Fit* = object
    shape*: Shape
    cutFrom*: Option[Shape]              # set when the budget reduced it
func tune*(asked: Asked; src, dst: EndpointInfo): Tuned         # before plan
func fit*(p: CopyPlan; want: Shape; budget: int64): Result[Fit, int64]  # after
func arenaBytes*(p: CopyPlan; s: Shape): int64
```

As built through s21 (wiring audit, 2026-11-24): `tune(ask, maxSrc, maxDst:
Option[Depth])` (shape.nim) chooses depths only, and the transfer size still
comes from the operands and plan's clamp; `fit` returns a `Fit` whose `fits`
is false when one slot does not fit. The sketch above is the shape s24 gives
it, when the per-bus table supplies a transfer size: then `Tuned` feeds
`PlanRequest`'s transfer size at both call sites.

- **Per-side depth:** `min(tuned, the endpoint's maxDepth)`. The buffered
  fallback and a compressed or EFS file on either side have maxDepth 1
  (s15); a pipe is RFC-0006's.
- **Depth 1:** one read and one write in flight (D-depth-one).
- **Arena:** `slots` windows, plus for a staged plan `readDepth` stages of
  one window and one unit; one aligned allocation before the first transfer.
- **Budget:** 256 MiB. `fit` reduces depth to (1, 1), then slots 3 → 2 → 1;
  a one-slot ring is serial and today's memory. Each reduction is a notice
  and a trace field. Only a single slot that does not fit is the allocation
  failure it is today (exit 2, before any I/O); its remedy names
  `--queue-depth`.
- **Default:** depth 8, chosen in s20 from s2's measured disk:0 read grid
  at the transfer a default copy runs at there (512 KiB after the clamp); the
  default transfer is unchanged. An unasked default is clamped to maxDepth and
  reduced to the budget without a notice; the per-bus table (s24) replaces it only where a
  measured bus disagrees. Null and Mem carry no bus constraint, so tune keys
  on the other side.

### Operands, trace and progress (D-io-size)

`--queue-depth=N` (1..64) sits beside `--transfer-size=N`; `bs` keeps its dd
meaning. Every field is declared in s1 at today's values and later slices
change values only:

- the open line's `bus=`;
- the xfer line's `rdepth`, `wdepth`, `asked`, `slots`, `exec` and `prep`;
- a closing line with `bytesIn`, `bytesOut`, the loop's nanoseconds and each
  side's completion mode.

Progress ticks on *confirmed*, as today's meter ticks in the Observer; it
does not tick while every write is stalled, as today.

### The cost-target protocol (`bench/compare.ps1`, D-protocol)

- **Shapes:** windd runs at the shape its trace reports; diskspd runs at the
  same transfer size (`-b`) and depth (`-o`), `-s -Su -t1`, over the same
  LBA extent from offset 0.
- **Copy reference:** the slower of diskspd reading the source (`-w0`) and
  writing the target (`-w100`).
- **Default operands:** windd with no `--transfer-size` and no
  `--queue-depth`. A cached grid (transfer 64K..16M x depth 1..16, per
  device, with the diskspd version and date; `-Regrid` refreshes it) nominates
  diskspd's best cell, and that cell is rerun interleaved with windd for the
  verdict. A flat device (the BOT stick) stops at depth 1..4 at 1M.
- **Repeats:** at least 5 interleaved, rotated repeats in one sitting, each
  at least 10 s and 64 I/Os, on a quiesced host.
- **Verdict:**
  - *pass* when windd's minimum over diskspd's maximum is at least 0.95;
  - *fail* when windd's maximum over diskspd's minimum is below 0.95;
  - *inconclusive* otherwise, rerun up to 3 times, then a task for Corey. An
    inconclusive cell never counts toward done.
- **windd's rate** (the compared rate) is the copy loop's own time, the `done`
  line's `ns`. Lock, dismount and the final flush are outside it, as diskspd
  has none. The summary windd prints for the user is a different figure: its
  elapsed time is the copy loop plus the final flush (the `flush` line's `ns`),
  so its rate reads lower than the compared one by the flush's share.
- **Provenance:** compare.ps1 prints `windd --version` and refuses a
  `-dirty` exe, so every verdict names a sha.
- **Gated cells:**
  - `disk:N` to null;
  - `disk:N` to a file being rewritten, on a non-system disk;
  - a file to an opted-in raw USB or SD disk, and that disk to null;
  - a new, extending file target, once D-target-prep's follow-up fork is
    decided.
- **Outside the gate:** writes to the system disk, `oflag=sync` (its
  reference would be `-Sh`), the buffered fallback, staged (unaligned
  skip/seek) plans and compressed or EFS files. These are traced, not
  gated.

### Other RFCs

- **RFC-0001:** its line that RFC-0003 "waits with `waitAny` on their `wake`
  handles" is superseded by D-completions. Its fuzz property "the target is
  exactly the confirmed prefix" holds as stated for a truncating copy and at
  write depth 1 (a `notrunc` file keeps its beyond-windows). Its rule that a decorator returns `inner.newIo()` becomes
  `inner.newIo(q)`.
- **RFC-0004:** chooses *filled* or *confirmed* for its hash (D-taps); the
  Observer it cites becomes the confirmed tap of `Taps`. Its verify pass
  reaches the queue through `AfterFlush` (s12), reuses the attached handle
  and runs under a quiet shield without seeing a stop (D-wake). Its s1 and
  s4 need this RFC's pipeline, so it is blocked by 0003.
- **RFC-0005:** runs the same executor at depth 1 per side (D-depth-one).
  Its sector re-reads are a pipeline policy on `done`'s error latch, not an
  Endpoint `finish` that re-issues (`finish` never waits, D-settle).
- **RFC-0006:** an inherited standard handle is synchronous, so a pipe is a
  maxDepth-1, always-`stDone` endpoint. Its blocking read inside `start` is
  not reachable by the wake packet, so 0006 s1 must run it inside the
  cancellable region. `conv=sparse` skips target preparation.
- **RFC-0007:** pipeline commands carry `Pos[rSrc]` and `Pos[rDst]`, and
  t_compile_rules' engine anchors move to the shell and pipeline.nim (s13).
- **RFC-0008:** `Completions` is part of the Endpoint interface; its facade
  is the constructor only. The port stays in the Windows adapter; the
  pipeline, the shell, stopkind.nim and stop.nim's waker slot stay core.
  0008's s2 wait facade (`Waitable`, `waitAny`) and its Async I/O row should
  be revised against this contract, so 0003's s3-s14 land before 0008's s2.
  0008 s6c inherits s22's bus enum.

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
t-fast-drive). They decide item target-prep and s24's SATA rows; io-model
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

Bench session, 2026-11-21, i7-13800H, Windows 11 (26200), diskspd 2.3.0, two runs of `bench\session.ps1`: run 1 (bench/results/session-20261121-170053) at windd 0.0.0-748-g47084dd, run 2 (bench/results/session-20261121-193642) at 0.0.0-749-g48696a2. Windows Search and Defender real-time protection were on in both runs (recorded as warnings, not stopped). Run 1's s12 compare cells, s19 cells and s10 probe errored on two bench-script bugs fixed in 48696a2; run 2 redid them. The device's maximum transfer clamps windd's 1 MiB default: 512 KiB on the NVMe, 64 KiB on the BOT stick. Every "1M" cell below therefore ran at the clamped size, and diskspd ran at windd's traced shape (D-cost-target).

S2, the read grid on disk:0 (median MB/s, run 1; transfer x depth, with the share of the best cell in parentheses where it matters below):

| transfer | depth 1 | depth 2 | depth 4 | depth 8 | depth 16 |
|---|---|---|---|---|---|
| 64K | 496.2 | 906.0 | 1,549.8 | 2,546.1 | 4,010.0 |
| 128K | 710.6 | 1,319.6 | 2,253.0 | 3,573.1 | 4,863.9 |
| 256K | 999.2 | 1,884.3 | 3,224.6 | 4,722.4 | 4,988.3 (98.1%) |
| 512K | 1,445.0 | 2,675.2 | 4,275.9 | 5,020.7 (98.8%) | 5,077.8 |
| 1M | 2,149.7 | 3,878.5 | 4,991.6 (98.2%) | 5,057.7 | 5,063.6 |
| 2M | 2,810.0 | 4,734.7 | 5,053.7 | 5,074.2 | 5,068.3 |
| 4M | 3,405.7 | 5,006.4 | 5,049.9 | 5,083.5 (best) | 5,078.4 |
| 8M | 3,872.2 | 5,078.4 | 5,076.7 | 5,081.8 | 5,071.8 |
| 16M | 4,147.3 | 5,066.7 | 5,063.3 | 5,060.0 | 5,073.3 |

The best cell is 4M x 8 at 5,083.5 MB/s. s20's rule (the smallest cell within 2% of the best, by bytes in flight) picks 256K x 16 at 4,988.3 MB/s; 512K x 8 (98.8%) and 1M x 4 (98.2%) sit at the same 4 MiB in flight. The stick is flat: 20.3 MB/s at 1M for depth 1, 2 and 4.

Amended in s20, 2026-11-21: that pick ranks free (transfer, depth) pairs, and s20 sets the depth only. The default transfer on this NVMe is 512 KiB (the clamp), and the smallest depth within 2% of the best at 512 KiB is 8 (5,020.7 MB/s, 98.8%): depths 1, 2, 4, 8 and 16 are 28.4, 52.6, 84.1, 98.8 and 99.9% of the best. The default depth is 8.

S2, the red baseline (default-target, disk:0 to null, windd 0.0.0-748-g47084dd): windd's default shape is 512K x 1 (the NVMe adapter's maximum transfer is 512 KiB, so plan.nim clamps the 1 MiB default to it). windd's median is 1,285.6 MB/s against diskspd's nominated 4M x 8 cell at 5,300.1; the ratios are 0.235 (windd min over diskspd max) and 0.252 (windd max over diskspd min): FAIL, as predicted in kind. The RFC predicted about 0.41; the clamp to 512 KiB at depth 1 is why it is lower.

S12 cells (run 2, depth-one shape on the session port, windd 0.0.0-749-g48696a2):

- disk:0 to null, depth 1: inconclusive after 3 reruns (0.921 and 1.001; medians 1,312.9 against 1,386.6 MB/s). A task for Corey per D-protocol (t-s12-disk0-null).
- file to the stick: PASS (0.959 and 1.012; 9.7 against 9.7 MB/s).
- the stick to a file: PASS (0.964 and 0.971; 19.4 against 20.0 MB/s).
- disk:0 to a file (ungated): 841.0 MB/s median (835.5-848.5 over 5 runs) against s0's 348, 2.42x.
- host device_write_e2e (run 1): PASS.

S19 cells (`bench\compare.ps1 -Shape -Cell disk:0 -Transfer 1M -QueueDepth N`, disk:0 to null, run 2; the transfer clamps to 512 KiB): at depth 2, FAIL (0.862 and 0.946; 2,502.9 against 2,777.2 MB/s); at depth 8, PASS (1.013 and 1.046; 5,238.9 against 5,159.6 MB/s). At depths 1 and 2 windd spends about 20 us more per I/O than diskspd (512 KiB at 1,312.9 against 1,386.6 MB/s is 399 against 378 us at depth 1; at depth 2, 2,502.9 against 2,777.2 is 209 against 189 us per I/O), and at depth 8 the device is the limit. The s19 gate is red at depth 2 and is being fixed.

S10, CancelIoEx latency (bench\cancelprobe.exe, 16 MiB write to the stick, cancel at 200 ms, 7 repeats, run 2): the cancel never aborted the write. All 7 repeats completed all 16,777,216 bytes, with the completion reaped 1.41-1.64 s after the cancel (median 1.42 s), which is the rest of the write at the stick's roughly 10 MB/s. (The probe's summary line prints median_us=0 because it takes the median over aborted repeats only; the figures above are from the repeat lines.) Reading, not a decision: on this stick a close cannot shorten an in-flight write, so the time a close waits is bounded by the bytes in flight, writeDepth times the transfer. windd's stick transfer is clamped to 64 KiB, so at depth 16 that is 1 MiB, about 0.1 s, well inside closeWaitMs (4.5 s).

Bench session, 2026-11-23 (bench/results/session-20261123-123931), windd 0.0.0-760-g1b2e38e, AC power. The host was quiet at the start (Windows Search stopped, Defender real-time off), but Windows Search was running again from the second cell (15:06) and Defender real-time from the fourth (15:20); every cell's quiesce record names what was on. Verdicts per D-protocol:

- s20, default operands (depth 8): disk:0 to null PASS (0.991 and 1.000; 5,258.8 against 5,292.8 MB/s, quiet); the stick to null PASS (0.994 and 1.018; 20.1 against 19.9); the stick to a file PASS (0.985 and 1.036; 20.0 against 20.0); a file to the stick inconclusive after 3 reruns (0.915 and 1.021; 9.3 against 9.7), a task for Corey (t-s20-file-to-stick).
- disk:0 to null at the traced shape, the transfer clamped to 512 KiB: depth 1 PASS (0.971 and 1.019; 1,347.6 against 1,371.3), which is the rerun t-s12-disk0-null asked for; depth 2 inconclusive after 3 reruns (0.941 and 1.033; 2,663.6 against 2,717.2), up from 2026-11-21's FAIL (0.862 and 0.946), a task for Corey (t-s19-depth2); depth 8 PASS (0.996 and 1.014; 5,278.9 against 5,276.0).
- s26 host half (tests/host/awake_e2e.ps1, same build, AC): PASS. During a 40 GiB disk:0-to-null copy, `powercfg /requests` listed windd.exe under SYSTEM and EXECUTION with the reason "windd: copying \\.\PhysicalDrive0"; after exit it was gone, and the trace read `awake ok`.

Factorial, 2026-11-22/23 (bench/factorial.ps1; data and report in docs/perf/; windd 0.0.0-755-g5b1469c): disk:0 to null, 512 KiB x 8, power (AC, battery) x Defender real-time (on, off, ABBA) x affinity (CPU 0, floating) x tool, 8 runs planned per cell, randomized order. The analysis was redone on 2026-11-24 (code review round 1) and the report regenerated. Intervals are 95% percentile block-bootstrap intervals (4000 resamples) over sub-blocks, the unit the design randomises, with 2 sub-blocks per Defender state: each interval is 2 blocks against 2 and coarse, close to the range of the block-mean combinations, not a precise statement. 32 intervals are reported and the 95% intervals are unadjusted, so about 1.6 would exclude 0 by chance alone; the report's Bonferroni column equals the 95% interval here. 20 of the 64 Defender-off runs are excluded because the Defender state read back (DefenderSeen) was on, leaving 5 or 6 runs in each off cell. Windd minus diskspd, in MB/s: 3 of the 8 cells' intervals exclude 0. CPU 0, Defender on, AC: -8 ([-13, -2]). Floating, Defender off, AC: -7 ([-9, -1]). CPU 0, Defender on, battery: +79 ([16, 143]). CPU 0, Defender off, AC: -22 ([-70, 3]), including 0. The other 4 cells (floating, Defender on, on AC and on battery; CPU 0, Defender off, on battery; floating, Defender off, on battery) include 0, with differences of -6, +20, +16 and -3. On AC every difference is between -22 and -6 on rates of about 5,120 to 5,250. At this block count the factorial cannot show there is no shortfall: the battery intervals span tens to a hundred MB/s, and the AC ones are as narrow as they are because two blocks agree. Battery lowered both tools, by 110 to 449 MB/s across the 8 tool, affinity and Defender cells (every interval excludes 0), more when floating (windd 279 to 423; diskspd 283 to 449) than pinned (windd 110 to 205; diskspd 148 to 292). On AC, floating was faster than CPU 0 for both tools: windd +54 (Defender on) and +126 (off), diskspd +53 and +111, every interval excluding 0. On battery floating minus CPU 0 is negative in all four cells (windd -163 and -43, diskspd -104 and -24), with two intervals including 0. The first battery block entered Modern Standby mid-run (one copy stalled ~30 min), so the battery block was rerun with the system and display held awake; the battery figures are from the rerun. compare.ps1 ran diskspd at its default affinity, CPU 0, while windd floats, for every verdict recorded before 2026-11-24's review fixes; since code review round 1 (F19) it runs diskspd with -n, so both tools float. The factorial pairs the tools at the same affinity, so it does not measure that pairing; it does show floating faster than CPU 0 for both tools on AC by 53 to 126 MB/s, so a floating windd against a CPU 0 diskspd is not a neutral pairing there, and on battery the sign is the other way. The data does not say why affinity moves the figure. That stall is what s26 answers.

Bench session, 2026-11-23 (bench/results/session-20261123-165425), windd 0.0.0-763-gffcaf50, AC, `session.ps1 -Only s20,disk0 -Quiesce`: Windows Search stopped and Defender real-time off (preference and policy) for the whole session; every cell's quiesce record reads WSearch Stopped, Defender real-time False, AC True. All seven cells PASS:

- s20, default operands: disk:0 to null 0.990 and 1.001; the stick to null 0.988 and 1.018; a file to the stick 0.969 and 1.021 (t-s20-file-to-stick's rerun); the stick to a file 0.989 and 1.003.
- disk:0 to null at the traced shape, 512 KiB: depth 1 0.997 and 1.041; depth 2 0.975 and 1.065 (t-s19-depth2's rerun); depth 8 1.007 and 1.024.

Restoring the host after this ~2 h session left Defender real-time off: the policy value was removed and Set-MpPreference re-enabled the preference, but RealTimeProtectionEnabled stayed False through 60 s of retries and a gpupdate. A short aborted session the same day restored it at once. session.ps1 now says so and names the Windows Security toggle or a reboot.

Bench session, 2026-11-24 (bench/results/session-20261124-130121), windd 0.0.0-778-g1bed414 (certified at that sha, 98 test files), AC, `session.ps1 -Only s12,s19,s20,gate -Quiesce`, every cell quiesced (WSearch Stopped, Defender real-time False). Every timed windd run traced the probe's size, rdepth, wdepth and bytes (compare.ps1's run-shape check). SESSION: FAIL on 2 of 14 rows, both inconclusive and neither a fail:

- gate: device_e2e, device_write_e2e (the raw-device write at default depth 8 through the pipeline executor, read back byte-exact) and awake_e2e PASS.
- s20, default operands: disk:0 to null 0.993 and 1.001; the stick to null 0.989 and 1.016; the stick to a file 0.981 and 1.007; a file to the stick inconclusive after 3 reruns, 0.920 and 0.991 (medians 9.5 and 10.0 MB/s).
- s12 at the traced shape: disk:0 to null depth 1 0.990 and 1.041; the stick to a file 0.987 and 1.020; the stick to null 0.978 and 1.008; a file to the stick inconclusive after 3 reruns, 0.910 and 1.002 (medians 9.4 and 9.8 MB/s); disk:0 to a file 1384.8 MB/s median, ungated, 3.98x s0's 348.
- s19, disk:0 to null at 512 KiB: depth 2 0.992 and 1.063; depth 8 0.995 and 1.006.

The file-to-stick cell passed on 2026-11-23 (0.969 and 1.021) and is inconclusive here; it stays with t-s20-file-to-stick. Defender real-time again stayed off after the restore.

## Definition of done

Everything below runs on one sha: the container-built `windd.exe`, elevated
on the bench host, with compare.ps1 naming that sha and its verdicts per
D-protocol.

**Done now** (slices s1-s21; the system NVMe and a USB stick):

- `disk:0` to null passes compare.ps1 at the traced shape (depth 1, 2 and 8)
  and at default operands per `default-target`. This is the one cell
  available today where depth changes the figure; it exercises read depth
  only, since a null write completes inline.
- The USB stick: a file to the opted-in raw stick, and the stick to null,
  pass at the traced shape and at default operands. They pass at any depth
  (one command at a time), so they guard against regression only.
- `tools/certify.ps1`, `tests/host/device_e2e.ps1` and
  `tests/host/device_write_e2e.ps1` are green at the same sha.
- Every mutation row below whose gate is in s1-s19 is measured red (s21); "default depth 1" is measured red in s20 (container gate; its host half runs with the bench session).

**Done on t-fast-drive** (slices s22-s25; a fast non-system drive):

- `disk:N` to a rewritten file on that drive passes at the traced shape and
  at default operands; write depth, the join and in-order issue get their
  first performance verdict here.
- The per-bus table's rows pass default-target per bus class; target
  preparation passes as its fork decides; the remaining mutation rows are
  measured.

The RFC reaches `implemented` only when both lists are green.

Each mutation below must turn a named gate red. Its `file:line` citations are
at the mutant's sha and drift as the tests change (the wiring audit,
2026-11-24, found t_copy_depth :87/:89/:91, pipesim.nim:95, t_shape :82/:111
and t_engine_depth :423 moved); the test name beside each is the stable
reference. s21 measured every row whose
gate is in s1-s20 as RFC-0002 s19 did, in the container: a throwaway
`mut/0003-<row>` branch cut from main carrying the one mutation, the row's
named gate run from a `git worktree` at the mutant's sha (`dev.ps1 test
<file>`), then the worktree and branch deleted. The mutant shas below are of
those deleted local branches, recorded as RFC-0002 recorded run ids. No row
needed `mutation.yml`: every gate is a unit or e2e test file. A gate that stayed
green against its mutant is recorded as survived beside the one that went red.
"default depth 1" is measured in s20 (its container gate; the host half waits on the bench session) and
the three t-fast-drive rows in s25.

| Mutation | Gate that fails | Slice | Measured |
|---|---|---|---|
| default depth 1 | t_copy_depth (trace at default operands); compare.ps1 default-target | s20 | RED at e08ef0d: shape.nim `defaultDepth` is 1. t_copy_depth "the default depth" (all ten vectors): :85 rdepth == "8", :86 wdepth == "8", :88 slots == "17". The compare.ps1 half is the host cell, run with the bench session. |
| writes issued in completion order | t_pipeline | s5 | RED at d6cf71b: pipeline.nim step 5 writes any composed window, lowest first, not window `written`. t_pipeline: pipesim.nim:250 "writes out of plan order" (7 tests). |
| write *k* issued before join *k* completes | t_pipeline (same-file oracle) | s5 | RED at 2a7c533: pipeline.nim step 3 composes a window without the `joined` test. t_pipeline: pipesim.nim:233 "a compose before its join is whole"; "notrunc onto itself matches the Mem oracle" also fails (7 tests). |
| every pending read cancelled on a failure | t_pipeline (serial model), t_engine_depth | s5 | RED at 4b2d8e9: pipeline.nim `wantsCancel` cancels every pending read once `hasKey`. t_pipeline: t_pipeline.nim:108 "bytesIn 0, model 512" (5 tests); t_engine_depth: :423 over (1,1), (2,2), (8,8). |
| error latched first-seen, not minimum key | t_pipeline (serial model) | s5 | RED at f7f1772: pipeline.nim `fail` latches only when no key is held. t_pipeline: t_pipeline.nim:112 "error at opRead/src/1024, model opWrite/dst/512" (5 tests). |
| an ending drained by the backstop, not the pipeline | t_pipeline (bytesOut), t_engine_depth | s11 | RED at 1ffe4e8: pipeline.nim `done` drops a write that completes after the halt, so the ending's writes are never counted. t_pipeline: t_pipeline.nim:343 "(bytesOut, beyond) == (512, 0)" and four more tests; t_engine_depth: :216 "o.bytesOut > 0". |
| `drain` returns with a record outstanding | t_completions, t_engine_depth | s6 | RED at 9af6e29: endpoint.nim `drain` loops while `outstanding > 1`. t_completions: :195 and :221 "q.outstanding == 0". t_engine_depth first SURVIVED (its Defect test reaped two a time and ended on an even count); 7d2bbdc runs that case at reap batches 1, 2 and 3, and it is now RED at mutant 10abc1b (the same `outstanding > 1` loop): t_engine_depth.nim:264 "Completions(q).outstanding == 0" (was 1), at "from the filled tap, reaping 1 a time", "from the confirmed tap, reaping 1 a time" and "from the confirmed tap, reaping 3 a time". |
| `.hang.` pends without `pend` | t_completions (decorator-pended Defect case) | s6 | RED at d23b5f7: faults.nim `FaultEndpoint.start` returns `stPending` instead of `io.pend()`. t_completions: :188 "q.outstanding == 1" (decorator-pended Defect case) and :218 (over the port). |
| a warning-status inline return not tombstoned | t_overlapped | s7 | RED at 9d24e42: win32io.nim `settleRefused` skips the tombstone for a status of warning severity. t_overlapped: :363 "q.tombstones == 1", :365 (the OVERLAPPED was not replaced) and a stale-packet Defect. |
| foreign ioctl without the `hEvent` tag | t_ioctl_call (attached-port case) | s8 | RED at ec531d9: win32io.nim `foreignCall` stores the event untagged. t_ioctl_call: :103 "packets == 0" (the attached port saw a packet) and :122 (tag bit). |
| a file-object wait on a data handle | t_compile_rules (s9's mutant) | s9 | RED at 87dad11 (no new mutation: the mutant lives in t_compile_rules, `block dataHandle`, cfDataHandle lines 4-6 refused with "has no type", with the aliased control compiling): `dev.ps1 test tests/unit/t_compile_rules.nim` passed in 121.6 s, "every mutant is rejected for the expected reason" among its checks. |
| the waker not called from `TestStop.trigger` | t_port | s10 | RED at 82d38db: tests/support/teststop.nim `trigger` no longer calls `wake` under the region lock. t_port: :254 and :269 "finish(q, r)" (the blocked reap never returns). |
| a stop read from the wake packet, not the signal | t_port (quiet shield) | s10 | RED at f48a23b: stop.nim `kind` reports a stop once a reap has seen a wake packet (win32io.nim sets a global on `keyWake`). t_port: :272 "quiet.kind == skNone" (quiet shield) and :286 (stale wake). |
| a close during Ctrl+C terminates | t_interrupt_handler | s10 | RED at 94469a8: interrupt.nim `handleCtrl` returns false for any press while one is handled. t_interrupt_handler: :412-414 (the close must wait closeWaitMs, return true and leave kind skClose). |
| a close does not cancel writes, or Ctrl+C does | t_pipeline, t_engine_depth | s5 | Both halves. RED at 08b2276 (a write is never cancelled): t_pipeline :325-326 and pipesim.nim:308 "a write left pending after the close"; t_engine_depth :199 "r.dst.cancels > 0". RED at 7a119c0 (a write is cancelled on any halt): t_pipeline :336 and pipesim.nim:266 "a write cancelled without a close"; t_engine_depth :213 "r.dst.cancels == 0". |
| a close-cancelled write reported as a failure | t_pipeline, t_summary | s5 | RED at 8d69e8e: pipeline.nim `done` no longer abandons an ABORTED write, so after a close it is counted in `later`. t_pipeline: :334 (later.len), :403 and pipesim.nim:95 "later holds 1 of 0 failures". t_summary SURVIVED: a console close is not reachable at e2e (s18), so only the pure gate holds it. |
| decorator faults bypassed on reaped records | t_faultmethods, t_errors | s14 | RED at 42c40f6 after a gate fix. At 87dad11 the mutant (faults.nim `FaultEndpoint.finish` returns the inner result for an `ioCompleted` record) SURVIVED t_faultmethods and t_errors: no case finished a reaped record through the decorator, and t_errors' file targets complete inline. 963f2b8 added the case to t_faultmethods; it fails at the mutant: t_faultmethods.nim:147 "r.isErr". t_errors still survives; t_faultmethods holds the row. |
| maxDepth ignored | t_copy_depth (compressed target, wdepth=1) | s19 | RED at b43b0c2: cli.nim `copyToFile` tunes with no endpoint maxDepth. t_copy_depth: :87 wdepth == 1, :89 slots == 10, :91 the reduction notice. |
| a budget or clamp reduction made silently | t_shape, t_summary | s16 | Two variants. RED at 98cbf59 (shape.nim `cutNotices` renders nothing): t_summary :200 "a ring cut by the budget is noticed on a file copy"; t_shape SURVIVED (it checks `Reduction`s, not `cutNotices`). RED at 133d115 (`fit` does not record the ring cut): t_shape :82, :94 and :111 "f.cuts.len"; t_summary SURVIVED (its budget vector is a depth cut). |
| `retire` skipped at copy end | t_completions, t_device_write_session (second copy) | s6 | RED at 57c5735: engine.nim `retireAll` retires nothing. t_device_write_session: :699 "a second copy ... runs on the same queue from an empty table" (table=0). t_completions SURVIVED: it does not run the engine. |
| autotune table ignored (t-fast-drive) | t_autotune, t_shape (a row unlike the default) | s24 | measured in s25 |
| table keyed on the faster side (t-fast-drive) | t_autotune | s24 | measured in s25 |
| target preparation skipped (t-fast-drive) | t_engine_presize, compare.ps1 extending cell | s25 | measured in s25 |
