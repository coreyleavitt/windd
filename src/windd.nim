## windd: a native Windows dd.

import std/os
import windd/[cli, version]

proc main(): int =
  let args = commandLineParams()
  if args == @["--version"]:
    stdout.writeLine "windd " & winddVersion
    return 0
  runCli(args)

when isMainModule:
  quit main()
