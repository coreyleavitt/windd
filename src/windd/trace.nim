## WINDD_TRACE: one key=value line per event, appended to the named file.
## The keys and their order are a contract that tests parse (RFC-0001 Trace).

import std/[os, strutils]
import errors

proc hex8(v: uint32): string = "0x" & toHex(BiggestInt(v), 8)

proc openLine*(role: Role; endpoint: string; unit: int; mode, attrs: uint32): string =
  ## `buffered` is the constant 0 until a buffered fallback exists (s19).
  "open role=" & (if role == rSrc: "src" else: "dst") & " endpoint=" & endpoint &
    " kind=file unit=" & $unit & " mode=" & hex8(mode) & " attrs=" & hex8(attrs) &
    " buffered=0"

proc xferLine*(size: int): string = "xfer size=" & $size

proc trace*(line: string) =
  let path = getEnv("WINDD_TRACE")
  if path.len == 0: return
  var f: File
  if open(f, path, fmAppend):
    f.writeLine line
    f.close()
