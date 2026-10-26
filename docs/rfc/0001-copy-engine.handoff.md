# RFC-0001 copy engine — handoff

- **Stage:** 3 tdd (not started)   •   **Round:** architect rounds 1 and 2 done; state `ready`
- **Resume:** `/loop implement the next unimplemented RFC slice with /tdd, following the standing rules; after each slice report one progress line (e.g. "slice 4/20 done, 16 remaining"); stop when every slice is implemented`

## Before s0: environment probe (record results here)
- Docker Desktop switched to Windows containers; `docker info` OSType windows.
  As of round 2 the Windows engine pipe was absent on this machine.
- Pull `ghcr.io/coreyleavitt/nim:2.2.10-windows`; hello `nim c` in it.
- `fsutil fsinfo sectorinfo` and a NO_BUFFERING open + aligned write on the
  scratch disk and on `C:\app`. If the scratch disk refuses, escalate.
- Read-only `CreateFileW` on `\\.\PhysicalDrive0` and `\\.\C:` in the
  container, with `IOCTL_DISK_GET_LENGTH_INFO` (would allow an extra
  container-side device-read check; s8 on the host stays the gate).

## Series
- 0001 copy engine (ready); 0002 device writes, 0003 throughput, 0004
  integrity, 0005 rescue, 0006 streams/images (all seed). Each goes through
  the full flow on its own once 0001 lands.

## Slices (0001, after round 2: 20)
- [ ] s0 toolchain skeleton, --version constant
- [ ] s1 exe resources (rc, manifest, VERSIONINFO, static CRT check)
- [ ] s2 pure aligned engine over Mem/Null endpoints
- [ ] s3 walking skeleton E2E, kernel-readback unbuffered proof (property: files)
- [ ] s4 pure edges
- [ ] s5 edges E2E
- [ ] s6 endpoint classification (zero-access device probe)
- [ ] s7 host VHD fixture builder
- [ ] s8 device reads E2E (property complete)
- [ ] s9 CI host leg: windows-2025 workflow + ci_probe.ps1
- [ ] s10 operand grammar (pure)
- [ ] s11 summary
- [ ] s12 operands E2E
- [ ] s13 progress
- [ ] s14 inventory model + render (pure)
- [ ] s15 windd list (host, de-elevated token)
- [ ] s16 errors, exit 2/3
- [ ] s17 elevation hint (host, self-demoting)
- [ ] s18 interrupt (exit 4)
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
