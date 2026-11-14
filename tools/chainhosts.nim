## chainhosts.exe: print the volumes windd's guard reads as holding the VHD chain
## a path lies on (RFC-0002 review R2). The guard asks this of the system volume
## only, and no runner native-boots a VHD; device_guard_e2e attaches a
## differencing chain across two volumes and asks it of the child's volume
## through this program, so the reply is windd's own `chainHostDevices`. It is a
## test tool: built by `dev.ps1 build` into bin\chainhosts.exe beside windd.exe,
## never part of windd.
##
##   chainhosts.exe --version
##   chainhosts.exe PATH            each host volume's NT device, one per line
##                                  (none: PATH's volume is not a VHD's)
##   chainhosts.exe --device PATH   the NT device of the volume PATH lies on
##
## Exit 0 with the answer; 1 when the answer is unread (windd would refuse every
## disk); 2 on a usage error.

import std/[options, os]
import ../src/windd/[version, win32system]

proc main(): int =
  let args = commandLineParams()
  if args == @["--version"]:
    echo "chainhosts " & winddVersion
    return 0
  if args.len == 2 and args[0] == "--device":
    let d = deviceOfPath(args[1])
    if d.isNone:
      echo "unread"
      return 1
    echo d.get
    return 0
  if args.len == 1 and args[0].len > 0 and args[0][0] != '-':
    let hosts = chainHostDevices(args[0])
    if hosts.isNone:
      echo "unread"
      return 1
    for h in hosts.get: echo h
    return 0
  stderr.writeLine "usage: chainhosts.exe --version | PATH | --device PATH"
  2

quit main()
