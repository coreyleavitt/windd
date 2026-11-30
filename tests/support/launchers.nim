## Launchers for a test's `ElevationPorts.launch`. A port that never relaunches
## carries `neverLaunch`: the launcher is never nil, and a run that reaches it
## ends the test binary with a Defect, so a launch nobody expected fails loudly.

import vendor/results
import windd/[relaunch, win32own, win32types]

proc neverLaunch*(exe, params: string; hwnd: pointer
                 ): Result[Owned[OpenedProcess], uint32] {.nimcall, raises: [].} =
  doAssert false, "the launcher was called: this test's run must not relaunch"
  err(0'u32)
