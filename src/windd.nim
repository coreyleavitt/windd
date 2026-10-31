## windd: a native Windows dd.

import vendor/results
import windd/[cli, errors, interrupt, output, wide]

when isMainModule:
  # Ctrl+C handling is installed by runCli, for the one action that needs it.
  let args = commandLineArgs()
  if args.isErr:
    say(sErr, "windd: " & badArgumentMsg(args.error))
    interruptDone()
    quit exitCode(ecUsage)
  let code = runCli(args.get)
  interruptDone()
  quit code
