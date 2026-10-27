# RFC-0001 copy engine — handoff

- **Stage:** 3 tdd (in progress)   •   **Round:** architect rounds 1 and 2 done; state `ready`
- **Resume:** `/loop implement the next unimplemented RFC slice with /tdd, following the standing rules; after each slice report one progress line (e.g. "slice 4/20 done, 16 remaining"); stop when every slice is implemented`

## Environment probe (ran 2026-10-26, before s0)
- Windows engine: Docker Desktop 29.2.1 exposes it at
  `npipe:////./pipe/docker_engine_windows` (the `desktop-windows` context's
  `dockerDesktopWindowsEngine` pipe does not exist here). `docker info`
  OSType windows, default isolation hyperv, host build 26200. dev.ps1 must
  pick the endpoint by probing OSType, not by context name.
- Image present and current; `nim c` of a probe in the container: OK
  (Nim 2.2.10, ~20 s cold including container start).
- NO_BUFFERING, aligned 4096 write OK and unaligned 100-byte write refused
  with 87 on all three: container TEMP
  (`C:\Users\ContainerAdministrator\AppData\Local\Temp`), `C:\`, and the
  `C:\app` bind mount. Scratch disk is usable for s3.
- Devices in the container: `\\.\PhysicalDrive0` absent (error 2);
  `\\.\C:` opens and answers GET_LENGTH_INFO but ReadFile fails with 50. No
  container-side device-read check is possible; s8 on the host is the gate.

## Stage 3 working notes (2026-10-26)
- Slices go to Sonnet agents, briefed from the control loop with design
  decisions settled. Briefs live in the session scratchpad; the facts that
  matter are recorded here and in the commits.
- Elevation: this host shell is not elevated, and Windows sudo is disabled.
  Host gates (s7, s8, s9, s15, s17) are proven on the GitHub `windows-2025`
  workflow (host.yml, s9). Corey runs `tests/host/*.ps1` once locally,
  elevated, for the definition of done (a task owed by Corey, at the end).
- Endpoint classification follows `docs/research/0001-endpoint-classification.md`.
  Observed in the container: `\\.\C:`, the Volume{GUID} path and a symlink
  to `\\.\C:` all report DeviceType 7, and the step-2 queries fail with
  0xC0000010.
- Corrections made during implementation:
  - s4: the Transfer gains `dstSkip`.
  - s5: notrunc with nothing confirmed leaves the target untouched; an
    explicit count is clamped to the source's end (GNU); the planner keeps
    srcLen within src.maxTransfer.
  - s3/s4: Win32File maxTransfer is capped at the largest unit multiple
    that fits in a DWORD.
- quipu `observe` has only a pytest adapter, so its "gate unobserved"
  warnings on Nim and PowerShell gates are expected.
- Agent traps: unittest `check` inside a helper proc does not fail the
  test; bash heredocs and sed mangle backslashes (use Write/Edit); use
  `gh api` for GitHub queries. PowerShell: a function returning a
  one-element array unrolls to a scalar (return `, @(...)`), and `[a..b]`
  slicing of payload-sized arrays hangs (use the byte helpers in
  New-FixedVhd.ps1). Nim `Stream.readAll` on a chatty child stderr pipe can
  hang in the container (t_status.nim drains with `readStr`).
- CI (host.yml): the runner admin has no split token and UAC is off, so
  de-elevation falls through to a temporary standard local user
  (`token=localuser`, CreateProcessWithLogonW). Each host script has a
  10-minute timeout, the job 45 minutes.
- Additions beyond the slice rows: the trace `open` line carries
  `maxxfer=` (s8) and `id=fileid|index|none` (s12 follow-up, FAT/exFAT
  identity fallback, `tests/host/samefile_fat.ps1`); `open` lines are
  written before planning so refusals keep them.
- Known GNU differences kept on purpose (s10, s11, s13 commits list them):
  progress redraws only on a console, at most one line per interval, and
  no extra progress line after conv=fsync.
- s11: the summary on exit 3 is asserted by s16's lock vector (done).
- s16: the mutation table now says s5 guards the final-length rule's
  existence and s16's notrunc lock vector its value (b5d9b64); removing
  the final setEof is unobservable on the exit-3 path.

## Current position (2026-10-26, 15 of 20 done)
- s15 is pushed (1de5046) but its CI run 40418785185 went red in the
  container step on two timing-fragile t_status.nim tests (s13), so
  list_e2e has not run yet. A fix for t_status (elapsed-derived bounds,
  ConPTY wait-then-drain teardown) is in progress; its push re-runs CI.
  Mark s15 done only when `LIST-E2E: PASS` shows.
- Local main is ahead of origin with s16 (c18f980) and b5d9b64; the
  t_status fix push carries them.
- Next: s17 (brief written: elevation hint, host gate
  unelevated_errors.ps1), then s18 interrupt, s19 nobuf fallback.
- Briefs live in the session scratchpad (brief_sN.md).
- 19:00: the t_status fix agent's slow-variant container hung for over 30
  minutes; it was told to stop it, drop its scratch t_slow_*.nim files,
  and push only if the new t_status passes with a hard timeout. If its new
  ConPTY teardown is the hang, that is the next thing to fix before s17.
- Open forks: none.
- 19:40: s17 green on CI (UNELEVATED-ERRORS: PASS, run 40432157931 at
  893252e); mark it done in quipu and tick it once s18's agent releases
  the tree. 16 of 20 done.
- s15 is red on CI: under the demoted local user, `windd list` omits the
  formatted fixture's volume E: silently (disks fine, C:/D: fine). Fix
  briefed in the scratchpad (brief_s15fix.md): list unmapped volumes and
  disks with the failing step instead of dropping them, find the root
  cause (first suspect: the volume opened with a trailing backslash),
  and make list_e2e fail on error rows. Runs after s18.
- Remaining after that: s19 (nobuf fallback).

## Series
- 0001 copy engine (ready); 0002 device writes, 0003 throughput, 0004
  integrity, 0005 rescue, 0006 streams/images (all seed). Each goes through
  the full flow on its own once 0001 lands.

## Slices (0001, after round 2: 20)
- [x] s0 toolchain skeleton, --version constant
- [x] s1 exe resources (rc, manifest, VERSIONINFO, static CRT check)
- [x] s2 pure aligned engine over Mem/Null endpoints
- [x] s3 walking skeleton E2E, kernel-readback unbuffered proof (property: files)
- [x] s4 pure edges
- [x] s5 edges E2E
- [x] s6 endpoint classification (zero-access device probe)
- [x] s7 host VHD fixture builder (FIXTURE-SELFTEST: PASS on windows-2025, run 40405453355 at 6bccb92)
- [x] s8 device reads E2E (property complete; DEVICE-E2E: PASS, run 40411281356 at e60d37e)
- [x] s9 CI host leg: windows-2025 workflow + ci_probe.ps1 (CI-PROBE token=localuser, run 40409501000 at e7cce51)
- [x] s10 operand grammar (pure)
- [x] s11 summary
- [x] s12 operands E2E
- [x] s13 progress
- [x] s14 inventory model + render (pure)
- [ ] s15 windd list (host, de-elevated token)
- [x] s16 errors, exit 2/3
- [x] s17 elevation hint (host, self-demoting; UNELEVATED-ERRORS: PASS, run 40432157931 at 893252e)
- [x] s18 interrupt (exit 4)
- [ ] s19 no-buffering-refused fallback

## Open forks (awaiting Corey)
- none.

## Key decisions
- Build base `ghcr.io/coreyleavitt/nim:2.2.10-windows` (Corey). Docker
  Desktop Windows-containers mode; podman cannot run Windows images.
- d2: host scripts run locally elevated and on GitHub; round 2 pins
  `windows-2025` (image is ltsc2025, runners are process-isolation only).
- Round 1: RMW edges with zeroed pad; always unbuffered; pure plan ->
  schedule; kernel readback via WINDD_TRACE; listing via GEOMETRY_EX;
  transfer size decoupled from bs; container scratch disk.
- Round 2 (Fable lenses; decision d3):
  - One `Endpoint` type with caps and start/finish `Io` records (serves the
    sync engine and 0003's overlapped executor; Mem/Null are the second and
    third consumers before Win32File freezes it). Errors as values via
    vendored nim-results.
  - Transfers are target-aligned, self-describing windows (srcSkip,
    headMerge/tailMerge, payload); one exact-read rule.
  - GNU truncate-before-write (`setEof(dstOff)` after planning), final length
    from the confirmed prefix on every exit path; `open` never truncates.
    Checked against coreutils: GNU keeps bytes below seek (the depth lens
    claimed they are zeroed; that was wrong and not applied).
  - Device-target refusal by zero-access probe of the opened object's device
    type, not by spelling (GLOBALROOT and symlink bypasses).
  - Device sources moved ahead of the operand grammar (s8 at slice 9 of 20);
    s3 carries an interim spelling guard so the exe never writes a disk.
  - Transfer size = max(ibs, obs, 1 MiB), capped; buffered fallback only on
    open/probe failure, never mid-copy; trace is a key=value contract with
    the raw mode DWORD.
  - Observer is `blockDone(dstOff, len)` in 0001; 0004 widens it to the
    payload view. Range-list plan left to 0005; preallocation to 0003.
  - Every host script runs elevated; s15/s17 demote to the token s9's probe
    selects (UAC linked token, else SAFER basic user).
  - Siblings updated: 0003 (start/finish, merge barrier), 0004 (widened view,
    refuse compressed/EFS verify), 0005 (Endpoint wrapper, range-list plan).
