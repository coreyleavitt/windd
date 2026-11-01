# RFC-0007 base hardening — handoff

- **Stage:** 2 architecture review   •   **Round:** 3 closed; a narrow round 4 is warranted before `/tdd`
- **Slices:** 0 of 66 done (59 before round 3; s29a, s29b, s30a, s30b, s31, s32, s33 are new). State stays `ready`.
- **Resume:** `/architect docs/rfc/0007-base-hardening.md round 4 with fable`. Scope it to what no lens has reviewed: the seven new slices, s11a1, s11a2 and the A1 sketch.
- **After that:** `/clear`, then `/loop implement the next unimplemented RFC slice with /tdd, following the standing rules; after each slice report one progress line (e.g. "slice 4/8 done, 4 remaining"); stop when every slice is implemented`, pointed at `docs/rfc/0007-base-hardening.md`.
- **Open forks:** none.

## Round 3 decisions (2026-10-31, against d54d53a)

- A stop is not an error value: unit `Stopped`, `Answer[T] = Result[T, Stopped]`, and `Setback` for the pre-copy phase. A call with three outcomes returns `Answer[Result[T, WinddError]]`. This replaces the `OwnReason` route for stops, which would have kept F100's two encodings.
- F98's "pinned by the type system" is not reachable under the Kept `method` dispatch and the No-custom-macros verdict. s32 uses a `forwardsTo` template and a behavioural test, and the property table lists the rule as test-only.
- The target-open table lands early (s31) with raw codes, and s11c3 and s17b retype it.
- `Ioctl` has an input type from s14c: `queryProperty` already passes one.
- s11c2 deliberately changes one output: an unmapped `windd list` row gets the elevation hint and carries the fallback's failures. This closes two items of https://github.com/coreyleavitt/windd/issues/1.

## Known defect in another RFC

0003 s1's gate names `tests/e2e/t_copy_file.nim`, which does not exist. Fix it when 0003 is next opened.
