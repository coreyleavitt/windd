## F107: a device target by spelling (of=disk:N, of=vol:X) is refused (exit 1)
## whenever a stop lands. The refusal is decided by the spelling; the zero-access
## probe of such a target is only for the trace, so a press before it, or
## during it, must not turn the exit into 4. The press here is set before the
## run starts (the probe is then not made); one that lands during the probe
## reaches the same refusal, with the probe's stopped error read as "no probe
## result".

import std/unittest
import vendor/results
import windd/[cli, errors, interrupt, stop, stopwait, win32, win32io]

proc installed(): Result[void, Cause] = ok()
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

suite "a device target is refused with the same exit whenever the press lands":
  for target in ["disk:0", "vol:C"]:
    test "of=" & target & " with a stop already set exits 1, not 4":
      initInterrupt(ownThreadHandle())
      var p: Press
      createThread(p.thread, pressMain, addr p)
      doAssert waitAny([stopSignal().waitable], 5000) == 0
      check stopSignal().stopped
      var phase = phNoCopy
      let code = runCli(@["if=nul", "of=" & target], phase, installed)
      interruptDone()
      joinThread(p.thread)
      check code == 1

    test "of=" & target & " with no stop exits 1":
      initInterrupt(ownThreadHandle())
      var phase = phNoCopy
      let code = runCli(@["if=nul", "of=" & target], phase, installed)
      interruptDone()
      check code == 1
