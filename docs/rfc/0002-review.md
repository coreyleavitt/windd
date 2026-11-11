+++
type    = "review"
id      = "0002-review"
title   = "RFC-0002 safe device writes — code review ledger"
state   = "pending"
profile = "rfc-flow@6"
+++

# RFC-0002 safe device writes — code review ledger

RFC: `docs/rfc/0002-device-writes.md` (id 0002). Wiring precondition:
`0002/wiring = proven` at 11eb106 (four audits; host.yml run 43031532221 green).

## Surface (fixed for the whole loop)

- Range: `011c889..27a9656` (RFC-0002 ready, to the wiring close).
- Paths: the files that range changes under `src/windd.nim`, `src/windd/**`,
  `tests/**`, `tools/**`, `dev.ps1`, `.github/workflows/**`.
- Excluded: `src/vendor/`, and `docs/` other than as the contract the code
  is measured against.

Status values: open | fixed | deferred | wontfix | refuted | out-of-scope.

## Rounds

- Round 1: full surface at 27a9656. Six sonnet reviewers: property 2
  correctness (guard, facts, inventory), property 1 correctness (the write
  session, lock, cli), security, design and ergonomics, liveness, tests and
  host harness.
- Round 1 verification: no reviewer reported a Critical or High. The control
  loop checked the Mediums against the code; results are in the Status column.

## Round 1 findings (surface at 27a9656)

### Medium

