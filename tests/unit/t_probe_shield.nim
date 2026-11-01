## RFC-0007 s30b (F97): the write probe runs inside the shield and the read probe
## does not. The write probe writes a unit of zeros and restores the empty
## target (setEof 0) as one step a stop must not cut, so the shield lasts for
## all of it; reading writes nothing, so a stop may end it. `refuseProbe` runs
## inside the probe's step, so a hook that closes over the test's own signal
## sees the region's extent from within.
##
## The write probe runs on an empty or absent target; a target with data takes
## the read probe and no shield, as does any source with data.

import std/[os, unittest]
import vendor/results
import windd/[admit, endpoint, probe, probetypes, stop, win32file]
import ../support/[scratch, teststop]

proc fresh(name: string): string =
  scratchDir("windd-s30b", name)

proc pinOf(path: string): TargetPin =
  let p = probe(path, rDst, noStop())
  doAssert p.isOk
  admitTarget(path, p.get).get.pin


suite "the probe's shield (F97)":
  test "the write probe of an absent target runs shielded":
    let path = fresh("absent") / "t.bin"
    let ts = newTestStop()
    var seen: seq[bool]
    var hooks = realHooks()
    hooks.refuseProbe = proc (spelling: string): uint32 =
      seen.add ts.sig.isShielded
      0'u32
    let r = openTargetFile(path, path, pinOf(path), ts.sig, hooks = hooks)
    check r.isOk
    check seen == @[true]
    check not ts.sig.isShielded            # the shield ends with the probe

  test "the write probe of an empty target runs shielded":
    let path = fresh("empty") / "t.bin"
    writeFile(path, "")
    let ts = newTestStop()
    var seen: seq[bool]
    var hooks = realHooks()
    hooks.refuseProbe = proc (spelling: string): uint32 =
      seen.add ts.sig.isShielded
      0'u32
    let r = openTargetFile(path, path, pinOf(path), ts.sig, hooks = hooks)
    check r.isOk
    check seen == @[true]

  test "the read probe of a source with data is not shielded":
    let path = fresh("source") / "s.bin"
    writeFile(path, "DATA")
    let ts = newTestStop()
    var seen: seq[bool]
    var hooks = realHooks()
    hooks.refuseProbe = proc (spelling: string): uint32 =
      seen.add ts.sig.isShielded
      0'u32
    let r = openSourceFile(path, path, ts.sig, hooks = hooks)
    check r.isOk
    check seen == @[false]

  test "the read probe of a target with data is not shielded":
    let path = fresh("data") / "t.bin"
    writeFile(path, "DATA")
    let ts = newTestStop()
    var seen: seq[bool]
    var hooks = realHooks()
    hooks.refuseProbe = proc (spelling: string): uint32 =
      seen.add ts.sig.isShielded
      0'u32
    let r = openTargetFile(path, path, pinOf(path), ts.sig,
                           hooks = hooks)
    check r.isOk
    check seen == @[false]
