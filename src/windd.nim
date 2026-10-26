## windd: a native Windows dd.

import std/os
import windd/cli

when isMainModule:
  quit runCli(commandLineParams())
