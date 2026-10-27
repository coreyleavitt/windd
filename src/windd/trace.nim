## WINDD_TRACE: one key=value line per event, appended to the named file.
## The keys and their order are a contract that tests parse (RFC-0001 Trace).

import std/[options, os, strutils]
import endpoint, errors, probe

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

proc openLine*(role: Role; endpoint, kind: string; unit, maxXfer: int;
                  mode, attrs: uint32;
                  identity = none(FileIdentity); buffered = false;
                  evidence = ""): string =
  ## `buffered` is 1 for a handle opened without FILE_FLAG_NO_BUFFERING (s19).
  ## `id` names where the identity came from: fileid, index or none.
  ## `evidence` (device endpoints only, empty otherwise) names the signal that
  ## decided the device kind; it is the last key, absent on file and nul lines.
  let idSource = if identity.isNone: "none"
                 else: (case identity.get.source
                        of idFileId: "fileid"
                        of idIndex: "index"
                        of idNone: "none")
  "open role=" & roleName(role) & " endpoint=" & endpoint &
    " kind=" & kind & " unit=" & $unit & " maxxfer=" & $maxXfer & " mode=" & hex8(mode) & " attrs=" & hex8(attrs) &
    " buffered=" & (if buffered: "1" else: "0") & " id=" & idSource &
    (if evidence.len > 0: " evidence=" & evidence else: "")

proc xferLine*(size: int): string = "xfer size=" & $size

proc trace*(line: string) =
  let path = getEnv("WINDD_TRACE")
  if path.len == 0: return
  var f: File
  if open(f, path, fmAppend):
    f.writeLine line
    f.close()

proc flushLine*(role: Role): string = "flush role=" & roleName(role)
