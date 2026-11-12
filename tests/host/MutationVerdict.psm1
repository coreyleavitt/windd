# MutationVerdict.psm1 - the verdict of one mutation-gate run (mutation.yml).
#
#   Get-MutationVerdict -Code n -Lines text -Expect prefix [-Marker NAME] [-TimedOut]
#       Returns @{Verdict; Reason}. Verdict is KILLED, SURVIVED or INCONCLUSIVE.
#       -Code    the script's exit code (ignored when -TimedOut)
#       -Lines   the transcript, as lines or one string
#       -Expect  the vector name prefix whose `FAIL <expect>` line proves a kill
#       -Marker  the script's marker name (`DEVICE-WRITE-E2E`); any
#                `NAME: FAIL` / `NAME: PASS` line counts when it is empty
#
#   KILLED        exit non-zero, the `NAME: FAIL` marker, and a `FAIL <expect>`
#                 line. A kill is a positive observation: a PRECONDITION line
#                 elsewhere does not void it.
#   SURVIVED      exit 0, the `NAME: PASS` marker, and no precondition line
#   INCONCLUSIVE  anything else. A `PRECONDITION <name>: <reason>` line (the
#                 runner lacked something a vector needs, Skip-OrFail in
#                 HostRun.psm1) means a vector did not run, so it stops a
#                 SURVIVED (every vector must run) but not a KILLED.
#
# MutationVerdict_selftest.ps1 pins the cases.

Set-StrictMode -Version Latest

function Get-MutationVerdict {
  [CmdletBinding()]
  param(
    [Nullable[int]] $Code = $null,
    [object] $Lines = @(),
    [Parameter(Mandatory)] [string] $Expect,
    [string] $Marker = '',
    [switch] $TimedOut
  )
  $text = (@($Lines) -join "`n") + "`n"
  $name = if ($Marker) { [regex]::Escape($Marker) } else { '[A-Z][A-Z0-9-]*' }
  $hasFailMarker = $text -match "(?m)^${name}: FAIL\b"
  $hasPassMarker = $text -match "(?m)^${name}: PASS\b"
  $hasExpected = $text -match ('(?m)^FAIL\s+' + [regex]::Escape($Expect))
  $hasPrecondition = $text -match '(?m)^PRECONDITION\s'
  $r = { param($v, $why) [pscustomobject]@{ Verdict = $v; Reason = $why } }

  if ($TimedOut) { return & $r 'INCONCLUSIVE' 'timeout' }
  if ($null -eq $Code) { return & $r 'INCONCLUSIVE' 'no exit code' }
  if ($Code -ne 0) {
    if (-not $hasFailMarker) { return & $r 'INCONCLUSIVE' "exit $Code with no FAIL marker: a build, fixture or precondition failure" }
    if (-not $hasExpected) {
      $why = "exit $Code, FAIL marker present but no FAIL line for '$Expect'"
      if ($hasPrecondition) { $why += ' (a PRECONDITION line: a runner precondition was not met, so a vector did not run)' }
      return & $r 'INCONCLUSIVE' $why
    }
    return & $r 'KILLED' "exit $Code"
  }
  if ($hasPrecondition) {
    return & $r 'INCONCLUSIVE' 'exit 0 with a PRECONDITION line: a runner precondition was not met, so a vector did not run'
  }
  if ($hasPassMarker) { return & $r 'SURVIVED' 'exit 0' }
  & $r 'INCONCLUSIVE' 'exit 0 with no PASS marker'
}

Export-ModuleMember -Function Get-MutationVerdict
