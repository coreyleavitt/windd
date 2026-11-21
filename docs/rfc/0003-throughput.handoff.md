# RFC-0003 throughput — handoff

- **Stage:** 3 implementing (/tdd grind under /loop); state `in-progress`
- **Resume:** `/tdd docs/rfc/0003-throughput.md s16`; s2 needs its live bench run (elevated, stick attached)

## State

- Decided by Corey: cost-target (A), io-model (B, completion port),
  target-prep (C, measure first), default-target (A, 95% of diskspd's best
  cell at default operands).
- Round 1 decisions: D-completions, D-one-executor, D-port-lifetime,
  D-stop-wake, D-io-size, D-taps.
- Round 2 decisions: D-settle, D-records, D-drain, D-wake, D-depth-one,
  D-error-ending, D-tune, D-close-event.
- Round 3 decisions: D-io-states, D-inline-status, D-error-key, D-stop-kind,
  D-waker, D-ring-floor, D-protocol, D-provisional-default, D-bus-scope.
- Slices: s1, s3-s15 done (gated; s14 at be03c75, s15 landed unpushed; s12's host device_write_e2e and compare cells pending the bench session; s10's host cancel-latency measurement pending the bench session); s2 code landed (2bcdd3f), live run pending; s16-s25 remaining.
  - s1-s21 are "done now": the system NVMe and the USB stick.
  - s22-s25 are the t-fast-drive group: the bus fact, the file bus join, the
    per-bus table and target preparation.
- Tasks: s0 (spike) done; t-fast-drive open, waiting on a non-system drive.

## Forks

None open.

## Round 3 (2026-11-18, five lenses on Fable)

Applied:

- **Settle ownership (D-io-states):** reap only releases a record and
  finish is the one writer of the result.
  - pend is the only way to return stPending, and it counts the record; drain
    is a plain proc over reap.
  - The tag on Io is opaque, so endpoint.nim never names a pipeline type.
  - retire runs at copy end. During the transition a record's mode decides
    whether finish waits.
- **Inline FALSE returns (D-inline-status):** settled from GetLastError when
  the IOSB was never written, which includes EOF. A warning status is
  settled and its OVERLAPPED tombstoned, never predicted. This supersedes
  round 2's severity prediction; s3 characterizes what the kernel does.
- **Error key (D-error-key):** the reported error is the minimum (window,
  phase). bytesIn is the payload of whole joins below it. Serial equivalence
  holds for failures and prefix consistency for stops, with a close as its
  own row. This fixes round 2's overclaimed invariant.
- **Stop kind (D-stop-kind):** a kind enum in a pure leaf. A close
  escalates a Ctrl+C in progress, and a close-cancelled write ends the copy
  as a stop with a notice.
- **Waker (D-waker):** one slot in Region, with the raw port handle as its
  env. One wake is queued at a time.
- **Ring floor (D-ring-floor):** the budget reduces depth, then slots from 3
  to 1. Only a budget-forced one-slot ring is serial. A staged plan needs
  readDepth stages.
- **Protocol (D-protocol):**
  - The verdict is an interval test on interleaved repeats.
  - The grid only nominates a cell, which is rerun for the verdict.
  - Both tools read the same extent; runs last at least 10 s on a quiesced
    host.
  - Reruns are capped, then the cell becomes a task.
- **Provisional default (D-provisional-default):** taken from s2's measured
  disk:0 read grid. s0 suggests 1 MiB at depth 2 fails default-target, and
  depth 4 is likely.
- **Bus scope (D-bus-scope):** the per-bus work moves behind t-fast-drive.
  Null carries no bus constraint, and the bus enum moves to a pure leaf so
  RFC-0008 s6c inherits it.
- **Interfaces:**
  - Cmd is a case object carrying arena Spans.
  - records returns a (src, dst) pair and side() names a record's side.
  - next is `next(x, c: var Cmd): bool` and halt is `halt(x, why)`.
  - Shape gains slots, with Tuned and Fit beside it.
  - IoResult moves to errors.nim, and Outcome gains beyond and later.
  - Completions sits in the Endpoint family, and its facade is the
    constructor only.
- **Re-slice (s1-s25):**
  - s1 declares every trace field and converts the exact-line asserts to
    field reads.
  - s2's selftest moves to tests/host.
  - The serial model is proven against today's engine (s4).
  - Tagged calls and DataHandle are split (s8, s9).
  - The executor work runs shell (s11), switch (s12), delete (s13), cleanup
    (s14).
  - Endings are reported (s18) before depth is reachable (s19), and the
    default flips separately (s20).
  - A mutation slice measures the rows (s21).
