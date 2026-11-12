# MutationVerdict_selftest.ps1 - unelevated check of Get-MutationVerdict
# (MutationVerdict.psm1), the verdict mutation.yml reads from a transcript.
# No device and no elevation.
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'MutationVerdict.psm1') -Force

$failures = 0
function Check([string] $what, $got, $want) {
  if ("$got" -ne "$want") { Write-Host "FAIL $what : got $got, want $want"; $script:failures++ }
  else { Write-Host "ok   $what" }
}

$m = 'DEVICE-GUARD-E2E'
$exp = 'race: exit 1'
$killed = @('ok   a', 'FAIL race: exit 1, target changed while opening code=0', "${m}: FAIL (1)")
$v = Get-MutationVerdict -Code 1 -Lines $killed -Expect $exp -Marker $m
Check 'killed with the expected vector' $v.Verdict KILLED
Check 'killed: reason' $v.Reason 'exit 1'

$v = Get-MutationVerdict -Code 1 -Lines @('FAIL other vector x', "${m}: FAIL (1)") -Expect $exp -Marker $m
Check 'a FAIL of another vector only' $v.Verdict INCONCLUSIVE

$pre = @('ok   a', 'PRECONDITION race: exit 1, target changed while opening: race not reproduced in 5 attempts', "${m}: FAIL (1)")
$v = Get-MutationVerdict -Code 1 -Lines $pre -Expect $exp -Marker $m
Check 'a precondition line for the expected vector' $v.Verdict INCONCLUSIVE
Check 'a precondition line: reason names it' ($v.Reason -match 'PRECONDITION') True

$v = Get-MutationVerdict -Code 1 -Lines ($killed + 'PRECONDITION x: y') -Expect $exp -Marker $m
Check 'a kill with a precondition line elsewhere stays a kill' $v.Verdict KILLED

$v = Get-MutationVerdict -Code 0 -Lines @('ok   a', 'PRECONDITION x: y', "${m}: PASS") -Expect $exp -Marker $m
Check 'exit 0 with a precondition line is not a survival' $v.Verdict INCONCLUSIVE

$v = Get-MutationVerdict -Code 0 -Lines @('ok   a', "${m}: PASS") -Expect $exp -Marker $m
Check 'exit 0 with PASS' $v.Verdict SURVIVED

$v = Get-MutationVerdict -Code 0 -Lines @('ok   a') -Expect $exp -Marker $m
Check 'exit 0 without the marker' $v.Verdict INCONCLUSIVE

$v = Get-MutationVerdict -Code 0 -Lines @('ok   a', 'OTHER-SCRIPT: PASS') -Expect $exp -Marker $m
Check 'exit 0 with another script''s marker' $v.Verdict INCONCLUSIVE

$v = Get-MutationVerdict -Code 1 -Lines @('build failed') -Expect $exp -Marker $m
Check 'non-zero exit without the marker (build failure)' $v.Verdict INCONCLUSIVE

$v = Get-MutationVerdict -TimedOut -Lines $killed -Expect $exp -Marker $m
Check 'timeout' $v.Verdict INCONCLUSIVE
Check 'timeout: reason' $v.Reason timeout

$v = Get-MutationVerdict -Code 1 -Lines $killed -Expect $exp
Check 'no marker name: any NAME: FAIL line counts' $v.Verdict KILLED

$v = Get-MutationVerdict -Code 1 -Lines @('FAIL a.b x', "${m}: FAIL (1)") -Expect 'a.b' -Marker $m
Check 'a prefix with a dot matches itself' $v.Verdict KILLED
$v = Get-MutationVerdict -Code 1 -Lines @('FAIL axb x', "${m}: FAIL (1)") -Expect 'a.b' -Marker $m
Check 'a dot in the prefix is not a wildcard' $v.Verdict INCONCLUSIVE

if ($failures -gt 0) { Write-Host "MUTATIONVERDICT-SELFTEST: FAIL ($failures)"; exit 1 }
Write-Host 'MUTATIONVERDICT-SELFTEST: PASS'
