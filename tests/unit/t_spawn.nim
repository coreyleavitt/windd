## The e2e child-process helper (tests/support/spawn.nim) holds the two
## properties the gate relies on (F22): both pipes are drained concurrently, so
## a child that fills one pipe while the test waits on the other cannot
## deadlock it, and a child that outlives its deadline is killed and reported
## instead of hanging the run.

import std/[monotimes, os, strutils, times, unittest]
import ../support/spawn

const ps = "powershell"        # Windows PowerShell is in every Windows image

proc psArgs(script: string): seq[string] = @["-NoProfile", "-NonInteractive", "-Command", script]

suite "spawn helper":
  test "a child filling stdout, then stderr, with far more than a pipe holds, completes":
    # The old helpers read stderr to EOF first: this child blocks writing stdout
    # (nobody reading it) and the test blocks reading stderr, forever.
    let r = runWindd(ps, psArgs(
      "[Console]::Out.Write('o' * 400000); [Console]::Error.Write('e' * 400000)"),
      timeoutMs = 60000)
    check r.code == 0
    check r.outp.len == 400000
    check r.err.len == 400000
    check not r.timedOut

  test "merged stderr arrives in the one stream":
    let r = runWindd(ps, psArgs("[Console]::Out.Write('o' * 1000); [Console]::Error.Write('e' * 1000)"),
                     merge = true, timeoutMs = 60000)
    check r.code == 0
    check r.output.len == 2000
    check r.err == ""

  test "a child that outlives the deadline is killed and the test fails with a message":
    let t0 = getMonoTime()
    var message = ""
    try:
      discard runWindd(ps, psArgs("Start-Sleep -Seconds 120"), timeoutMs = 1500)
    except CatchableError as e:
      message = e.msg
    check "did not exit within 1500 ms (killed)" in message
    check (getMonoTime() - t0).inSeconds < 60

  test "finish reports a timeout without raising":
    let c = spawn(ps, psArgs("Start-Sleep -Seconds 120"))
    let r = c.finish(timeoutMs = 1000)
    check r.timedOut
    check r.code == -1

  test "a held stderr drain parks after its lines and resumes on release":
    let c = spawn(ps, psArgs("1..3 | % { [Console]::Error.WriteLine('line' + $_) }; " &
                              "[Console]::Error.Write('z' * 300000)"),
                  holdErrLines = 1)
    check c.waitParked(60000)
    check c.errText.startsWith("line1")
    c.release()
    let r = c.finishOk(60000)
    check r.code == 0
    check r.err.len > 300000
