## The window size a test asks for when the window is not what it exercises.

import windd/plan

const anyTransfer* = TransferSize(1 shl 20)
  ## The test's choice, not a product default: operands owns the default, and
  ## a PlanRequest must state its size.
