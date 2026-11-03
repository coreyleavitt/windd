## The two answers an open hook gives, spelled once: the filesystem "gave" this
## Win32 code, or it let the real call proceed.

import vendor/results
import windd/[errors, wide, wincodes]

proc refusal*(code: uint32): Result[void, Cause] =
  Result[void, Cause].err(systemCause(Win32Code(code)))

proc proceed*(): Result[void, Cause] =
  Result[void, Cause].ok()
