## windd: a native Windows dd.

import std/os
import windd/version

proc main(): int =
  let args = commandLineParams()
  if args == @["--version"]:
    stdout.writeLine "windd " & winddVersion
    return 0
  1

when isMainModule:
  quit main()
