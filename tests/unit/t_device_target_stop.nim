## RFC-0002 s9c (was F107): a device target is probed like any other, so a stop
## that lands before or during its probe ends the run as "interrupted before
## the copy started", exit 4, like any target; and a press at the confirmation
## prompt is the same exit (the console read is a `blocking` call; the prompt is
## reached only on a host with a disk the guard clears, s10). Without a stop,
## the container's verdict is the probe's: disk:0 is not there (exit 2, the
## open failure). A volume target takes the same route since s13a, and its
## container verdict is the guard's, which depends on where the scratch source
## sits; t_endpoints holds that, so only the disk spelling runs here.

import std/[os, unittest]
import vendor/results
import windd/[cli, errors, interrupt, stop, stopwait, win32]

proc installed(): Result[void, Cause] = ok()

proc quietRun(): Run =
  result = realRun()
  result.ports.installStop = installed
  ## The test set the interrupt up itself (initInterrupt); runCli installs none.

type Press = object
  thread: Thread[ptr Press]

proc pressMain(p: ptr Press) {.thread.} =
  discard handleCtrl(CTRL_C_EVENT)

proc ownThreadHandle(): ThreadHandle =
  let me = getCurrentProcess()
  var dup: ThreadHandle
  doAssert duplicateHandle(me, getCurrentThread(), me, addr dup, 0, 0,
                           DUPLICATE_SAME_ACCESS) != 0
  ThreadHandle(dup)

let src = getTempDir() / "windd_device_target_stop_src.bin"
writeFile(src, newString(4096))

suite "a device target under a stop exits 4, like any target":
  for (target, verdict) in [("disk:0", 2)]:
    test "of=" & target & " with a stop already set exits 4":
      initInterrupt(ownThreadHandle())
      var p: Press
      createThread(p.thread, pressMain, addr p)
      doAssert waitAny([stopSignal().waitable], 5000) == 0
      check stopSignal().stopped
      var phase = phNoCopy
      var run = quietRun()
      let code = runCli(@["if=" & src, "of=" & target], phase, run)
      interruptDone()
      joinThread(p.thread)
      check code == 4

    test "of=" & target & " with no stop exits " & $verdict:
      initInterrupt(ownThreadHandle())
      var phase = phNoCopy
      var run = quietRun()
      let code = runCli(@["if=" & src, "of=" & target], phase, run)
      interruptDone()
      check code == verdict

removeFile(src)
