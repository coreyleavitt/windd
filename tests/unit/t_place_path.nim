## RFC-0002 s3b: where a source's NT path says it lives when it came through
## the network redirector. A source over loopback SMB must be read as the local
## path its share exports, so the guard can match it to its volume; the split of
## the name and the loopback test are pure and tested here. The share lookup
## (NetShareGetInfo, an administrator's) is win32place's and host-only: on the
## host a file opened as \\127.0.0.1\share\f is placed on the device of the
## volume holding the share's path, and one whose share cannot be resolved is
## unread (refused by the guard) rather than \Device\Mup.

import std/[options, unittest]
import ../../src/windd/placepath

suite "an NT path through the redirector":
  test "the final path name form":
    let u = uncOfNtPath("\\Device\\Mup\\127.0.0.1\\data\\a\\b.img")
    check u.isSome
    check u.get.server == "127.0.0.1"
    check u.get.share == "data"
    check u.get.rest == "a\\b.img"
  test "the redirector's own form skips its session segments":
    let u = uncOfNtPath("\\Device\\Mup\\;LanmanRedirector\\;Z:0000000000012345\\srv\\sh\\f")
    check u.isSome
    check u.get.server == "srv"
    check u.get.share == "sh"
    check u.get.rest == "f"
    let r = uncOfNtPath("\\Device\\LanmanRedirector\\;Z:0000000000012345\\srv\\sh")
    check r.isSome
    check r.get.rest == ""
  test "the device name matches without case":
    check uncOfNtPath("\\device\\mup\\srv\\sh\\f").isSome
  test "a path with no share, or on a volume, is not one":
    check uncOfNtPath("\\Device\\Mup\\srv").isNone
    check uncOfNtPath("\\Device\\Mup\\srv\\").isNone
    check uncOfNtPath("\\Device\\Mup\\;LanmanRedirector\\;Z:1").isNone
    check uncOfNtPath("\\Device\\Mup\\").isNone
    check uncOfNtPath("\\Device\\HarddiskVolume3\\a\\b").isNone
    check uncOfNtPath("\\Device\\Mupx\\srv\\sh").isNone
    check uncOfNtPath("").isNone

suite "the count a computer-name call reports (AC4)":
  test "a success is the characters copied, without the NUL":
    check nameCount(true, 4, 256) == 4
    check nameCount(true, 0, 256) == 0
  test "a failure that names a size beyond the buffer is that size, so the buffer grows":
    check nameCount(false, 300, 256) == 300
  test "any other failure is 0, so the loop stops":
    check nameCount(false, 256, 256) == 0
    check nameCount(false, 0, 256) == 0

suite "a server that is this machine":
  test "the loopback names":
    check isLoopbackServer("localhost", ["BOX"])
    check isLoopbackServer("LocalHost", ["BOX"])
    check isLoopbackServer(".", ["BOX"])
    check isLoopbackServer("127.0.0.1", [""])
    check isLoopbackServer("127.12.0.200", [""])
    check isLoopbackServer("--1.ipv6-literal.net", [""])
  test "the machine's own name, bare or with a suffix":
    check isLoopbackServer("box", ["BOX"])
    check isLoopbackServer("BOX.corp.example", ["box"])
  test "anything else is not":
    check not isLoopbackServer("", ["BOX"])
    check not isLoopbackServer("", [""])
    check not isLoopbackServer("srv", ["BOX"])
    check not isLoopbackServer("boxx", ["BOX"])
    check not isLoopbackServer("127.0.0", [""])
    check not isLoopbackServer("127.0.0.256", [""])
    check not isLoopbackServer("127.0.0.1.evil.example", [""])
    check not isLoopbackServer("128.0.0.1", [""])
    check not isLoopbackServer("10.0.0.1", ["BOX"])
    check isLoopbackServer("nbname", ["dnsname", "NBNAME"])   # either of the machine's names
    check isLoopbackServer("dnsname.corp", ["dnsname", "NBNAME"])
    check not isLoopbackServer("srv", ["dnsname", "NBNAME"])
    check not isLoopbackServer("srv", newSeq[string]())

suite "a share's local path":
  test "the rest joins below the exported path":
    check localPathOf("D:\\data", "a\\b.img") == "D:\\data\\a\\b.img"
    check localPathOf("D:\\", "a\\b.img") == "D:\\a\\b.img"
    check localPathOf("D:\\data\\", "f") == "D:\\data\\f"
  test "no rest is the exported path itself, a root kept as a root":
    check localPathOf("D:\\data", "") == "D:\\data"
    check localPathOf("D:\\", "") == "D:\\"
