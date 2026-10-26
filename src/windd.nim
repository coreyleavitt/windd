## windd: a native Windows dd.

import windd/[cli, wide]

when isMainModule:
  quit runCli(commandLineArgs())
