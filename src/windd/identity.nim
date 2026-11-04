## Which data an endpoint is, independent of how it was spelled (RFC-0001
## "Same file and overlap"). Pure: the probe supplies the values, the planner
## decides on them.

include "warnings.inc"
include "strict.inc"

import std/strutils

{.push raises: [], tags: [], noSideEffect.}

type
  IdSource* = enum
    idFileId = "fileid"  ## FileIdInfo: 64-bit volume serial and 128-bit id
    idIndex = "index"    ## GetFileInformationByHandle: 32-bit serial and 64-bit index (FAT, exFAT)

  FileIdentity* = object
    ## The volume serial and file id, plus the stream, so `f` and `f:s`
    ## differ although they share a file id. An index-sourced id is the
    ## 64-bit index zero-extended into `fileId`, the serial likewise.
    volume*: uint64
    fileId*: array[16, uint8]
    stream*: string          # lowercase; empty for the default data stream
    source*: IdSource

  IdKind* = enum
    idNotApplicable   ## a device or nul: there is no file to be the same as
    idUnverifiable    ## a file whose identity no query could establish
    idKnown

  Identity* = object
    ## What an endpoint can say about which data it is. The first kind is the
    ## default value, so an endpoint that is not a file needs no assignment.
    case kind*: IdKind
    of idNotApplicable, idUnverifiable: discard
    of idKnown: file*: FileIdentity

func streamOf*(finalName: string): string =
  ## The alternate data stream a name selects, lowercase; empty for the default
  ## stream. FileNameInformation spells it `\dir\f:s:$DATA`, and no filesystem
  ## path component can contain a colon.
  let colon = finalName.find(':')
  if colon < 0: return ""
  result = finalName[colon + 1 .. ^1]
  if result.endsWith(":$DATA"): result.setLen(result.len - 6)
  result = result.toLowerAscii

func indexIdentity*(volumeSerial, indexLow, indexHigh: uint32;
                    stream: string): FileIdentity =
  ## The 32-bit serial and 64-bit index of GetFileInformationByHandle (FAT and
  ## exFAT have no FileIdInfo), zero-extended into the 128-bit id.
  result = FileIdentity(volume: uint64(volumeSerial), stream: stream, source: idIndex)
  for i in 0 ..< 4:
    result.fileId[i] = uint8(indexLow shr (8 * i))
    result.fileId[4 + i] = uint8(indexHigh shr (8 * i))

func known*(f: FileIdentity): Identity = Identity(kind: idKnown, file: f)

func unverifiable*(): Identity = Identity(kind: idUnverifiable)

func sourceName*(i: Identity): string =
  ## The trace's `id=` value: where the identity came from. An identity that
  ## is not known has no source, so this wrapper stays for the "none" word.
  case i.kind
  of idKnown: $i.file.source
  of idNotApplicable, idUnverifiable: "none"

func sameFile*(a, b: FileIdentity): bool =
  ## The common denominator of the two providers. Two ids of one source are
  ## equal exactly. Across sources (one file reached through providers that
  ## answer differently) only what both can say is compared: the low 32 bits
  ## of the volume serial, and the 64-bit index against the 128-bit id, which
  ## must be that index zero-extended (the NTFS file id is the zero-extended
  ## file reference).
  if a.stream != b.stream: return false
  if a.source == b.source:
    return a.volume == b.volume and a.fileId == b.fileId
  if (a.volume and 0xFFFFFFFF'u64) != (b.volume and 0xFFFFFFFF'u64): return false
  let wide = if a.source == idFileId: a else: b
  let narrow = if a.source == idFileId: b else: a
  for i in 0 ..< 8:
    if wide.fileId[i] != narrow.fileId[i]: return false
  for i in 8 ..< 16:
    if wide.fileId[i] != 0: return false
  true

func sameIdentity*(a, b: Identity): bool =
  ## Both are known and name one file; a device or nul is never the same file.
  ## Nested cases, not an `and` chain: strictCaseObjects proves a variant field
  ## only under the branch that guards it (RFC-0007 fact h).
  case a.kind
  of idKnown:
    case b.kind
    of idKnown: sameFile(a.file, b.file)
    else: false
  else: false
