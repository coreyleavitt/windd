+++
type    = "review"
id      = "0003-review"
title   = "RFC-0003 throughput — code review ledger"
state   = "floor"
profile = "rfc-flow@6"
+++

# RFC-0003 throughput — code review ledger

RFC: `docs/rfc/0003-throughput.md` (id 0003). Wiring precondition:
`0003/wiring = proven` at 1bed414 (wiring audit W1-W13; session-20261124-130121).

## Surface (fixed for the whole loop)

- Range: `cbf1917..ad9ff08` (RFC-0003 ready, to the wiring close).
- Paths: the files that range changes under `src/windd/**`, `tests/**`,
  `bench/**`, `tools/**`, `dev.ps1`, `.github/workflows/**`.
- Excluded: `src/vendor/`, `docs/` other than as the contract the code is
  measured against, and the RFC-0003 slices still open (s22-s25, t-fast-drive).

Status values: open | fixed | deferred | wontfix | refuted | out-of-scope.

## Rounds

- Round 1: full surface at ad9ff08. Six sonnet reviewers: engine and
  pipeline correctness, Win32 I/O and copy-path correctness, security,
  design and ergonomics, liveness, tests and bench harness.

## Findings

| id | sev | status | area | finding | evidence / test |
|---|---|---|---|---|---|
| F1 | High | fixed | bench | A cell re-resolves the stick by number only: compare.ps1 -FromFile -ClearTarget re-checks "USB, not system, not boot" then Clear-Disk and a `--yes` write on whatever disk holds that number; session.ps1 confirms the number once at start. A replug or a second USB disk during a multi-hour session wipes an unconfirmed disk. | compare.ps1:121-132, 200; session.ps1:171-179 (control loop read); fixed 39ceb72 (identity recorded at confirmation, -ExpectDiskId rechecked before every wipe and write; compare_selftest) |
| F2 | Medium | fixed | bench | -Quiesce restore: `if ($orig.SearchStart)` skips the start-type restore when the value was unrecognised yet logs "restored"; the original state lives only in the process, so a closed window or kill leaves WSearch Disabled and the Defender policy set with no restore record. | session.ps1:264-268, 199-274; Compare.psm1:229-242 (read); fixed 39ceb72 (bench/results/quiesce-restore.json written first, replayed at start, -RestoreHost; unknown start type left alone) |
| F3 | Medium | fixed | bench | The "stick to file" cells (s12, s20) are expected `pass`, but windd always writes a new extending file (Remove-Item before each run) on the system drive while diskspd writes a preallocated one; the RFC gates a rewritten file on a non-system disk and leaves extending targets out until t-fast-drive. | compare.ps1:201; session.ps1:334; RFC 898-912, 1146-1148 (read); fixed 39ceb72 (stick-to-file cells are ungated figures) |
| F4 | Medium | fixed | bench | A windd timed run under 10 s only warns; D-protocol requires each run to last at least 10 s, and the pass case (windd faster than the calibration) is exactly the one that runs short. | compare.ps1:400; RFC D-protocol (read); fixed 39ceb72 (Get-TimedRunAction: short windd run grows the extent and restarts the batch; still short is invalid) |
| F5 | Medium | fixed | bench | Without -Quiesce and without `disk0` in -Only, a noisy host breaks out of the quiet check and the session can end SESSION: PASS; the warning never reaches Get-SessionVerdict. D-protocol says the host is quiesced first. | session.ps1:282-289 (read); fixed 39ceb72 (Get-SessionVerdict -QuietState: noisy or noisy-by-choice is FAIL) |
| F6 | Medium | fixed | bench | Factorial.psm1's bootstrap resamples runs as independent despite blocked, drifting sub-blocks (CIs too narrow), reports 32 intervals with no multiplicity note, and filters on the set Defender column, ignoring DefenderSeen. | Factorial.psm1:44-80; factorial.ps1:222 (reviewer); fixed 3238007, a7cdb8f (block bootstrap over sub-blocks, multiplicity, DefenderSeen exclusion; report regenerated) |
| F7 | Medium | fixed | bench | factorial.ps1's outer catch writes a report from a partial, unbalanced CSV and exits 0, with no incomplete-design flag. | factorial.ps1:246-257 (reviewer); fixed 3238007 (INCOMPLETE report, exit 1; WSearch restored to its prior state) |
| F8 | Medium | fixed | tests | t_overlapped's compressed-file maxDepth check skips whenever `compact /c` fails, in the container too; t_copy_depth fails there instead (W9's rule). | t_overlapped.nim:151-153 (read); fixed b651089 (inContainer rule in t_overlapped) |
| F9 | Medium | fixed | liveness | The console-close arm (close escalation, cancelled writes, abandoned ABORTED write ends stopped, close notice) has no run through windd.exe with a real port and handle; proofs are fixtures. conpty.nim already calls ClosePseudoConsole. | interrupt.nim:102-106; pipeline.nim:204,245-246; engine.nim:116-118; summary.nim:166; tests/e2e/conpty.nim:175 (reviewer); the e2e test (9bfef5a, t_console_close) found a product bug: a real close exits 0xC000013A in 9 of 12 runs instead of 4 (the handler returns after finished, racing main's exit); fixed 0889192 (test) and fdee133 (a close holds the handler to closeWaitMs after the copy is done, so main's exit 4 wins; 12 of 12 runs exit 4, twice) |
| F10 | Medium | fixed | liveness | cmAlwaysDequeue and the tombstone branch are reachable only from tests (forceMode); the seam exe's faultQueue could force them on a spelling. | win32io.nim:159, 257, 277; win32port.nim:43; faults.nim:265 (reviewer); fixed b651089 (.noskip. seam marker; tests/e2e/t_noskip.nim at depth 1 and 8, both sides; the tombstone branch has no known kernel trigger and stays unit-proven) |
| F11 | Medium | fixed | design | The summary rate excludes the final flush on a device and includes it on a file (W11). GNU dd's elapsed includes the sync, and on a device the flush is when the data is safe: summary elapsed should be copy plus flush on both, teDone ns stays loop-only, the flush timed on its own line. | devicewrite.nim:395; cli.nim:283 (reviewer); fixed c63d901 (Finished.flushNs, elapsed = copy + flush on both targets; flush line ns=; done ns unchanged) |
| F12 | Medium | fixed | design | The copy phase (tune, plan, fit, fit refusal, xfer trace, cut notices, power hold, awake, clock, copy, done trace) is written twice and already diverges (notice path, hold reason, timing source); s24 changes it at both sites. One resolveShape plus timedCopy should own it. | cli.nim:220-266; devicewrite.nim:324-398 (reviewer); fixed c63d901 (src/windd/copyphase.nim: resolveShape, announce, timedCopy) |
| F13 | Medium | fixed | design | copyToFile and writeDevice take 12 parameters; the {stop, tr, q, phase, budget, now, hold, alloc, notice} bundle recurs; SessionPorts mixes copy and device seams; cli.nim:363 overwrites the caller's ports.alloc, so alloc is a seam on neither path; reportCopy takes two bools that must agree. | cli.nim:261, 363 (read: no test sets .alloc); fixed ae33b30 (CopyEnv, CopyPorts/DevicePorts/RunPorts, allocator seam on both paths, Landing) |
| F14 | Medium | fixed | design | arm, disarm and close are an ordering the caller must remember; an unarmed queue blocks forever in reap on Ctrl+C. The queue should own its arming and close should disarm. | cli.nim:412-416; win32io.nim:146-158, 221-230; engine.nim:73 (reviewer); fixed b0d2dbe (newWin32Completions(stop) binds the waker at creation; close clears it; arm/disarm removed) |
| F15 | Medium | fixed | design | Io is two kinds of record discriminated by `io.queue != nil` (startWin32Io, settleRefused with an unchecked downcast); newForeignIo duplicates ForeignCall; a half-valid record exists between newWin32Io and attach. | win32io.nim:64-93, 257-258, 277-281 (reviewer); fixed 28c8158 (newRecord(q), newWin32Io(q, mode); the probe is a ForeignCall) |
| F16 | Medium | fixed | design | Completions.outstanding is incremented by endpoints through pend and decremented by each reap's markCompleted; misuse is caught only by runtime asserts. The count should belong to the issue path and reap's return. | endpoint.nim; win32io.nim:277-281; faults.nim (reviewer); fixed 28c8158 (Started only from pend; generic reap over collect and audit; markCompleted removed) |
| F17 | Medium | fixed | design | pipe.transfer(rec) is a view valid until the next `next`; the shell re-derives the staging decision and fabricates an empty openArray for direct. cCompose should carry its Transfer by value. | pipeline.nim:162-165; engine.nim:133-139 (reviewer); fixed 2481616 (cCompose carries Composition by value; transfer() removed) |
| F18 | Medium | fixed | docs | Locked-decision text the code no longer does: D-stop-wake/D-wake/D-drain (queue registers the waker at creation, close unregisters; code: cli arms and disarms, close asserts not armed); D-tune body (tune(asked, src, dst), shapeFor); D-stop-kind's citations and "both paths shield" (copyToFile's flush is outside any region, not shielded); D-io-size/D-default-target "neither" (default depth applies whenever --queue-depth is absent); D-completions/D-io-states (attach on Endpoint, newIo(e)). | RFC D-rows vs cli.nim:413-416, win32io.nim:146-157, 223, shape.nim:82-151, cli.nim:276, endpoint.nim:183 (reviewer); fixed e1e6c4f (D-stop-wake, D-wake, D-drain, D-tune, D-stop-kind, D-io-size, D-default-target, D-completions, D-records, D-io-states, the sketch, s1 and DoD rate text, factorial paragraph) |
| F19 | Medium | fixed | bench | Found during round 1 (factorial rerun): compare.ps1 ran diskspd at its default affinity, CPU 0, while windd floats; on AC floating is 53-126 MB/s faster for both tools, so the pairing favoured windd. | compare.ps1:204; fixed f863697 (-n; RFC and docs/perf note which verdicts predate it) |
| L1 | Low | open | design | shape.fit is generic with `mixin arenaBytes` to dodge a cycle; Fit's fits/need/shape admit invalid combinations; Reduction stores whole Shapes. | shape.nim:103-111; pipeline.nim:145 |
| L2 | Low | open | design | indeterminate/deviceTarget policy is decided in cli though the engine already cuts a resizable truncating target. | cli.nim:282, 386; engine.nim:172-173 |
| L3 | Low | open | design | pipelineXfer takes unpacked Shape fields; ExecMode has one variant and bus=unknown is hard-coded; the side-of-record rule is written three times. | trace.nim:50-52, 136; engine.nim:158, 167 |
| L4 | Low | fixed | engine | Header says a read error after a stop is never hidden by the stop; the code (and D-error-key) sends it to `later` and ends stopped. Comment wrong. | engine.nim:22-24; pipeline.nim:208-209; fixed 2481616 (comment corrected) |
| L5 | Low | fixed | engine | Stale rationale: "a read the handler aborted"; the handler cancels only inside a cancellable region. | engine.nim:154-155; fixed 2481616 (comment corrected) |
| L6 | Low | open | engine | A failing issueEof after an already-failed copy is neither in `later` nor traced. | engine.nim:173-175 |
| L7 | Low | out-of-scope | engine | engine.nim:73's assert Defects a shielded verify on the real port (quiet has no region). Already W12, an RFC-0004 input. | engine.nim:73; stop.nim:233 |
| L8 | Low | open | summary | A failure followed by a console close skips the close notice; a truncating file then says nothing of indeterminate bytes past bytesOut. | summary.nim:166-167 |
| L9 | Low | open | summary | The close notice reads the live stop kind after the copy, not the kind the pipeline halted with: Ctrl+C, then a close during the flush, prints "in-flight reads and writes were cancelled" when none were. | cli.nim:206, 386; pipeline.nim:123 |
| L10 | Low | open | win32 | engine.nim:82's allocFailure uses the default remedy naming --queue-depth after fit already cut the shape. | engine.nim:82; errors.nim:113 |
| L11 | Low | open | win32 | A port-creation failure is stamped rSrc with an empty spelling, then complain() fills in the target spelling. | win32io.nim:141; cli.nim:411-413 |
| L12 | Low | open | win32 | An issue-time EOF read is tombstoned though no packet follows; bounded growth until close. | win32io.nim:253-258 |
| L13 | Low | open | win32 | reap keys on a record's stable OVERLAPPED address, so a stray packet for an earlier transfer would complete a re-armed record (needs a kernel contract break). | win32io.nim:204-215 |
| L14 | Low | fixed | win32 | Stale comment: "under the same event"; OvBox() drops hEvent. | win32io.nim:229-238; fixed 28c8158 (comment corrected) |
| L15 | Low | open | liveness | post/keyPosted has no release-exe producer (seam-only, hang fault); not recorded as W12 records afterFlush. | win32io.nim:181, 203-210; faults.nim:159 |
| L16 | Low | open | liveness | The filled tap is emitted and never consumed in product (D-taps); record as an RFC-0004 input. | engine.nim:147; pipeline.nim:350 |
| L17 | Low | open | liveness | maxDepth's buffered and EFS arms are proven only by unit fixtures; t_nobuf_fallback does not assert rdepth/wdepth/slots. | openinfo.nim:102; t_nobuf_fallback.nim:54-60 |
| L18 | Low | open | liveness | fit sizes the ring by shape slots, not min(slots, windows): a 32 MiB copy at 16 MiB transfers is cut, and an asked depth gets a notice about windows that do not exist. | pipeline.nim:148 |
| L19 | Low | open | liveness | Test-only public surface: portHandle, tableSize, tombstones, closed, isShielded. | win32io.nim:165-168; stop.nim:203 |
| L20 | Low | open | tests | `check r.src.cancels > 0 or r.src.peak > 0` cannot fail. | t_engine_depth.nim:201 |
| L21 | Low | open | tests | Unbounded wait loops hang instead of failing; a sleep-then-check cannot fail if the thread has not started. | t_interrupt_handler.nim; t_cancel_real.nim:46-49 |
| L22 | Low | open | bench | s10 reads RECORDED whatever its data (aborted=7 of 7 still matches). | session.ps1:420-425; Compare.psm1:286 |
| L23 | Low | open | tests | Trace goldens pin srcmode/dstmode=skip, a volume fact. | tests/golden/trace/*.txt |
| L24 | Low | open | bench | The grid cache is keyed by disk number only; diskspd version and date are printed, not checked. | compare.ps1:291-293; session.ps1:346 |
| L25 | Low | open | bench | Ratios display at 3 decimals beside a verdict made on raw values (0.9496 shows 0.95, inconclusive). | compare.ps1:435 |
| L26 | Low | open | tests | compare_selftest has no case exactly at maxRatio 0.95; Check compares strings case-insensitively. | tests/host/compare_selftest.ps1 |
| L27 | Low | open | bench | Factorial percentile index 3900 of 4000; factorial.ps1 starts WSearch regardless of its prior state. | Factorial.psm1:69-70; factorial.ps1:250 |
| L28 | Low | open | tests | awake_e2e on CI may finish 8 GiB before the first poll on a fast disk. | tests/host/awake_e2e.ps1:54 |
| L29 | Low | open | security | bench/cancelprobe.exe writes `--disk N` raw with no guard (disk 0 included); bench-only, elevated, typed by hand. | bench/cancelprobe.nim:117-155 |

Verification (round 1): no reviewer reported Critical or High. The control
loop read the code for F1-F5, F8 and F13 and they hold; F1 is raised to High
(destroys an unconfirmed disk). F6, F7, F9-F12 and F14-F18 carry the
reviewer's evidence; nothing was refuted.

- Round 1 mandate (Corey, 2026-11-24): fix through Medium (F1-F18), leave the Lows; F11 as recommended (summary elapsed is copy plus flush on both targets).
- Round 1 fix plan: bench F1-F5 and factorial F6-F7 as two host-only worktree agents in parallel; the Nim fixes serialized one container build at a time: F13, then F12+F11, F14, F15+F16, F17, F8+F10, F9; F18 (RFC text) last, after the code it describes.
- Round 1 fixes landed ad9ff08..aae2ab7: F1-F5 39ceb72; F6-F7 3238007, a7cdb8f; F13 ae33b30; F12+F11 c63d901; F14 b0d2dbe; F15+F16 28c8158; F17 2481616; F8+F10 b651089; F18 e1e6c4f; F19 f863697; F9 0889192 (test), fdee133 (the close exit-code race it found), aae2ab7 (the close bound a test seam: t_interrupt_handler 251 s back to 10.7 s). A certify of 292cd0d failed only on t_compile_rules overrunning the flat 300 s (Defender real-time back on: the tests stage took 33 min against 17 at 1bed414, the time in compiles). Main aae2ab7 is CERTIFIED (WINDD_TEST_TIMEOUT_SEC=900; 100 test files, rules sweep; 120 min wall including a host sleep).
- Round 2: delta ad9ff08..aae2ab7, judged against the surface. Reviewers: src correctness of the delta, tests and bench, security, design and ergonomics, liveness.

## Round 2 (delta ad9ff08..aae2ab7)

Five reviewers: correctness, tests and bench, security, design, liveness. No Critical or High.

| # | Severity | Status | Lens | Finding | Where |
|---|---|---|---|---|---|
| R2-1 | Medium | fixed | design | CopyPorts.alloc defaults to nil; only runCopy resolves it, and timedCopy passes the nil over copy's own default: any other CopyEnv builder calls a nil proc. | copyphase.nim, engine.nim:69,78; fixed 0211556 (CopyPorts.alloc defaults to newAlignedBuf; the seam fault allocator composes over it) |
| R2-2 | Medium | fixed | design | Shaped does not carry the endpoints it was resolved against; resolveShape and timedCopy take them separately; silent and reason are rebuilt at each call site. | copyphase.nim, cli.nim, devicewrite.nim; fixed 0211556 (Shaped carries src and dst; timedCopy(env, shaped, ...); CopyEnv.silent; reason from the target spelling) |
| R2-3 | Medium | fixed | design | Notice is a pre-rendered string with a hidden no-trailing-newline contract; cutNotices is dead. | copyphase.nim announce, shape.nim:146; fixed 0211556 (Notice takes a typed Note; line(Note) renders; cutNotices removed) |
| R2-4 | Medium | fixed | design | Started is not tied to the record start was called on, and pend-then-stDone leaks the count; both caught only by the engine's global outstanding assert. counted duplicates state with no agreement check; audit has two callers. | endpoint.nim, engine.nim:145, win32io.nim collect; fixed ad2bd81 (Started names its record; issuers assert it; pend/stDone/arm misuse is a Defect at the call; audit called by reap alone) |
| R2-5 | Medium | fixed | design | Io.q never-nil is convention: attach is exported and rebinds silently; Io() is constructible anywhere. | endpoint.nim attach; fixed ad2bd81 (attach asserts no queue yet; arm and pend assert one) |
| R2-6 | Medium | fixed | design | The queue is bound to its stop at creation but copy takes any stop: a louder stop than the queue's leaves reap blocked (the F14 hang relocated); the pairing is unchecked. | engine.nim copy, win32io.nim:134; fixed ad2bd81, 645cd6f (the queue binds a pure SignalId; copy asserts its stop is that signal or a quieter view; a louder stop is a Defect before any I/O) |
| R2-7 | Medium | fixed | design | Composition duplicates eight Transfer fields beside the retained compose(Transfer) overload; dstOff is never read; Cmd.buf and how.len give the window length twice. | plan.nim:61-67, pipeline.nim; fixed 41f2c76 (Transfer holds a Composition; compose takes the window length from its window; duplicate overload removed) |
| R2-8 | Medium | fixed | liveness | The device-path summary elapsed (copy + flush) is proven only by t_device_write_session's fakes; no windd.exe run checks the rendered summary against the trace's done and flush ns. | cli.nim:380-381, devicewrite.nim:363,380; fixed 5ebb7cd (t_summary: windd.exe conv=fsync summary seconds = trace done + flush ns; Test-SummaryElapsed on the device path in device_write_e2e.ps1, host) |
| R2-9 | Medium | fixed | liveness | Without -Quiesce the quiet verdict is one snapshot at start: a host that turns noisy mid-session still ends SESSION: PASS. | session.ps1:356,368-377,519; fixed f7e07b0 (Merge-QuietState: every compare cell rechecks; one noisy check fails the session) |
| R2-10 | Medium | fixed | tests | factorial.ps1 -DryRun on a host with Defender on always ends INCOMPLETE, exit 1: DefenderSeen reads True on off rows the dry run never changed. | factorial.ps1:168,222,266-279; fixed f7e07b0 (dry-run DefenderSeen is unverified) |
| R2-11 | Low | fixed | security | The restore record is replayed elevated with only field-name validation; values reach Set-ItemProperty / Remove-Item / Set-Service. Same-user write access to it also gives write access to session.ps1, so it adds no capability; type and value validation is cheap. | Compare.psm1:370-378, session.ps1:131-182; fixed f7e07b0 (types and values validated; a bad record is refused before any replay) |
| R2-12 | Low | open | security | Identity fallback ser+size can match a twin stick with a generic serial; recheck windows span the timed write. | Compare.psm1 Get-DiskIdentityKey |
| R2-13 | Low | fixed | correctness | done is emitted while the power request is still held (was after its release). | copyphase.nim timedCopy; fixed 0211556 (the power request is released before done) |
| R2-14 | Low | fixed | correctness | .noskip. with .hang. gives the hang source a Win32Io. | faults.nim newIo; fixed ad2bd81 (.hang. checked before .noskip.) |
| R2-15 | Low | open | tests | The identity recheck after Clear-Disk fails closed if the stick's UniqueId derives from the partition table. | compare.ps1:142-153, session.ps1:449,464 |
| R2-16 | Low | fixed | tests | t_interrupt_handler "keeps holding" has ~700 ms margin at a 2 s bound. | t_interrupt_handler.nim; fixed 5ebb7cd (bound 3.5 s) |
| R2-17 | Low | open | tests | Extent growth is not capped to the device; scratch check counts the old file. | compare.ps1:472-482 |
| R2-18 | Low | fixed | tests | Restore-Host deletes the record when Defender still reads off; a second session window replays the record under a running -Quiesce session. | session.ps1:158-183,475; fixed f7e07b0 (record kept when Defender still reads off; owner pid and start time refuse a replay under a live session) |
| R2-19 | Low | fixed | tests | t_noskip asserts the unforced side skips with no inContainer guard. | t_noskip.nim:29-31; fixed 5ebb7cd (asserted only in the container) |
| R2-20 | Low | open | tests | t_console_close cleanup skipped when a helper raises. | t_console_close.nim |
| R2-21 | Low | open | liveness | The flush line's ns= has no product reader, and is emitted only on success while flushNs is summed regardless. | trace.nim:191 |
| R2-22 | Low | open | liveness | No real-exe proof of the close-hold backstop (bound elapsed, handler returns); postWake/forceMode are test-only public surface. | interrupt.nim:155-158, win32io.nim:141,146 |
| R2-23 | Low | open | design | Setback.created set by resolveShape but cli re-reads its local; runCopy duplicates the hasRegion assert; RunPorts lives in devicewrite; phase is a raw ptr in a copyable object; closeWaitDefaultMs exists to read a const. | cli.nim, devicewrite.nim, copyphase.nim, interrupt.nim |

Verified correct this round: count discipline across pend/reap/collect/audit and the refused and tombstone paths; the ForeignCall probe; elapsed on both paths; resolveShape's refusal order before any lock (RFC-0002 ordering intact); waker lifetime under the region lock; OVERLAPPED lifetime; .noskip. absent from release; every stick write rechecks identity; block bootstrap units, pairing and quantile indices; growth keeps one extent for both tools, interleaved.

Round 2 fix plan (mandate: through Medium): A copyphase (R2-1, R2-2, R2-3, with R2-13 and R2-23's created); B records and queue (R2-4, R2-5, R2-6); C plan (R2-7); D bench, host-only (R2-9, R2-10, with R2-11, R2-18); E tests (R2-8, with R2-16, R2-19). A, B, C, E serialized on the container; D in parallel.

- Round 2 fixes landed a437ef9..4612226. A fix-induced defect: ad2bd81 made endpoint import stop (impure), breaking the purity rows for six pure-module tests; found by the C agent's baseline rules run, fixed 645cd6f, d2a595e (SignalId in stopkind); dev.ps1 rules 289/289 at 4612226. R2-12, R2-15, R2-17, R2-20 to R2-23 stay open as Lows.
- Main 530086a is CERTIFIED (100 test files, rules sweep, 23.3 min, WINDD_TEST_TIMEOUT_SEC=900).
- Round 3: delta a437ef9..530086a, judged against the surface. Reviewers: correctness, tests and bench, security, design, liveness.

## Round 3 (delta a437ef9..530086a)

No Critical or High. Every Medium is in a round-2 fix.

| # | Severity | Status | Lens | Finding | Where |
|---|---|---|---|---|---|
| R3-1 | Medium | fixed | design | Removing the Transfer variant lost "a direct window has no target reads": targetReads and how.staging are independent; mergeCount/targetRead no longer assert. | plan.nim:53-63, pipeline.nim:175-177,384; fixed 23e007d (Composition is a variant on staging; the staged branch carries skews, merges and targetReads; targetRead on a direct window is a Defect) |
| R3-2 | Medium | fixed | design | Started holds its Io and the issuer asserts pending == counted, which pend/stDone already guarantee by construction; an Io ref per Started costs an ORC retain/release on the hot path for one identity compare. | endpoint.nim:249-257; fixed 23e007d (Started is a bool again; the issuer asserts pending == counted and a pending record is pending or settled) |
| R3-3 | Medium | fixed | design | CopyEnv.silent and notify are documented as the one place that silences, but bufferedNotice, skipWarning, emptyTargetNote and the summary still test status themselves. | copyphase.nim:114-116, cli.nim:215,245,350; fixed d4710ec (nkBuffered and nkSkipPast join the Note kinds; nothing outside notify tests status none; the empty-target note and the summary stay outside by design, named in notify's doc) |
| R3-4 | Medium | fixed | design | Session keeps plan and dst beside shaped, which carries them; steps calls shaped.get four times; timedCopy uses shaped.dst and cleanup s.dst. | devicewrite.nim:258,311-357; fixed d4710ec (Session.plan removed; Session holds the Shaped, bound once after the isErr check; Session.dst kept as the handle owner from open to close, since the handle exists before any Shaped) |
| R3-5 | Medium | fixed | liveness, tests | The quiet record misses: the gate steps and s10 (Invoke-Step directly), noise during the last cell (no check after it), and under -Quiesce a re-apply between cells is not recorded, so a cell that ran noisy still passes. | session.ps1:387-409,468,497; fixed ec8cdcd (Get-QuietCheckAction; Invoke-Measured for every compare cell, gate and s10; a check after the last step; a -Quiesce re-apply records noisy) |
| R3-6 | Medium | fixed | tests | compare_selftest "a pid without a start time is refused" is vacuous: Get-BadRecord sets OwnerPid on an object without it and throws before the validator; ticks-without-pid is untested. | compare_selftest.ps1:~302; fixed ec8cdcd (bad records built from a record with both owner fields; each case asserts the pairing guard's message) |
| R3-7 | Low | fixed | design | Cmd.window is read only by pipesim. | pipeline.nim:81,336; fixed 23e007d (Cmd.window removed; pipesim finds the window from its source record) |
| R3-8 | Low | fixed | security | The owner check blocks -RestoreHost while the owner window sits at its final pause after a failed restore; the printed retry advice is wrong then. [int] cast on OwnerPid outside the try. | session.ps1:157,188,601; fixed ec8cdcd (a failed restore drops the record's owner before the pause; OwnerPid bounded to int) |
| R3-9 | Low | open | correctness | A queue bound to a non-nil signal rejects a louder test stop; reachable only from tests. | engine.nim:78 |
| R3-10 | Low | open | design | isViewOf states "quieter" in a comment, not a type; bound+signal is one Option. Shaped0's distinct body is acceptable. counted vs state is a real distinction (no change). | stopkind.nim:23-31, copyphase.nim |
| R3-11 | Low | open | liveness | The louder-stop rejection and the nil-view branch are proven only with test queues; the shielded verify (RFC-0004's) has no product producer yet; Setback.created unread on the device path; a failed StartTime read counts as a dead owner; Test-SummaryElapsed runs on s11 only. | engine.nim:77, cli.nim:360, session.ps1:187 |

Refuted: correctness "the power reason may not be the user's spelling": openinfo.nim:85 defines Facts.spelling as "the operand as the user gave it" (the design reviewer confirmed it).

Trend: round 1, 19 Medium; round 2, 10 Medium (1 fix-induced defect, the purity break); round 3, 6 Medium, all in round-2 fixes.

Round 3 fix plan: N1 plan and records (R3-1, R3-2, R3-7); N2 copyphase and device session (R3-3, R3-4), serialized on the container; P bench, host-only, in parallel (R3-5, R3-6, R3-8).

- Round 3 fixes landed 3432888..d4710ec; dev.ps1 rules 289/289 at both Nim fix commits. R3-9, R3-10, R3-11 stay open as Lows.
- Main 08648d5 is CERTIFIED (22.5 min, WINDD_TEST_TIMEOUT_SEC=900).
- Round 4 (checkpoint): delta 3432888..08648d5, judged against the surface. Reviewers: correctness, tests and bench, security, design, liveness.

## Round 4 (checkpoint; delta 3432888..08648d5)

No Critical or High. Every Medium is in a round-3 fix. No reachable Defect: field checks are on in release (nim.cfg:19-20) and every staged-only read is guarded; printed output is byte-identical at every status level; the RFC-0002 guard order is intact.

| # | Severity | Status | Lens | Finding | Where |
|---|---|---|---|---|---|
| R4-1 | Medium | fixed | security | After a failed restore, the record is rewritten in place (Set-Content truncates, then writes) while the host may still be quiet; a kill or write failure leaves the only copy of the prior state empty or partial, and the next run refuses it. | session.ps1:513; fixed b1a8230 (Write-QuiesceRecord: validate, temp file, File.Replace; both writes; selftest proves a refused write leaves the record byte-identical) |
| R4-2 | Medium | fixed | design, correctness | R3-1 put targetReads (a seq) in Composition, so every staged cCompose copies a seq compose never reads: one heap allocation per staged window on the hot path, and Cmd is no longer flat. The reads are scheduling data; they belong on Transfer. | plan.nim:44-58, pipeline.nim:343; fixed 30c31f6 (Composition flat again, no seq; targetReads on Transfer, empty when direct, asserted in windowAt; Cmd allocation-free) |
| R4-3 | Medium | fixed | design | notify's documented exception list is inexact: the prompt block tests status itself and the update-failed line prints under every status; neither is listed. | copyphase.nim:119-123, cli.nim:300,371; fixed e07da82 (notify's doc lists exactly: status-governed summary, progress, --yes prompt; every-status errors, setbacks with the empty-target note, flush error, update-failed, ending notices, interrupted-before-copy, usage and Ctrl+C set-up errors) |
| R4-4 | Medium | fixed | design | nkSkipPast carries plan.nim's pre-rendered text while the other Note kinds carry data; notifyBuffered fires from reportCopy after the copy (now nine parameters, mixing notices into the statistics) instead of from announce with the cuts. | copyphase.nim:36, cli.nim:216; fixed e07da82 (nkSkipPast carries operand, source, offset, length; plan.skipPastEnd is the pure predicate; the buffered notice keeps its printed position, so reportCopy is narrowed to exit code and statistics, complainCopy prints the error) |
| R4-5 | Medium | fixed | liveness | The buffered notice's silence under status=none has no test through windd.exe (only the skip warning's, t_operands:230-232); notifyBuffered and notifySkip have no unit test. | copyphase.nim:124, t_nobuf_fallback.nim; fixed e07da82 (t_nobuf_fallback: buffered source silent under status=none, printed under noxfer and progress; t_notes unit coverage of notify per Note kind) |
| R4-6 | Low | fixed | design, liveness | nobuf.bufferedNotice has no src caller; headMergeOf, tailMergeOf, readsOf are test-only public surface. | nobuf.nim:35, plan.nim:208-224; fixed 30c31f6, e07da82 (bufferedNotice deleted; merge accessors moved to tests/support/composeview.nim; readsOf removed) |
| R4-7 | Low | fixed | design | s.shaped.get in the shielded cleanup is safe only by step order; copied: Option[Shaped] would remove the .get. started repeats pend's state assert. The catch at session.ps1:514 is followed by a "kept (no owner)" line even when the rewrite failed. | devicewrite.nim:384, endpoint.nim:253, session.ps1:515; fixed c0db0a7, b1a8230 (Session.copied is Option[Shaped]; started's duplicate state assert dropped; the kept-no-owner line only after a successful rewrite) |
| R4-8 | Low | open | tests, liveness | pipesim's sameFile mode binds a compose to its window by record only; the device path's skip silencing and the ownerless-record replay have no run-level proof. | pipesim.nim:234, cli.nim:347 |

Trend (in-scope Medium or above per round, and how many were in the previous round's own fixes): round 1, 19 Medium, 0 C/H after verification; round 2, 10 Medium, all residuals or defects of round-1 fixes; round 3, 6 Medium, all in round-2 fixes; round 4, 5 Medium, all in round-3 fixes. No Critical or High since round 1; the remaining findings are shape refinements of the fixes themselves, plus one bench durability defect (R4-1).

- Round 4 checkpoint (Corey, 2026-11-25): fix R4-1..R4-5, certify, then round 5 is verify-only (each round-4 fix does what it claims); close at the floor if it holds. Plan: Q bench host-only (R4-1, R4-7 catch line); M Nim (R4-2, R4-3, R4-4, R4-5, with R4-6 dead bufferedNotice and R4-7 copied: Option[Shaped]).

- Round 4 fixes landed 2071511..c0db0a7; dev.ps1 rules 289/289 at c0db0a7. R4-8 stays open as a Low.
- Main 4ac8c6b is CERTIFIED (20.9 min, WINDD_TEST_TIMEOUT_SEC=900).
- Round 5 (verify-only, per the round 4 checkpoint): delta 549d798..4ac8c6b; each round-4 fix checked for doing what it claims and for any defect it introduced.

## Round 5 (verify-only; delta 549d798..4ac8c6b)

| # | Severity | Status | Lens | Finding | Where |
|---|---|---|---|---|---|
| R5-1 | Medium | fixed | verify | R4-1's claim did not hold: File.Replace is two renames (original to backup, temp to target); a failure at the second left the record only in the backup, which the finally then deleted, and a kill between them left no record. The selftest had no swap-failure case. | Compare.psm1 Write-QuiesceRecord; fixed fa6512c (File.Move with overwrite, one MoveFileEx rename; selftest holds the record open with no sharing and checks a failed swap leaves it byte-identical and no temp behind. That case also passes on the old code, whose first rename fails under the lock; the second-rename failure has no injectable trigger, so the fix rests on removing the two-step path) |

R4-2 to R4-7 verified (the Nim verifier: every claim holds, no defect introduced; compose allocates nothing per window; printed order unchanged on both paths; the status=none test would fail if notify did not silence; every .get guarded). R4-1's validation-before-write, both callers, error propagation (a failed initial write stops the session before any host change) and the kept-no-owner message verified.

R5-1's fix verified (fa6512c): one MoveFileEx rename with replace, no backup, the finally removes only the temp, both callers propagate, a failed first write stops the session before any host change.

| # | Severity | Status | Lens | Finding | Where |
|---|---|---|---|---|---|
| R5-2 | Low | open | bench | session.ps1 has no `#Requires -Version 7`; under Windows PowerShell 5.1 the three-argument File.Move overload is missing and the write throws (no damage to the record). | bench/session.ps1 |
| R5-3 | Low | fixed | tests | The swap-failure selftest comment claimed it discriminates the old File.Replace; it guards the property only. Comment corrected. | tests/host/compare_selftest.ps1 |

## Close

Round 5 (verify-only) reached the floor: 0 Critical/High/Medium inside the surface. Mediums per round: 19/10/6/5/1, the round-5 one a defect in a round-4 fix, fixed and verified. The open Lows (round 1's L rows not fixed, the open R2/R3 Lows, R4-8, R5-2) stay deferred; none is load-bearing.

