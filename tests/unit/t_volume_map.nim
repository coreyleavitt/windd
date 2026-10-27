## s15: mapping a volume to its disk without opening the volume. When the
## volume device refuses the open (its security descriptor grants the caller
## nothing: the volumes of a VHD an administrator attached carry the image
## file's ACL), the object namespace still says where it is: the volume's
## `\??\Volume{GUID}` link names its device object, and each partition's
## `\Device\HarddiskN\PartitionM` link names the device object of the volume
## on it. The join and the names are pure; the producer reads the links and
## the partition layout.

import std/unittest
import windd/inventory

const
  guidA = "{11111111-2222-3333-4444-555555555555}"

proc part(disk, number: int; off, len: int64; device: string): PartitionEntry =
  PartitionEntry(disk: disk, number: number, off: off, len: len, device: device)

suite "names":
  test "the partition link of partition M on disk N":
    check partitionLinkName(3, 1) == "\\Device\\Harddisk3\\Partition1"
    check partitionLinkName(0, 12) == "\\Device\\Harddisk0\\Partition12"

  test "the \\??\\ name of a volume, from the FindFirstVolume form or the bare device name":
    check volumeLinkName("\\\\?\\Volume" & guidA & "\\") == "Volume" & guidA
    check volumeLinkName("\\\\?\\Volume" & guidA) == "Volume" & guidA

suite "extents by partition":
  let parts = @[
    part(3, 1, 65536, 65994752, "\\Device\\HarddiskVolume5"),
    part(0, 1, 1048576, 209715200, "\\Device\\HarddiskVolume1"),
    part(0, 2, 210763776, 16777216, "\\Device\\HarddiskVolume2"),
    part(0, 3, 227540992, 1023137546240, "\\Device\\HarddiskVolume3"),
    part(1, 0, 0, 0, ""),                                   # an MBR extended container: no link
    part(1, 5, 1048576, 4096, "")]                          # a link that could not be read

  test "a basic volume is the one partition whose link names its device":
    check extentsByPartition("\\Device\\HarddiskVolume5", parts) ==
      @[(disk: 3, off: 65536'i64, len: 65994752'i64)]
    check extentsByPartition("\\Device\\HarddiskVolume3", parts) ==
      @[(disk: 0, off: 227540992'i64, len: 1023137546240'i64)]

  test "object names compare without case":
    check extentsByPartition("\\device\\harddiskvolume1", parts).len == 1

  test "a volume no partition link names has no extents":
    check extentsByPartition("\\Device\\HarddiskVolume9", parts).len == 0
    check extentsByPartition("\\Device\\CdRom0", parts).len == 0

  test "an unknown volume device never matches, not even an unreadable link":
    check extentsByPartition("", parts).len == 0

  test "no partitions, no extents":
    check extentsByPartition("\\Device\\HarddiskVolume5", []).len == 0
