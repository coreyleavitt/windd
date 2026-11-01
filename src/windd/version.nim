## Version string; tools/container.ps1 passes -d:winddVersion from git describe.
include "warnings.inc"

{.push raises: [].}

const winddVersion* {.strdefine.} = "0.0.0-unknown"
