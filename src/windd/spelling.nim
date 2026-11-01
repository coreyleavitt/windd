## The pure spelling layer: what the operand says, before anything is opened.
## It never decides what an object is; the probe does that (RFC-0001 Endpoints).
## It resolves no path either: `classify` reads the text, the caller resolves
## an esPath operand (wide.resolve), and `qualify` builds the path to open.

import std/strutils
import vendor/results
import errors

type
  Hint* = enum
    hkPath      ## anything else: the probe classifies the opened object
    hkDisk      ## disk:N
    hkVolume    ## vol:X, vol:{GUID}

  DiskNumber* = range[0 .. 9999]    ## disk:N is at most four digits

  VolumeForm* = enum vfLetter, vfGuid

  VolumeRef* = object
    case form*: VolumeForm
    of vfLetter: letter*: char      ## upper case
    of vfGuid: guid*: string        ## "{8-4-4-4-12}", as typed

  SpecKind* = enum esPath, esDisk, esVolume

  EndpointSpec* = object
    ## What an operand says, before any path is resolved. `spelling` is as the
    ## caller wrote it; for esPath it is also the text to resolve.
    spelling*: string
    case kind*: SpecKind
    of esPath: discard
    of esDisk: disk*: DiskNumber
    of esVolume: vol*: VolumeRef

  OpenSpec* = object
    ## A spec with the path to open: `qualify`'s result.
    spelling*: string   ## as the caller wrote it
    path*: string       ## what to open
    spec*: EndpointSpec

func hint*(spec: EndpointSpec): Hint =
  ## Derived, for admit and win32device until s3b2 removes the Hint.
  case spec.kind
  of esPath: hkPath
  of esDisk: hkDisk
  of esVolume: hkVolume

func hint*(o: OpenSpec): Hint = o.spec.hint

func isGuid(s: string): bool =
  ## {8-4-4-4-12} hex digits.
  if s.len != 38 or s[0] != '{' or s[^1] != '}': return false
  for i in 1 ..< 37:
    if i in {9, 14, 19, 24}:
      if s[i] != '-': return false
    elif s[i] notin HexDigits: return false
  true

func refuse(msg: string): Result[EndpointSpec, Refusal] =
  err(Refusal(msg: msg))

func isDeviceEndpoint*(spec: OpenSpec): bool =
  ## Whether the spelling names a device rather than a file, decided from the
  ## text alone: used where an open failed and there is no handle to ask.
  ## disk:N and vol:X are devices; of the raw paths, everything in the device
  ## namespace is, except `\\?\C:\...` (a file) and `\\?\UNC\...` (a share).
  if spec.spec.kind != esPath: return true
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

func splitLeaf*(spelling: string): tuple[dir, leaf: string] =
  ## The directory part (up to and including the last separator, or the drive
  ## colon of `C:name`; `.\` for a bare name) and the leaf of a path spelling.
  ## The leaf is joined to the resolved directory, so a reserved name keeps
  ## its directory instead of being re-resolved with it.
  var cut = max(spelling.rfind('\\'), spelling.rfind('/'))
  if cut < 0 and spelling.len >= 2 and spelling[0] in Letters and spelling[1] == ':':
    cut = 1
  if cut < 0: (".\\", spelling)
  else: (spelling[0 .. cut], spelling[cut + 1 .. ^1])

func classify*(spelling: string): Result[EndpointSpec, Refusal] =
  if spelling == "-":
    return refuse("'-' (standard streams) is not supported yet (planned: RFC-0006, streams)")
  let lower = spelling.toLowerAscii

  if lower.startsWith("disk:"):
    let n = spelling[5 .. ^1]
    if n.len == 0 or n.len > 4 or not n.allCharsInSet(Digits):
      return refuse("bad disk number in '" & spelling & "' (expected disk:N, e.g. disk:0)")
    # disk:007 is disk 7: the device name carries no leading zeros. At most
    # four digits, so the number is in range.
    return ok(EndpointSpec(spelling: spelling, kind: esDisk,
                           disk: DiskNumber(parseInt(n))))

  if lower.startsWith("vol:"):
    let v = spelling[4 .. ^1]
    if v.len >= 1 and v.len <= 2 and v[0] in Letters and (v.len == 1 or v[1] == ':'):
      return ok(EndpointSpec(spelling: spelling, kind: esVolume,
                             vol: VolumeRef(form: vfLetter, letter: v[0].toUpperAscii)))
    if isGuid(v):
      return ok(EndpointSpec(spelling: spelling, kind: esVolume,
                             vol: VolumeRef(form: vfGuid, guid: v)))
    return refuse("bad volume in '" & spelling &
                  "' (expected vol:X, vol:X: or vol:{GUID})")

  if spelling.len == 2 and spelling[0] in Letters and spelling[1] == ':':
    return refuse("'" & spelling & "' is a drive-relative path on Windows, not the volume; " &
                  "use vol:" & spelling[0].toUpperAscii & " for the volume")

  # Everything else is a path for the probe, resolved by the caller.
  ok(EndpointSpec(spelling: spelling, kind: esPath))

func qualify*(spec: EndpointSpec; full: string = ""): OpenSpec =
  ## The path to open. `full` is the resolved full path (GetFullPathNameW,
  ## after the reserved-leaf rebuild) and is read only for esPath; the device
  ## spellings carry everything in the spec.
  let path = case spec.kind
    of esDisk: "\\\\.\\PhysicalDrive" & $spec.disk
    of esVolume:
      case spec.vol.form
      of vfLetter: "\\\\.\\" & spec.vol.letter & ":"
      of vfGuid: "\\\\?\\Volume" & spec.vol.guid
    of esPath:
      if full.len >= 4 and full[0 .. 1] == "\\\\" and full[2] in {'?', '.'} and
         full[3] == '\\':
        full
      elif full.len >= 2 and full[0 .. 1] == "\\\\":
        "\\\\?\\UNC\\" & full[2 .. ^1]
      else:
        "\\\\?\\" & full
  OpenSpec(spelling: spec.spelling, path: path, spec: spec)
