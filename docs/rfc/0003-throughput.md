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
body     = "Corey, 2026-11-15, picking cost-target.A. diskspd (-Sh -si, sequential, caching off) on the same device, block size and queue depth is the reference; s2's gate fails a copy below 95% of it. The bench host carries diskspd."

[[slice]]
id    = "s0"
title = "Measurement spike: diskspd baseline vs RFC-0001 sync loop vs overlapped QD 2/4/8 at bs 64K..16M on NVMe, SATA SSD, USB 3 stick; record results in this RFC"
state = "pending"
gate  = "bench/spike.ps1"
body  = "Fixes the design before it is written: queue depth, buffer count, default bs, and whether reader/writer need separate threads. Without this table the rest of the RFC is guesswork."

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
state    = "open"
owner    = "corey"
kind     = "design"
recommendation = "io-model.B"
lean     = "One thread on a completion port, dequeuing in batches (GetQueuedCompletionStatusEx) with FILE_SKIP_COMPLETION_PORT_ON_SUCCESS and FILE_SKIP_SET_EVENT_ON_HANDLE: the engine diskspd itself runs, so the 95%-of-diskspd target compares like with like and the residual is the copy, not the completion path. At 1 MiB blocks any model keeps up; at small bs the per-completion cost decides, and a batched port beats a per-event WaitForMultipleObjects scan. Ordering is unchanged: writes are still issued in source order, which a file target needs anyway (a write past the valid data length is zero-filled and serviced synchronously). IoRing (registered buffers and handles, Windows 11 22H2+) is measured in s0 as the challenger; departing from the port needs that measurement."

[[option]]
id    = "io-model.A"
of    = "io-model"
title = "Single thread, OVERLAPPED + per-buffer events, WaitForMultipleObjects"
cost  = "64-handle wait limit caps the ring (far above any useful depth). This is the base primitive: RFC-0001 already ships it (OVERLAPPED plus a manual-reset event per record, the executor owning the wait), so this RFC adds depth, not a new model."

[[option]]
id    = "io-model.B"
of    = "io-model"
title = "Single thread, I/O completion port, batched dequeue, skip-on-success and skip-set-event"
cost  = "The executor changes from RFC-0001's per-record events to the port: each endpoint handle is associated with the port when opened, and an inline success is completed by the issuer rather than dequeued."

[[option]]
id    = "io-model.C"
of    = "io-model"
title = "Reader and writer threads, synchronous I/O, bounded ring"
cost  = "Cross-thread synchronization over the ring (threads:on is already the Nim 2 default); QD capped at 1 per side."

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
asserted. Spike s0 runs before any engine code changes:

- **Baseline:** `diskspd -b<bs> -o<qd> -t1 -w0/-w100 -Sh -si` (sequential,
  caching disabled) per device and block size, giving the device's attainable
  bandwidth.
- **Candidates:** the RFC-0001 sync loop, and an overlapped prototype at
  queue depth 2, 4 and 8.
- **Output:** a table in this RFC (device × bs × QD × MB/s) that fixes the
  default `bs`, ring depth, and `io-model`.

Io model A (OVERLAPPED plus a manual-reset event per record, the executor
owning the wait through `waitAny`) is the base primitive, shipped by RFC-0001.
An I/O completion port stays a later executor choice behind the same
`start`; it has no ordering advantage, because event completions need the same
re-ordering of writes into source order. One input for s0: NTFS performs
file-extending unbuffered writes synchronously, so a write past the current
end of a target file does not overlap however deep the queue; the spike must
measure extending and preallocated targets separately.

The pipeline itself is the standard bounded producer/consumer ring. Each
buffer is a state machine (free → reading → full → writing → free). Writes
are issued in source order, so the output stays ordered even when
completions arrive out of order.
