+++
type       = "rfc"
id         = "0005"
title      = "RFC-0005 — Rescue reads: conv=noerror,sync and bad-sector maps"
state      = "seed"
profile    = "rfc-flow@6"
wiring     = "unproven"
review     = "unreviewed"
size       = "m"
value      = "med"
blocked_by = ["0001", "0003", "0007"]

[[slice]]
id    = "s1"
title = "Fault-injecting source seam + conv=noerror,sync: a failed block is retried sector by sector, unreadable sectors are zero-filled, output stays full size and offsets stay aligned"
state = "pending"
gate  = "tests/unit/t_rescue.nim"
body  = "The seam is a test-only Source implementation that fails configured sector ranges with ERROR_CRC; compiled out of release builds. Real bad media is not available for CI. RFC-0007 deferred its fault site table here: parametric faults (a range, a code, a count) give `sites: array[Fault, set[Site]]` a consumer and a counting hook, so the table lands with this slice, with a unit test that every site has a consumer."

[[slice]]
id    = "s2"
title = "Map file: record finished / bad / untried ranges, written atomically as the copy runs"
state = "pending"
gate  = "tests/unit/t_mapfile.nim"

[[slice]]
id    = "s3"
title = "Resume from a map file: a second run copies only untried and bad ranges, with configurable retry passes"
state = "pending"
gate  = "tests/e2e/t_rescue_resume.nim"

[[slice]]
id    = "s4"
title = "Rescue phases per ddrescue: fast pass skipping around errors, then trim, then scrape, then retry"
state = "pending"
gate  = "tests/unit/t_rescue.nim"

[[slice]]
id    = "s5"
title = "Fuzz the map file parser: a damaged or foreign map is read or refused, never crashed on"
state = "pending"
gate  = "tests/unit/t_mapfile.nim"
body  = "Decided by Corey, 2026-11-02, using the nelli harness from RFC-0002 s0b. Map files can come from other tools or be damaged. Long runs stay outside the gate; the gate replays the saved corpus."

[[item]]
id       = "mapfile-format"
title    = "Map file format: GNU ddrescue's, or our own?"
question = "Should windd read and write GNU ddrescue's mapfile format, or define its own?"
state    = "open"
owner    = "corey"
kind     = "schema"
recommendation = "mapfile-format.A"
lean     = "ddrescue's format is documented, plain text, and supported by ddrescueview and other tools. Interoperating with it costs nothing, while inventing a format strands users' maps."

[[option]]
id    = "mapfile-format.A"
of    = "mapfile-format"
title = "GNU ddrescue mapfile, read and write"
cost  = "Its status characters ('?', '*', '/', '-', '+') constrain the state model to ddrescue's phases."

[[option]]
id    = "mapfile-format.B"
of    = "mapfile-format"
title = "Own format (for example, JSON)"
cost  = "No interop; another format to version."
+++

# RFC-0005 — Rescue reads: conv=noerror,sync and bad-sector maps

**Depends on:** RFC-0001 (engine, device sources) and RFC-0003 (the executor). A read error
is re-issued as
`len / unit` sector reads by a policy on the pipeline's error latch (RFC-0003 D-error-key), not by an Endpoint `finish`, which never waits (RFC-0003 D-settle). Resume widens RFC-0001's
single-range `plan` to a list of ranges.
This is more than widening the plan: `CopyPlan` is one contiguous extent, and the
engine's confirmed-prefix invariant (exit 3 and 4 leave the target exactly the
confirmed prefix) depends on that. Resume must define what is confirmed across
several ranges (RFC-0001 review, F49).

## Summary

Imaging a failing disk is a core dd use case, and the one where a naive
implementation does the most harm by hammering bad areas before the good
data is safe. windd implements dd's `conv=noerror,sync` semantics correctly
at sector granularity and adds a persistent map, so a rescue can be resumed
and refined.

## Load-bearing property

**Given a source with unreadable sectors, windd produces a full-size image in
which every readable sector is correct and every unreadable sector is
zero-filled, plus a map that records exactly which ranges are bad.**

A rescue runs RFC-0003's executor at queue depth 1 per side (one executor; depth is
its parameter, RFC-0003 D-one-executor and D-depth-one): overlapping
reads on failing media multiply the retries the drive firmware performs.

## Method

The algorithm follows GNU ddrescue's documented phases (copying, trimming,
scraping, retrying; see the GNU ddrescue manual, "Algorithm"). Large reads
proceed until an error, the failing block is skipped and marked, and only
after the readable area is secured does windd return to trim and scrape the
edges of bad areas sector by sector. Departures from that method must be
justified with a measurement recorded here.
