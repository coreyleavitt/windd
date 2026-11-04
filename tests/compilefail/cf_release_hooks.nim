## RFC-0007 review M12: an open's injection points exist only where a test can
## fill them. This file sets one, so the release build (no -d:winddUnitHooks, no
## -d:winddNobufSeam) must refuse it with an undeclared field, and the unit build
## accepts it.

import vendor/results
import windd/[errors, win32file]

proc setsAHook*() =
  var hooks = realHooks()
  hooks.refuseOpen = proc (spelling: string): Result[void, Cause] = Result[void, Cause].ok()
