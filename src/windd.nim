## windd: a native Windows dd.

import windd/[cli, errors, interrupt, output, wide]

when isMainModule:
  let installed = installInterrupt()
  if installed != 0:
    # A run that cannot be stopped does not start: nothing has been touched.
    let why = messageFor(installed)
    say(sErr, "windd: cannot set up Ctrl+C handling" &
              (if why.len > 0: ": " & why else: "") & " (error " & $installed & ")")
    interruptDone()
    quit exitCode(ecOpen)
  let code = runCli(commandLineArgs())
  interruptDone()
  quit code
