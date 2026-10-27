## windd: a native Windows dd.

import windd/[cli, interrupt, wide]

when isMainModule:
  installInterrupt()
  let code = runCli(commandLineArgs())
  interruptDone()
  quit code
