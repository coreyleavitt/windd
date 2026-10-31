## The pure spelling layer: what the operand says, before anything is opened.
## It never decides what an object is; the probe does that (RFC-0001 Endpoints).

import std/strutils
import vendor/results
import errors, wide

type
  Hint* = enum
    hkPath      ## anything else: the probe classifies the opened object
    hkDisk      ## disk:N
    hkVolume    ## vol:X, vol:{GUID}

  EndpointSpec* = object
    spelling*: string   ## as the caller wrote it
    path*: string       ## what to open
    hint*: Hint

proc isGuid(s: string): bool =
  ## {8-4-4-4-12} hex digits.
  if s.len != 38 or s[0] != '{' or s[^1] != '}': return false
  for i in 1 ..< 37:
    if i in {9, 14, 19, 24}:
      if s[i] != '-': return false
    elif s[i] notin HexDigits: return false
  true

proc refuse(msg: string): Result[EndpointSpec, Refusal] =
  err(Refusal(msg: msg))

proc isDeviceEndpoint*(spec: EndpointSpec): bool =
  ## Whether the spelling names a device rather than a file, decided from the
  ## text alone: used where an open failed and there is no handle to ask.
  ## disk:N and vol:X are devices; of the raw paths, everything in the device
  ## namespace is, except `\\?\C:\...` (a file) and `\\?\UNC\...` (a share).
  if spec.hint != hkPath: return true
  let p = spec.path
  if p.len < 4 or p[0 .. 1] != "\\\\" or p[3] != '\\': return false
  case p[2]
  of '.': true
  of '?':
    let rest = p[4 .. ^1]
    # `\\?\C:` with nothing after the colon is the volume; only `\\?\C:\...`
    # is a file.
    let drive = rest.len >= 3 and rest[0] in Letters and rest[1] == ':' and
                rest[2] == '\\'
    let unc = rest.len >= 3 and rest[0 .. 2].toLowerAscii == "unc" and
              (rest.len == 3 or rest[3] == '\\')
    not (drive or unc)
  else: false

proc splitLeaf*(spelling: string): tuple[dir, leaf: string] =
  ## The directory part (up to and including the last separator, or the drive
  ## colon of `C:name`; `.\` for a bare name) and the leaf of a path spelling.
  ## The leaf is joined to the resolved directory, so a reserved name keeps
  ## its directory instead of being re-resolved with it.
  var cut = max(spelling.rfind('\\'), spelling.rfind('/'))
  if cut < 0 and spelling.len >= 2 and spelling[0] in Letters and spelling[1] == ':':
    cut = 1
  if cut < 0: (".\\", spelling)
  else: (spelling[0 .. cut], spelling[cut + 1 .. ^1])

proc classify*(spelling: string): Result[EndpointSpec, Refusal] =
  if spelling == "-":
    return refuse("'-' (standard streams) is not supported yet (planned: RFC-0006, streams)")
  let lower = spelling.toLowerAscii

  if lower.startsWith("disk:"):
    let n = spelling[5 .. ^1]
    if n.len == 0 or n.len > 4 or not n.allCharsInSet(Digits):
      return refuse("bad disk number in '" & spelling & "' (expected disk:N, e.g. disk:0)")
    # disk:007 is disk 7: the device name carries no leading zeros.
    var digits = n
    while digits.len > 1 and digits[0] == '0': digits.delete(0 .. 0)
    return ok(EndpointSpec(spelling: spelling, path: "\\\\.\\PhysicalDrive" & digits,
                           hint: hkDisk))

  if lower.startsWith("vol:"):
    var v = spelling[4 .. ^1]
    if v.len >= 1 and v.len <= 2 and v[0] in Letters and (v.len == 1 or v[1] == ':'):
      return ok(EndpointSpec(spelling: spelling,
                             path: "\\\\.\\" & v[0].toUpperAscii & ":", hint: hkVolume))
    if isGuid(v):
      return ok(EndpointSpec(spelling: spelling, path: "\\\\?\\Volume" & v,
                             hint: hkVolume))
    return refuse("bad volume in '" & spelling &
                  "' (expected vol:X, vol:X: or vol:{GUID})")

  if spelling.len == 2 and spelling[0] in Letters and spelling[1] == ':':
    return refuse("'" & spelling & "' is a drive-relative path on Windows, not the volume; " &
                  "use vol:" & spelling[0].toUpperAscii & " for the volume")

  # Everything else is a path for the probe. GetFullPathNameW maps nul, NUL
  # and C:\nul (and, on OS builds before Windows 11, nul.txt) to \\.\nul, and
  # leaves \\.\ and \\?\ paths alone. The null-device rule is whatever the OS
  # in use maps (RFC: "any form GetFullPathNameW maps to \\.\nul").
  var full = fullPath(spelling)
  # A legacy device name (com1, con, lpt1, prn, aux), bare or after a
  # directory on the OS builds that map those too, comes back from
  # GetFullPathNameW as \\.\NAME, the device. The RFC makes it an ordinary
  # file: the name is rebuilt from its directory part and its leaf. nul stays
  # the null device, and a spelling that itself says \\.\ or // is taken as
  # typed.
  if full.ok and spelling.len > 0 and not spelling.startsWith("\\\\") and
     not spelling.startsWith("//") and
     full.path.startsWith("\\\\.\\") and full.path.toLowerAscii != "\\\\.\\nul":
    let (dir, leaf) = splitLeaf(spelling)
    let d = fullPath(dir)
    full = (d.ok, d.path & (if d.path.endsWith("\\") or d.path.endsWith("/"): "" else: "\\") & leaf,
            d.code)
  if not full.ok:
    return refuse(spelling & ": not a valid path (error " & $full.code & ")")
  let p = full.path
  if p.len >= 4 and p[0 .. 1] == "\\\\" and p[2] in {'?', '.'} and p[3] == '\\':
    ok(EndpointSpec(spelling: spelling, path: p, hint: hkPath))
  elif p.len >= 2 and p[0 .. 1] == "\\\\":
    ok(EndpointSpec(spelling: spelling, path: "\\\\?\\UNC\\" & p[2 .. ^1], hint: hkPath))
  else:
    ok(EndpointSpec(spelling: spelling, path: "\\\\?\\" & p, hint: hkPath))