- **Definition of done:** "done now" is s1-s21 and "done on t-fast-drive" is
  s22-s25. The mutation table gained 12 rows and lost the unkillable
  attach-at-open row.
- **Other RFCs:**
  - RFC-0004 and RFC-0005 now list 0003 in blocked_by.
  - RFC-0005's rescue re-read is a pipeline policy, not a waiting finish.
  - RFC-0006's pipe note is in 0003's Other RFCs.

Noted for RFC-0008's own review, not edited there: its s2 wait facade and
Async I/O row should be revised against D-completions and D-io-states; 0003's
s3-s14 land before 0008's s2; 0008 s6c inherits s22's bus enum. RFC-0006 s1
must run its blocking pipe read inside the cancellable region.

## Grind method

- One slice at a time: a sonnet agent in the live checkout, which commits on main and does not push. Fable only for research or very hard slices.
- After each commit the control loop runs `dev.ps1 test tests` and then `dev.ps1 rules` (the full sweep, as tools/certify.ps1 does) from a worktree at that sha, then pushes. The sweep was skipped for s6-s10 and a win32io raises-removed failure slipped in (fixed at 415dec7: the Win32Completions overrides carry their own `raises: []`). Then it runs `quipu warm --push`.
- Host measurements (s2's grid and red baseline, s10's cancel latency, s12/s19/s20's compare cells) need an elevated shell (UAC) and the USB stick, on a quiet host with no container build running; they are batched into a bench session with Corey present. s2 stays pending until its live run is recorded.

## Facts for later slices

- s1: trace lines are `xfer size= rdepth= wdepth= asked= slots= exec= prep=`, open lines carry `bus=`, and the closing line is `done bytesIn= bytesOut= ns= srcmode= dstmode=` (written after copy returns, before flush). `prepFor` is in trace.nim; `ns` is a masked key. Tests read fields, not whole lines.
- s2: `bench\compare.ps1 -Regrid -Cell disk:0`, `-Regrid -Cell disk:N -Flat` (stick), `-Default -Cell disk:0` (needs the grid cached), `-Shape -Cell disk:0 -Transfer 1M [-QueueDepth N]`; exit 0 pass, 1 fail, 2 task. `Select-DefaultShape` orders by bytes in flight, then transfer.
- s3: win32port.nim has newPort, associate(port, h, key, want) -> CompletionMode, reap, post. The kernel refuses re-association even to the same port (error 87), so s7's record table owns the already-attached check. A message-mode pipe read into a short buffer returns FALSE with ERROR_IO_PENDING, a warning already in Internal, and posts a packet in both modes: the ordinary pend path. No FALSE-with-warning inline return was found, so D-inline-status's tombstone branch is a safeguard that may be unreachable. Inline EOF posts no packet and leaves Internal at STATUS_PENDING, as the RFC says.
- s5: pipeline.nim (Rec, Span, Cmd, initPipeline, next, done, halt, inFlight, outcome, arenaBytes), shape.nim (Depth, Shape), stopkind.nim (StopKind), ioresult.nim (IoResult, VoidResult, aborted). D-error-key amended: a short merge read keys as that merge read; beyond is bounded by slots - 1 and reported exactly (no throttle); full target equality only at write depth 1 or on a truncating copy. The exe-root strict job skips modules windd.nim does not reach and names them. cRead/cWrite exist in both Cap and CmdKind: qualify in untyped contexts.
- s11 trap: the shell checks the stop after reap and before feeding the batch, or a read the handler aborted in the same batch is latched as a failure.
- s6: endpoint.nim has Completions (outstanding private; pend and reap move it), IoState, newIo(e, q), pend, reap, post, retire, close, drain, outstanding, tagged/tag, queue(io), plus enroll(q, io) (hook at newIo time; s7's table and already-attached check use it), attach(io, q), markCompleted(q, io). The base newIo(e, q) makes a plain Io, so OverlappedEndpoint must override it in s7 (a plain Io on a Win32 endpoint breaks the Win32Io cast). Fakes in tests/support/completions.nim: Inline, Scripted (script(ios), post, batchMax), Deferred (issues held records at the next reap); each has wake(q), tableSize, closed. faults.nim's hang record pends through pend and cancel posts it.
- s7: Win32Completions lives in win32io.nim (its records are Win32Io; win32port.nim is unchanged). API: newWin32Completions, forceMode (test seam), portHandle, tableSize, tombstones, closed, wake(q), and the keys keyKernel/keyPosted/keyWake. A record that has no OVERLAPPED (a decorator's plain Io) is keyed by its own address, and post carries that key, so post works for any record. The already-attached check lives on OverlappedEndpoint (attached queue and mode), not in a set of handle values in the queue: the OS reuses handle values, so a second copy opening a new file could inherit a stale entry and skip the association. Win32Io.ov is now a heap box (OvBox) so a tombstone can take the old one. settleRefused(role, spelling, io, code, internal) is the D-inline-status decision, called by start and by tests with a supplied return. A FALSE return with anything but STATUS_PENDING in Internal tombstones (not only NT warnings). s9 note: the pending end-of-file case is only reachable by writing the status and posting the packet by hand (no kernel path produces it here).
- s8: win32io.nim has the one helper: `foreignCall(): Result[ForeignCall, Cause]` (an owned manual-reset event and an OVERLAPPED whose hEvent is event or 1; move it into its variable, then `overlapped(var fc)` is the pointer and `event(fc)` the unmasked event), plus `tagged`/`untagged` and `newForeignIo(role, spelling)` (a Win32Io record with a tagged hEvent, never enrolled; the probe uses it with startWin32Io/finishWin32Io unchanged). The (WinFileHandle, ptr Overlapped) adapter's `wake` masks the tag; GetOverlappedResult(bWait) and the kernel both accept the tagged value. devquery's ioctl (so settle, the pin re-reads and every query) uses foreignCall; the pin re-reads in devicewrite needed no edit since they call devquery. Proven: attached always-dequeue handle, tagged ioctl posts no packet while an untagged one does (t_ioctl_call); SetEndOfFile and FlushFileBuffers after a pipeline write on an attached handle post nothing in both modes (t_overlapped_handle). The probe runs before the handle is attached, so its tag is a belt-and-braces measure.
- s9: `DataHandle = distinct WinFileHandle` lives in win32types.nim, with `raw(d): WinFileHandle` (the named way back, for Win32 calls only, never a file-object wait) and `dataHandle(h)` (the one conversion in). `OverlappedEndpoint.fh` is private; win32io exports `adoptHandle(e, owner)` (where a handle becomes the endpoint's), `dataOf(e): DataHandle` and `releaseHandle(e)`, so a subclass is built `Win32File()` then `adoptHandle`. `flushFileBuffers` (the importc) takes DataHandle; `setInfoEx` and devquery's `call` (stop and stop-less), `readDiskPin`, `readVolumePin` have DataHandle overloads that delegate through `raw`, the raw forms staying for pre-established callers (probe, win32device's open, inventory). `DeviceOpener.handle` and `lockLent` take DataHandle; win32lock's `LockPort.control` keeps the raw handle (also used for handles the adapter opens itself) and `handleAt` unwraps the lent one. `settled`, `ntQueryFile`, `ntQueryVolume`, `ntQueryInfo`, `queryHandleInfo` stay WinFileHandle-only; t_compile_rules' `dataHandle` block holds it (lines 4-6 of cfDataHandle refused with type mismatch, controls compile, and the module compiles once DataHandle is an alias). Tests build an endpoint with `adoptHandle` and read its handle with `raw(e.dataOf)`.
- s10: stop.nim has `escalate(cell, kind)` (CAS max, call before `flag.store`), `kind(stop)` (skNone unless stopped), `Waker`, `setWaker`/`clearWaker`/`wake` on Region (setWaker and clearWaker lock; `wake` runs inside `locked`) and StopSignal overloads of setWaker/clearWaker; `initStop` takes `kind: ptr Atomic[StopKind]`. A close during a Ctrl+C escalates and waits closeWaitMs; a second close or a Ctrl+C after a close is still the override. win32port.nim owns `keyWake` (win32io re-exports it), `WakeCell` (shared-alloc'd, outside the ORC heap: the waker's env is its address; `posted` bounds the queue to one wake), `wakePost`, `wakeReaped`. `Win32Completions.arm(q, stop)` registers it, `disarm(q, stop)` clears it under the lock and must precede `close` (close asserts). Win32Completions.reap clears `posted` on a wake packet and returns 0 when only a wake came. TestStop.trigger(kind) wakes under the lock; `staleWake` is a wake with no stop. Shell (s11): register with `arm` after creating the queue, assert the signal has a region, `disarm` before `close`. Host cancel-latency measurement (16 MiB write on the stick) pending the bench session.
- s11: engine.nim has `copyPipelined(p, srcEnd, dstEnd, shape, q, taps, stop, alloc = newAlignedBuf): Outcome`, `Taps = object filled, confirmed: Observer` and `onConfirmed(o)`; `copy` and every caller are untouched. The shell checks the stop before every command (a turn is one command; with inline completions the whole copy is one inner loop, so a per-turn check would never fire) and again after reap, before the batch is fed; it asserts `q.outstanding == pipe.inFlight` before each reap and, for a queue whose `wakesOnStop` is true (Win32Completions; a method on Completions, 98b033d), that the signal `hasRegion` (new in stop.nim). The shell does not arm or disarm the waker: s12's cli does (`arm` after creating the queue, `disarm` before `close`). The backstop `finally` runs only when the loop did not finish (cancel pending reads, `drain(q)`); `retire` runs on every exit. engine.nim imports pipeline and not win32io. Its issuer calls name the ends `source`/`target`, so t_compile_rules' engine anchors (the `srcEnd.issueRead(` spellings and their counts) do not match them; the two controls whose issuers take swapped tags (posEngineErased, endEngineErased) drop the shell through `engineLines` (cut at `shellMarker`, imports restored), so the shell is not yet under the position and end swap rows. s13 moves the anchors to the shell and deletes `engineLines`. A stop is held to prefix consistency, not equality, against the serial model: the pipeline drops a window read and not yet written when the stop lands, so bytesOut is at most the model's. Test support: MemEndpoint has `pends` (with a queue, start pends and posts to it; cancel of a pended read settles it aborted, the queue still releases it), and ScriptedCompletions has `beforeReap` (a hook run once at the top of the next reap, for a press while the shell is blocked). s17 builds Mem's fuller deferred mode on `pends`.
- s12: windd.exe runs `copyPipelined` at `shape.depthOne` (1, 1, slots 3) on a session port, and `copy` is untouched (s13 deletes it). cli's runCopy (copy commands only; `windd list` makes none) takes the queue from seam.nim's `newQueue(dst)` (the real `newWin32Completions`, or in the seam build faults.nim's `faultQueue`, which refuses a `.portfail.` target spelling with exit 2 and tests/golden/error-port-failure.txt), asserts the stop has a region, `arm`s it, and a `defer` does `disarm` then `close`, so the port closes last on every exit path, after flush and set-end. `copyToFile`, `writeDevice` and `writeSession(c, job, stop, tr, phase, q, ports)` take the queue; the endpoints' handles attach inside `copyPipelined` (newIo(e, q)), not in cli. `AfterFlush` is `proc (dst, p, outcome, q: Completions)`, so RFC-0004's verify runs a second `copyPipelined` on the same queue and the attached handle (t_device_write_session proves it dst-to-Null from an empty table). `CompletionMode` moved to win32types (cmNone="none", cmSkip="skip", cmAlwaysDequeue="dequeue"; win32port and trace re-export it) and `Endpoint.mode()` is a base method that forwards through decorators (OverlappedEndpoint overrides it, Null and Mem say none), which fills the done line's srcmode/dstmode. `ExecMode` gained `emPipeline`; `pipelineXfer(size, rdepth, wdepth, slots, prep)` builds the xfer event (todayXfer stays for tests, s14 candidate). The xfer line now says slots=3 (the real ring), so the trace goldens changed in slots as well as exec and mode; the unit golden error-alloc-failure is a render vector and did not change. The port failure reads "allocating the transfer buffers: creating the completion port: ..." (opAlloc's fixed words, from s7). Host work written but not run: device_write_e2e.ps1 gained `Test-PipelinedDeviceCopy` (exit 0, exec=pipeline, dstmode skip or dequeue, bytesIn == bytesOut, one flush line) on the raw-disk, s11 and s13a vectors; host device_write_e2e and compare.ps1's same-shape cells (disk:0 to null, both stick cells, ungated disk:0 to a file against 348 MB/s) are pending the bench session, and Measurements says so.
- s13: the step loop (`step`, the Endpoint `drain`, the old `copy`) is deleted; `copyPipelined` is now `engine.copy(p, source, target, shape, q, taps, stop, alloc)`, and cli and devicewrite call it. engine.nim no longer imports stopwait. tests/support/runcopy.nim has `copyOver(q, ...)` (runs on a fake queue, asserts nothing outstanding or enrolled, closes it) and `copyInline(p, src, dst, obs, stop, alloc, shape = depthOne)`; the ported tests use them, and Manual-endpoint tests pass a Scripted queue. Ported properties that changed with the pipeline: the allocation sequence is one `arenaBytes` allocation (a staged plan's stages are in it, so a failure names the whole size); a stop mid-transfer keeps the target at exactly the confirmed whole-window prefix with bytesOut <= the serial model's (F26, F55 and the fuzz stop cases); an error a stop-cancelled read settles with is in `Outcome.later`, the ending stays a stop (R3c, per D-error-key's "failed only if a key was latched before the stop"); a Defect leaves every record completed, not finished (D-io-states). t_engine_slots' 'no usable wake' case is gone (nothing polls), so s14 has only setWake/blindPoll/t_manual_wait to delete. t_serial_model keeps the plan-cursor gate; its model-vs-step-loop differential is replaced by t_engine_shell's. t_compile_rules: `engineLines`/`shellMarker` deleted; posEdits, xferAnchor and endEdits name the shell's `if source.issueRead(io, c.srcOff,` spellings (each once), the control swaps now run over the shell, the xfer lines go before the anchor (it heads an `if`) as `sEnd.start(io, ...)`, endSwapLines is 5 (the eof local is `r`). Rules anchors for pipeline.nim needed no change: no issuer call lives there. Full sweep re-measured: 288 of 288 rows, 653 nim checks in 363128 ms on 2 workers (was 349400-418838). e2e passed (15 files). todayXfer/emStep remain for t_trace/t_tracewriter (s14 candidate).
- s14: the contract has one way to make a record, `newIo(e, q)`; `Io.wake`, `setWake`, `poll` (base method and every override), the per-record events, the waiting finish, the queue-less `newIo(e)` and stopwait's (Endpoint, Io) adapter are deleted, as are `todayXfer`, `emStep` and endpoint.nim's `Waitable` re-export. A data `Win32Io` has no event (hEvent nil; `newWin32Io()` returns an `Io`, `attach` puts it in a queue); `finishWin32Io` never waits (bWait=0) for any record. The one queue-less record left is the foreign one: `newForeignIo(role, spelling)` (the open probe's, tagged event, never enrolled) keeps its event and `pend`/`io.queue` branches in `startWin32Io`/`settleRefused`, so `finish` cannot assert `io.queue != nil` (the probe finishes a foreign record after `awaitOrStop`); the never-waits guarantee is the existing `errIoIncomplete` Defect. `ManualEndpoint` has no event, poll or blindPoll: `complete` posts to the record's queue, so its tests pass a Scripted queue. Tests ported to a queue: t_overlapped (reap + finish; the distinct-wakes check became one table entry per record), t_overlapped_handle, t_cancel_real (a pipe as an `OverlappedEndpoint`; the cancel's packet releases the record), t_nobuf, t_issue_end, t_faultmethods (the hang test cancels, reaps and finishes), t_engine_aligned and golden_vectors (an Inline queue), t_trace and t_tracewriter (`pipelineXfer`, slots=3, exec=pipeline). Deleted with their surfaces: t_manual_wait, and t_stop_wait's 'same through an endpoint's record' (the Scripted nil-wake case holds the refused-wait property). Lost properties: records have distinct wakes (no wakes); poll agrees with completion (no poll).
- s15: `maxDepth(OpenInfo): Option[Depth]` (openinfo.nim, pure; none is unbounded) is 1 when `buffered` or attrs carries FILE_ATTRIBUTE_COMPRESSED or _ENCRYPTED (both now in win32types), else none; it reads facts the open already produced (`buffered`, `attrs` from FileBasicInfo), no new field. The Endpoint base method `maxDepth(e)` forwards through a decorator and answers from `facts`, so Null, Mem and OverlappedEndpoint need no override. Pipes stay RFC-0006 s1. s16 clamps `tune` to it. The real-open case is in t_overlapped (t_open_plan is a poisoned pure test, so it cannot import win32file); it runs `compact /c` in the container (it skips if compact fails).
