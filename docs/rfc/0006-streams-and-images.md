+++
type       = "rfc"
id         = "0006"
title      = "RFC-0006 \u2014 Streams and image formats: stdio, compressed images, sparse output"
state      = "seed"
profile    = "rfc-flow@6"
wiring     = "unproven"
review     = "unreviewed"
size       = "m"
value      = "med"
blocked_by = ["0001", "0007"]

[[slice]]
id    = "s1"
title = "if=- / of=- : stdin and stdout endpoints in binary mode, unknown total length handled by progress and summary"
state = "pending"
gate  = "tests/e2e/t_stdio.nim"
body  = "Takes over from RFC-0007 (moved out of its extent slice, which keeps only the producers that exist today): `Extent.exUnknown`, `AccessPattern` (random | sequential), plan() refusing skip/seek on a sequential endpoint, and progress and summary taking an optional total at their boundary."

[[slice]]
id    = "s2"
title = "Compressed sources: .gz, .xz and .zst images decompressed on the fly, selected by magic bytes rather than extension"
state = "pending"
gate  = "tests/e2e/t_compressed.nim"

[[slice]]
id    = "s3"
title = "conv=sparse: all-zero output blocks become holes on NTFS file targets (FSCTL_SET_SPARSE + seek past)"
state = "pending"
gate  = "tests/e2e/t_sparse.nim"

[[slice]]
id    = "s4"
title = "Fuzz compressed image handling: windd's wrapper and its handling of decoder errors"
state = "pending"
gate  = "tests/e2e/t_compressed.nim"
body  = "Decided by Corey, 2026-11-02, using the nelli harness from RFC-0002 s0b. This is windd's first truly untrusted input. The target is windd's own code around the decoders, not the decoders themselves. Long runs stay outside the gate; the gate replays the saved corpus."

[[item]]
id       = "codec-linkage"
title    = "How are zlib, liblzma and zstd linked?"
question = "Should the decompressors be statically linked into windd.exe from vendored sources, or loaded at runtime only when a compressed image is opened?"
state    = "open"
owner    = "corey"
kind     = "design"
recommendation = "codec-linkage.A"
lean     = "A single self-contained exe is the main advantage over the alternatives; the three decoders add a few hundred KB, and runtime loading would make 'it works' depend on what DLLs happen to be on PATH."

[[option]]
id    = "codec-linkage.A"
of    = "codec-linkage"
title = "Static, vendored sources built in the container"
cost  = "Binary grows by several hundred KB; vendored code to keep patched."

[[option]]
id    = "codec-linkage.B"
of    = "codec-linkage"
title = "Runtime-loaded DLLs, error when absent"
cost  = "Feature availability depends on the host; DLL search-order hijack surface."
+++

# RFC-0006 — Streams and image formats: stdio, compressed images, sparse output

**Depends on:** RFC-0001 (engine and endpoint model)

## Summary

Most images in practice are distributed compressed (Raspberry Pi OS `.img.xz`,
many distributions' `.img.zst`), and dd is routinely used in pipelines. This
RFC adds stdin and stdout endpoints, on-the-fly decompression of compressed
sources, and sparse output, so imaging a mostly empty disk to a file does not
allocate its full size.

## Load-bearing property

**`windd if=image.img.xz of=\\.\PhysicalDriveN` (and file targets) writes
exactly the decompressed bytes, without a temporary file, selecting the
decoder from the stream's magic bytes.**

Device targets depend on RFC-0002; file targets are testable with RFC-0001
alone, so slices s1–s3 do not wait on 0002.
