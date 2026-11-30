## RFC-0009 s5b: the seam hands back the product launcher unless a run opts in
## to the container's stand-in with `.ctlaunch.`. A fake-standing marker
## (`.limited.`, `.nodesk.`, `.needsrc.`, `.needdst.`) fakes only its own leg,
## so an elevated runner relaunches through the real ShellExecuteExW launcher.

import std/unittest
import vendor/results
import windd/[uac, faults, relaunch, role, win32own, win32types]

proc productStandIn(exe, params: string; hwnd: pointer
                   ): Result[Owned[OpenedProcess], uint32] {.nimcall, raises: [].} =
  err(1'u32)

suite "which launcher the seam hands back":
  test "no marker: the product launcher":
    armElevation(orUser, "a.bin", "b.bin")
    check chooseLauncher(productStandIn) == productStandIn

  test "a fake-standing marker alone keeps the product launcher":
    for name in ["a.limited.bin", "a.limited.needsrc.bin", "a.limited.nodesk.bin",
                 "a.slowlaunch.limited.needsrc.bin"]:
      armElevation(orUser, name, "b.bin")
      check chooseLauncher(productStandIn) == productStandIn
    armElevation(orUser, "a.bin", "b.limited.needdst.bin")
    check chooseLauncher(productStandIn) == productStandIn

  test ".ctlaunch. selects the container's stand-in, from either operand":
    armElevation(orUser, "a.limited.ctlaunch.needsrc.bin", "b.bin")
    check chooseLauncher(productStandIn) == containerLauncher
    armElevation(orUser, "a.bin", "b.ctlaunch.bin")
    check chooseLauncher(productStandIn) == containerLauncher

  test "the relaunched child's run is never armed, so never the stand-in":
    armElevation(orUser, "a.ctlaunch.bin", "b.bin")
    armElevation(orRelaunched, "a.ctlaunch.bin", "b.bin")
    check chooseLauncher(productStandIn) == productStandIn

suite "the markers are read from either operand":
  test "a need marker on the other operand's name is read: a device spelling cannot carry one":
    check emNeedSrc in parseElevation("disk:2", "out.limited.needsrc.bin")
    check emNeedDst in parseElevation("in.needdst.bin", "disk:2")
    check emNeedSrc in parseElevation("in.needsrc.bin", "disk:2")
    check emNeedDst in parseElevation("disk:2", "out.needdst.bin")

  test "no marker, no need":
    check parseElevation("disk:2", "out.bin") == {}

  test "a device source marked from the destination is a device that needs":
    armElevation(orUser, "disk:2", "out.limited.needsrc.bin")
    check markedNeed(rSrc, SideNeed(device: true, opens: true)).probeDenied
    check not markedNeed(rDst, SideNeed(device: false)).probeDenied
