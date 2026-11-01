## WINDD_TRACE: one key=value line per event. The keys and their order are a
## contract that tests parse (RFC-0001 Trace).
##
## The formatters are pure. tracewriter.nim is the one place that writes: the
## CLI makes a `Tracer` per run and every event goes through it.

include "warnings.inc"
include "strict.inc"

import std/[options, strutils]
import errors, openinfo, probetypes

{.push raises: [], tags: [].}

proc hex8(v: uint32): string = "0x" & toHex(BiggestInt(v), 8)

proc roleName(role: Role): string = (if role == rSrc: "src" else: "dst")

proc probeLine*(role: Role; p: Probed): string =
  ## Always precedes the `open` line of the same role.
  let kind = case p.kind
    of okFile: "file"
    of okDirectory: "directory"
    of okStorageDevice: "device"
    of okNull: "null"
    of okPipe: "pipe"
    of okCharDevice: "char"
    of okAbsent: "absent"
  "probe role=" & roleName(role) & " kind=" & kind & " devtype=0x" &
    toHex(BiggestInt(p.deviceType), 2)

proc openLine*(i: OpenInfo): string =
  ## `buffered` is 1 for a handle opened without FILE_FLAG_NO_BUFFERING (s19).
  ## `id` names where the identity came from: fileid, index or none.
  ## `evidence` (device endpoints only) names the signal that decided the
  ## device kind; it is the last key, absent on file and nul lines.
  "open role=" & roleName(i.role) & " endpoint=" & i.spelling &
    " kind=" & $i.kind & " unit=" & $i.geo.unit & " maxxfer=" & $i.geo.maxTransfer &
    " mode=" & hex8(i.mode) & " attrs=" & hex8(i.attrs) &
    " buffered=" & (if i.buffered: "1" else: "0") & " id=" & sourceName(i.identity) &
    (if i.evidence.isSome: " evidence=" & $i.evidence.get else: "")

proc xferLine*(size: int): string = "xfer size=" & $size

proc flushLine*(role: Role): string = "flush role=" & roleName(role)
