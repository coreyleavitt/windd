## Where a file's NT path says it lives, when that is a network share that
## may be this machine's own (RFC-0002 s3b). Pure: win32place.nim makes the
## calls and asks this module what the strings mean.
##
## A source opened over loopback SMB (`\\127.0.0.1\share\f`) is a file on a
## local volume that the redirector hides behind `\Device\Mup`. Matched by that
## device it would never meet the target's volume, and the write would fail
## busy at the lock instead of being refused as a source on the target. So the
## name is split into server, share and rest; a loopback server's share is
## resolved to the local path it exports, and the place is read from that.

include "warnings.inc"
include "strict.inc"

import std/[options, strutils]

{.push raises: [], tags: [], noSideEffect.}

type
  UncTarget* = object
    ## An NT path through the network redirector.
    server*, share*: string
    rest*: string          ## below the share, without a leading backslash

func segmentsAfter(nt, prefix: string): Option[seq[string]] =
  ## The backslash-separated segments of `nt` after a device `prefix` (compared
  ## without case, ending in a backslash); none when `nt` is not under it.
  if nt.len <= prefix.len or cmpIgnoreCase(nt[0 ..< prefix.len], prefix) != 0:
    return none(seq[string])
  some(nt[prefix.len .. ^1].split('\\'))

func uncOfNtPath*(nt: string): Option[UncTarget] =
  ## `\Device\Mup\server\share\a\b` (what GetFinalPathNameByHandleW gives) and
  ## `\Device\Mup\;LanmanRedirector\;X:0000000000012345\server\share\a\b` (the
  ## redirector's own spelling, with its session segments) are both
  ## server `server`, share `share`, rest `a\b`. None for any other path, and
  ## for one with no share in it.
  var segs = segmentsAfter(nt, "\\Device\\Mup\\")
  if segs.isNone: segs = segmentsAfter(nt, "\\Device\\LanmanRedirector\\")
  if segs.isNone: return none(UncTarget)
  var at = 0
  while at < segs.get.len and segs.get[at].startsWith(';'): inc at   # `;LanmanRedirector`, `;X:id`
  if segs.get.len - at < 2 or segs.get[at].len == 0 or segs.get[at + 1].len == 0:
    return none(UncTarget)
  some(UncTarget(server: segs.get[at], share: segs.get[at + 1],
                 rest: segs.get[at + 2 .. ^1].join("\\")))

func isDottedLoopback(s: string): bool =
  ## `127.a.b.c`: the IPv4 loopback block.
  let parts = s.split('.')
  if parts.len != 4 or parts[0] != "127": return false
  for p in parts[1 .. 3]:
    if p.len == 0 or p.len > 3 or not p.allCharsInSet(Digits): return false
    var v = 0
    for c in p: v = v * 10 + (ord(c) - ord('0'))
    if v > 255: return false
  true

func nameCount*(succeeded: bool; n, cap: int): int =
  ## The count `readWide` reads from GetComputerNameExW, whose `n` is the
  ## characters copied (without the NUL) on success and, on ERROR_MORE_DATA, the
  ## size needed with the NUL. A success is below the buffer's capacity; a failure
  ## that names a size beyond the capacity is "did not fit", which grows the
  ## buffer; any other failure is 0, the failure `readWide` stops on.
  if succeeded: n
  elif n > cap: n
  else: 0

func isLoopbackServer*(server: string; computers: openArray[string]): bool =
  ## Whether a UNC server name is this machine: `localhost`, `.`, an address in
  ## 127.0.0.0/8, the IPv6 loopback in its UNC spelling (`--1.ipv6-literal.net`)
  ## or one of `computers` (the machine's own names, the DNS host name and the
  ## NetBIOS one, as the system gives them; bare or with a DNS suffix). A name
  ## that merely resolves to a local address is not recognised: its lock fails
  ## busy, as any other source it could not place does.
  let s = server.toLowerAscii
  if s.len == 0: return false
  if s == "localhost" or s == "." or s == "--1.ipv6-literal.net": return true
  if isDottedLoopback(s): return true
  for name in computers:
    let c = name.toLowerAscii
    if c.len > 0 and (s == c or s.startsWith(c & ".")): return true
  false

func localPathOf*(sharePath, rest: string): string =
  ## The local path of `rest` below a share exported from `sharePath` (`D:\data`,
  ## or a root, `D:\`).
  if rest.len == 0: return sharePath
  var base = sharePath
  base.removeSuffix('\\')
  base & "\\" & rest
