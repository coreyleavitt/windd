## F6, F8: the identity model and the planner's same-file decision. Pure.

import std/[options, strutils, unittest]
import vendor/results
import windd/[endpoint, plan, refusal]
import ../support/window

proc fid(lo: uint64; hi: uint64 = 0): array[16, uint8] =
  for i in 0 ..< 8:
    result[i] = uint8(lo shr (8 * i))
    result[8 + i] = uint8(hi shr (8 * i))

proc ident(source: IdSource; serial: uint64; lo: uint64; hi: uint64 = 0;
           stream = ""): FileIdentity =
  FileIdentity(volume: serial, fileId: fid(lo, hi), stream: stream, source: source)

const
  wideSerial = 0x1122334455667788'u64   # FileIdInfo: 64-bit serial
  narrowSerial = 0x55667788'u64         # the same volume through the BY_HANDLE query

suite "sameFile":
  test "equal ids of one source are the same file":
    check sameFile(ident(idFileId, wideSerial, 42, 7), ident(idFileId, wideSerial, 42, 7))
    check sameFile(ident(idIndex, narrowSerial, 42), ident(idIndex, narrowSerial, 42))

  test "ids of one source differing anywhere are different files":
    check not sameFile(ident(idFileId, wideSerial, 42, 7), ident(idFileId, wideSerial, 42, 8))
    check not sameFile(ident(idFileId, wideSerial, 42), ident(idFileId, wideSerial, 43))
    check not sameFile(ident(idFileId, wideSerial, 42), ident(idFileId, wideSerial + 1, 42))
    check not sameFile(ident(idIndex, narrowSerial, 42), ident(idIndex, narrowSerial + 1, 42))

  test "the stream is part of the identity, in every source pairing":
    check not sameFile(ident(idFileId, wideSerial, 42), ident(idFileId, wideSerial, 42, stream = "s"))
    check not sameFile(ident(idFileId, wideSerial, 42), ident(idIndex, narrowSerial, 42, stream = "s"))
    check sameFile(ident(idFileId, wideSerial, 42, stream = "s"),
                   ident(idIndex, narrowSerial, 42, stream = "s"))

  test "mixed sources: the low serial bits and the zero-extended index decide":
    let wide = ident(idFileId, wideSerial, 0x0123456789ABCDEF'u64)
    let narrow = ident(idIndex, narrowSerial, 0x0123456789ABCDEF'u64)
    check sameFile(wide, narrow)
    check sameFile(narrow, wide)       # symmetric

  test "mixed sources: different low serial bits are different files":
    let wide = ident(idFileId, wideSerial, 42)
    check not sameFile(wide, ident(idIndex, narrowSerial + 1, 42))
    check not sameFile(ident(idIndex, narrowSerial + 1, 42), wide)

  test "mixed sources: a different index is a different file":
    check not sameFile(ident(idFileId, wideSerial, 42), ident(idIndex, narrowSerial, 43))

  test "mixed sources: a FileId with a nonzero upper half is not a zero-extended index":
    let wide = ident(idFileId, wideSerial, 42, hi = 1)
    check not sameFile(wide, ident(idIndex, narrowSerial, 42))
    check not sameFile(ident(idIndex, narrowSerial, 42), wide)

proc side(identity: Identity; caps = {cRead, cWrite, cResize}): EndpointInfo =
  EndpointInfo(geo: Geometry(length: knownExtent(4096), unit: Unit(512), maxTransfer: unlimited),
               caps: caps, identity: identity)

proc refusal(r: Result[CopyPlan, Refusal]): string =
  doAssert r.isErr, "planned"
  render(r.error, spelled("S", "D"))

suite "the planner decides every identity refusal":
  let a = known(ident(idFileId, wideSerial, 42))
  let b = known(ident(idFileId, wideSerial, 43))

  test "the same file is refused without notrunc":
    let r = plan(PlanRequest(transferSize: anyTransfer), side(a), side(a))
    check r.isErr
    check "the same file" in refusal(r)

  test "one file reached through two providers is refused (F6)":
    let viaIndex = known(ident(idIndex, narrowSerial, 42))
    check plan(PlanRequest(transferSize: anyTransfer), side(a), side(viaIndex)).isErr
    check plan(PlanRequest(transferSize: anyTransfer), side(viaIndex), side(a)).isErr

  test "different files, and a mixed pair that must not match, are planned":
    check plan(PlanRequest(transferSize: anyTransfer), side(a), side(b)).isOk
    check plan(PlanRequest(transferSize: anyTransfer), side(a), side(known(ident(idIndex, narrowSerial + 1, 42)))).isOk
    check plan(PlanRequest(transferSize: anyTransfer), side(known(ident(idFileId, wideSerial, 42, hi = 1))),
               side(known(ident(idIndex, narrowSerial, 42)))).isOk

  test "notrunc allows the same file unless the target is ahead of the source":
    check plan(PlanRequest(eof: eofKeep, transferSize: anyTransfer), side(a), side(a)).isOk
    check "overlap" in refusal(plan(PlanRequest(dstOff: Pos[rDst](512), eof: eofKeep, transferSize: anyTransfer), side(a), side(a)))

  test "a device or nul is never the same file":
    check plan(PlanRequest(transferSize: anyTransfer), side(Identity()), side(a)).isOk
    check plan(PlanRequest(transferSize: anyTransfer), side(a), side(Identity())).isOk
    check plan(PlanRequest(transferSize: anyTransfer), side(Identity()), side(Identity())).isOk

  test "an unverifiable file side is refused, naming its role":
    let u = unverifiable()
    let rs = plan(PlanRequest(transferSize: anyTransfer), side(u), side(b))
    check "identity could not be established" in refusal(rs)
    check refusal(rs).endsWith(": S")
    let rd = plan(PlanRequest(transferSize: anyTransfer), side(a), side(u))
    check "identity could not be established" in refusal(rd)
    check refusal(rd).endsWith(": D")

  test "an unverifiable side is refused before any other refusal":
    let r = plan(PlanRequest(transferSize: anyTransfer), side(unverifiable(), caps = {}), side(b))
    check "identity could not be established" in refusal(r)

  test "trace names the source of the identity":
    check sourceName(a) == "fileid"
    check sourceName(known(ident(idIndex, narrowSerial, 1))) == "index"
    check sourceName(unverifiable()) == "none"
    check sourceName(Identity()) == "none"

suite "streamOf (the stream a FileNameInformation name selects)":
  test "the default stream is empty":
    check streamOf(r"\dir\f.txt") == ""
    check streamOf(r"\dir\f.txt::$DATA") == ""

  test "a named stream is lowercase, without the type suffix":
    check streamOf(r"\dir\f.txt:Backup:$DATA") == "backup"
    check streamOf(r"\dir\f.txt:Backup") == "backup"

suite "indexIdentity (the BY_HANDLE query, zero-extended)":
  test "serial and index are zero-extended into the 128-bit id":
    let i = indexIdentity(0x55667788'u32, 0x89ABCDEF'u32, 0x01234567'u32, "s")
    check i.source == idIndex
    check i.volume == 0x55667788'u64
    check i.stream == "s"
    check i.fileId[0 ..< 8] == @[0xEF'u8, 0xCD, 0xAB, 0x89, 0x67, 0x45, 0x23, 0x01]
    for k in 8 ..< 16: check i.fileId[k] == 0

  test "it matches the same file reached through FileIdInfo":
    let narrow = indexIdentity(0x55667788'u32, 0x89ABCDEF'u32, 0x01234567'u32, "")
    check sameFile(narrow, ident(idFileId, wideSerial, 0x0123456789ABCDEF'u64))