| # | Lenses | Where | Finding | Status |
|---|---|---|---|---|
| F1 | guard, liveness, security | win32system.nim:217-222, sysfacts SystemFacts.host | Only the first VHD host volume is kept (`hosts.get[0]`). A differencing-VHD boot chain with a parent on another disk leaves that disk unguarded. An all-empty-name reply reads as "not VHD-booted". | open (verified in code) |
| F2 | guard | sysfacts.nim:79-81 winPath, win32system pagefileVolumes/dumpVolume | A `\??\Volume{G}\pagefile.sys` entry becomes the relative path `Volume{G}\...`, which GetVolumePathNameW resolves against the cwd: the pagefile is attributed to the wrong volume. | open (mechanism verified; whether Windows reports such names is unverified) |
| F3 | security | holderwords.nim:60-80, inventory render mount points | Holder image names and handle paths (chosen by any user process) and mount points print raw: C0/C1, ESC and bidi controls reach the elevated console. | open (verified) |
| F4 | design, write | cli.nim:335, devicewrite updateFailedLine | The failed partition-table update warning is suppressed under status=none (exit 0, no signal), and says "written and flushed" even when the flush failed. The status=none suppression is what the RFC states (0002:793). | open (verified; RFC-level) |
| F5 | design | devicewrite.nim:342, withHolders, win32lock lockFailure | The holder walk scans every member volume but words the result under the busy one; the error names the GUID path the user never typed. | open (verified) |
| F6 | tests | mutation.yml:95-96 | Any non-zero exit prints KILLED: a build, fixture or precondition failure reads as a measurement. | open (verified) |
| F7 | tests | device_guard_e2e.ps1:679-695, 815 | When the renumber race does not reproduce, the pin vector is a Skip and the run still passes on CI. s28 chose to report the race state in the marker. | open (s28 decision) |
| F8 | design | guard Clearance, admit DstKind, openplan DevicePlan.volume, devicewrite Session.volume, win32lock LockOn.lent | "Is a volume target" is encoded five ways with runtime invariants and `doAssert false` arms (cli.openTarget). A case-object Clearance and a dsDevice route remove them. | open |
| F9 | design | devicewrite.nim (stillConfirmed, memberWord, lockedLine, withHolders, steps 2 checks), probe.diskPinThroughDisk vs devicewrite.realPinOfDisk | Pure decisions sit in an I/O module; the disk-pin-by-number read exists twice. | open |
| F10 | design | devicewrite DeviceOpener (10 ops), writeSession (14 params), blocking vs cli.blockingStep | The session's seams are too fine; one template is duplicated. | open |
| F11 | design | refusal.nim:256-273, guard unreadOf | Unread refusals never say which fact or volume was unread, so the user has no pointer. | open |
| F12 | design | openplan.sizeCheck | sizeCheck fabricates an EndpointInfo that can drift from the real open's. | open |
| F13 | tests | tests/host/*.ps1 | Shared helpers are copied across four scripts and have drifted (Invoke-Windd init, Complete-Run, Get-PromptToken). | open |
| F14 | tests | device_guard_e2e.ps1:553-572 | A killed run leaves CrashControl\DedicatedDumpFile changed (local runs only; runners are disposable). | open |
| F15 | tests | t_dd_differential.nim:155-170, 243-258 | Two model deviations take windd's own parse as the oracle. | open |

### Low

| # | Lenses | Where | Finding | Status |
|---|---|---|---|---|
| L1 | write | holders.nim:237-260, 318-343 | An abandoned worker can duplicate from an already-closed process handle after a stop. | open |
| L2 | write | holders.nim:244-250 | A finished worker still running for 200 ms counts as stalled. | open |
| L3 | security | holders.nim:300-337 | No total budget on the holder walk. | open |
| L4 | guard, security | diskpin.nim:46-56 | Blank or cloned same-size disks with an empty serial share a pin and a token. | open |
| L5 | guard | guard.nim:155-158 | Source-on-target is disk-wide for a volume target. | open |
| L6 | guard | devquery readVolumePin | A spanned vol: target is refused as unread rather than spanned. | open |
| L7 | guard | guard.nim:98, 104 | IS_WRITABLE odd errors, and offline disks, read as unread. | open |
| L8 | guard | devdesc readExtents | A count/extents mismatch in a successful reply is not a problem. | open |
| L9 | liveness | refusal.nim:18, 168 | The `rfc0002` PlannedRfc arm has no authoring site. | open |
| L10 | liveness | holderwords.nim:32 | HoldersReport.debugPrivilege is read by nothing in the product. | open |
| L11 | liveness | cli.nim:330, devicewrite setupFailure | The removable-media policy hint can attach to a failed setup ioctl. | open |
| L12 | liveness | operands.nim:493 | --yes and --allow-fixed are silently ignored for file and nul targets. | open |
| L13 | liveness, design | help.nim:73, errors exitDoc | The lock schedule is repeated as literals. | open |
| L14 | design | cli.nim list branch, conv=excl check, list tracer not closed | Session logic in cli. | open |
| L15 | design | guard unreadOf vs inventory volumeSet | Unread and spanned checks duplicated. | open |
| L16 | design | win32file place helpers | Misplaced helpers; the grow-and-retry loop four times. | open |
| L17 | design | help.nim | "(RFC-0002)" in end-user help. | open |
| L18 | design | guard token, prompt to stderr | Weak token for same-model sticks; prompt invisible with stderr redirected. d3 is settled. | open |
| L19 | design | devicewrite Session.holding, wTargetChanged words | Redundant flag; the words do not say nothing was written. | open |
| L20 | security | win32file placeOfHandle | A source over loopback SMB is not matched to its volume (lock fails busy instead). | open |
| L21 | tests | device_write_e2e.ps1:508, 662; device_guard_e2e.ps1:767 | `-notmatch` with an empty GUID is vacuous. | open |
| L22 | tests | device_write_e2e.ps1:479 | The background reader's result is not asserted. | open |
| L23 | tests | device_contention_e2e.ps1:79 | maxAttempts duplicated. | open |
| L24 | tests | dd_differential.ps1:178-210 | The host gate also runs windd and ignores its differences. | open |
| L25 | tests | counter.nim | "Nothing calls fetchAdd" is held by prose only. | open |
| L26 | tests | t_compile_rules.nim:79-80, 566-590, 2736-2761 | awaitingCaller is an empty mechanism. | open |
| L27 | tests | device_guard_e2e.ps1:15-17, unelevated_errors.ps1:159-166 | Stale comments. | open |
| L28 | tests | t_engine_fuzz.nim:373-380 | The fuzz gate does not assert a non-empty corpus. | open |
