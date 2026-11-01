## s11c2 gate, the producer half: the volume fallback's own failures reach the
## unmapped row, and the row carries the elevation hint on an access denial.
## Everything here goes through the real calls: a disk, a link and a volume the
## machine does not have fail in the kernel, not in a stub. Only the token's
## answer is supplied, because the container's is elevated.

import std/[strutils, unittest]
import vendor/results
import windd/[errors, inventory, win32error, win32inventory]

proc notElevated(): bool {.raises: [].} = false
proc isElevated(): bool {.raises: [].} = true

const
  missingVolume = "\\\\?\\Volume{00000000-0000-0000-0000-000000000000}\\"
  denied = "opening volume: Access is denied (error 5)"

proc readTables(disks: seq[int]): Partitions =
  result = proc (): PartitionTable = partitionTable(disks)

suite "the fallback keeps what it could not read":
  test "a disk that cannot be opened is a failure, not a skipped disk":
    let t = partitionTable([9999])
    check t.parts.len == 0
    check t.failures.len == 1
    check reason(t.failures[0]).startsWith("opening PhysicalDrive9999: ")
    check t.failures[0].cause.isWin32(errFileNotFound)

  test "failures come in disk order, whatever order the disks were given":
    let t = partitionTable([9998, 9997])
    check t.failures.len == 2
    check reason(t.failures[0]).startsWith("opening PhysicalDrive9997: ")
    check reason(t.failures[1]).startsWith("opening PhysicalDrive9998: ")

  test "a name that is not a link at all is a failure with an Nt cause":
    let r = symbolicLinkTarget("\\Device")
    check r.isErr
    check r.error.cause.origin == oNt

  test "a link that does not exist is absent, not a failure":
    check symbolicLinkTarget("\\Device\\Harddisk9999\\Partition1").get == ""

  test "a DOS device that does not exist is absent, not a failure":
    check dosDeviceTarget("Volume{00000000-0000-0000-0000-000000000000}").get == ""

suite "an unmapped row says why the fallback gave up":
  test "the open's failure, then the fallback's, in disk order, then the hint":
    let row = mapRefused(missingVolume, win32Cause(errAccessDenied, "Access is denied"),
                         readTables(@[9998, 9997]), notElevated)
    check row.extents.len == 0
    let t = partitionTable([9997, 9998])
    check row.problem == denied & "; " & reason(t.failures[0]) & "; " &
      reason(t.failures[1]) & "; " & elevationHint

  test "a refused open with a clean fallback still says how to map it":
    let row = mapRefused(missingVolume, win32Cause(errAccessDenied, "Access is denied"),
                         readTables(@[]), notElevated)
    check row.problem == denied & "; " & elevationHint

  test "an elevated token gets no hint":
    let row = mapRefused(missingVolume, win32Cause(errAccessDenied, "Access is denied"),
                         readTables(@[]), isElevated)
    check row.problem == denied

  test "a refusal that is not a denial gets no hint under any token":
    let row = mapRefused(missingVolume, win32Cause(Win32Code(21), "The device is not ready"),
                         readTables(@[]), notElevated)
    check row.problem == "opening volume: The device is not ready (error 21)"

  test "a disk that could not be read does not blame the volume open alone":
    let row = mapRefused(missingVolume, win32Cause(Win32Code(21), "The device is not ready"),
                         readTables(@[9999]), isElevated)
    check row.problem.startsWith("opening volume: The device is not ready (error 21); " &
                                 "opening PhysicalDrive9999: ")
