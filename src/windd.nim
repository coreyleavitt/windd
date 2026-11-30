## windd: a native Windows dd.

import vendor/results
import windd/[cli, errors, interrupt, output, wide, win32]

proc usageExit(position: int): int =
  say(sErr, "windd: " & badArgumentMsg(position))
  exitCode(ecUsage)

when isMainModule:
  # Ctrl+C handling is installed by runCli (via runMain), for the one action that needs it.
  var code = exitCode(ecInternal)
  var phase = phNoCopy
  # Total: whatever reaches here, a Defect or a CatchableError that escaped the
  # shell, is exit 6, and the handler thread is still released.
  try:
    let args = commandLineArgs()
    if args.isOk:
      var run = realRun()
      code = runMain(args.get, phase, run)
    elif args.error.kind == afBadArgument:
      code = usageExit(args.error.position)
    else:
      say(sErr, internalErrorMessage("reading the command line failed: " &
                                     systemCause(args.error.code).text, phase))
      code = exitCode(ecInternal)
  except Exception as e:
    try:
      say(sErr, internalErrorMessage(e.msg, phase))
    except Exception:
      discard       # the message is best effort; the exit code is not
    code = exitCode(ecInternal)
  interruptDone()
  if code > high(int32): exitProcess(uint32(code))   # an attach code: quit saturates
  quit code
