# HostRun_selftest.ps1 - unelevated check of the pure helpers in HostRun.psm1:
# trace-line reading, the prompt token, argument quoting, and the trace
# bookkeeping (a kept trace is named by prefix, sequence and label; the
# sequence restarts at Initialize-HostRun). No device and no elevation.
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'HostRun.psm1') -Force

$failures = 0
function Check([string] $what, $got, $want) {
  if ("$got" -ne "$want") { Write-Host "FAIL $what : got $got, want $want"; $script:failures++ }
  else { Write-Host "ok   $what" }
}

Check 'Get-Field reads a key' (Get-Field 'open role=dst kind=disk mode=0x8' 'kind') 'disk'
Check 'Get-Field: a key that is only a suffix does not match' ($null -eq (Get-Field 'xkind=a' 'kind')) True
Check 'Get-Field: absent key is null' ($null -eq (Get-Field 'open role=dst' 'kind')) True
$run = [pscustomobject]@{ Trace = @('open role=dst x=1', 'lock a', 'open role=src') }
Check 'Get-TraceLine selects by prefix' (Get-TraceLine $run 'open ').Count 2
Check 'Get-TraceLine: one line stays an array' ((Get-TraceLine $run 'lock ') -is [array]) True
Check 'Get-TraceLine: no line is an empty array' (Get-TraceLine $run 'zzz').Count 0

$p = Get-PromptToken 'Type 5.0 MiB to write disk 7:'
Check 'prompt token, disk form: token' $p.Token '5.0 MiB'
Check 'prompt token, disk form: disk' $p.Disk 7
$p = Get-PromptToken 'Type ABC123 to write volume E: on disk 9:'
Check 'prompt token, volume form: token' $p.Token 'ABC123'
Check 'prompt token, volume form: disk' $p.Disk 9
Check 'prompt token: absent is null' ($null -eq (Get-PromptToken 'nothing here')) True

Check 'Format-ProcessArg: plain is unchanged' (Format-ProcessArg 'abc') 'abc'
Check 'Format-ProcessArg: a space is quoted' (Format-ProcessArg 'a b') '"a b"'
Check 'Format-ProcessArg: empty is quoted' (Format-ProcessArg '') '""'
Check 'Format-ProcessArg: a quote is escaped' (Format-ProcessArg 'a"b') '"a\"b"'
Check 'Format-ProcessArg: a trailing backslash is doubled' (Format-ProcessArg 'a b\') '"a b\\"'

$savedGha = $env:GITHUB_ACTIONS
try {
  $env:GITHUB_ACTIONS = 'true'
  $all = @(Write-PreconditionMiss 'vec' 'no disk' 6>&1)
  Check 'Write-PreconditionMiss on CI: prints the PRECONDITION line' "$($all | Where-Object { $_ -is [Management.Automation.InformationRecord] })" 'PRECONDITION vec: no disk'
  Check 'Write-PreconditionMiss on CI: returns true' ($all | Where-Object { $_ -is [bool] }) True
  Remove-Item Env:\GITHUB_ACTIONS
  $all = @(Write-PreconditionMiss 'vec' 'no disk' 6>&1)
  Check 'Write-PreconditionMiss off CI: prints the skip line' "$($all | Where-Object { $_ -is [Management.Automation.InformationRecord] })" 'skip vec (no disk)'
  Check 'Write-PreconditionMiss off CI: returns false' ($all | Where-Object { $_ -is [bool] }) False
} finally {
  if ($null -eq $savedGha) { Remove-Item Env:\GITHUB_ACTIONS -ErrorAction SilentlyContinue } else { $env:GITHUB_ACTIONS = $savedGha }
}

Check 'Get-Hash of empty' (Get-Hash ([byte[]]@())) 'E3B0C44298FC1C149AFBF4C8996FB92427AE41E4649B934CA495991B7852B855'

$tmp = Join-Path ([IO.Path]::GetTempPath()) ('windd-hostrun-' + [guid]::NewGuid().ToString('N'))
$res = Join-Path $tmp 'results'
New-Item -ItemType Directory -Force $res | Out-Null
try {
  Initialize-HostRun -Tmp $tmp -Results $res -Prefix 'self'
  $t = New-TracePath 'a b/c'
  Check 'trace path: first sequence is 1' $t.Seq 1
  Check 'trace path: WINDD_TRACE is set' ($env:WINDD_TRACE -eq $t.Path) True
  Set-Content -LiteralPath $t.Path -Value @('one', '', 'two')
  $r = Complete-Run $t 3 'out' 'err'
  Check 'Complete-Run: WINDD_TRACE cleared' ($null -eq $env:WINDD_TRACE) True
  Check 'Complete-Run: code' $r.Code 3
  Check 'Complete-Run: blank trace lines dropped' $r.Trace.Count 2
  Check 'Complete-Run: kept trace named prefix_seq_label' (Test-Path (Join-Path $res 'self_01_a_b_c.trace')) True
  Initialize-HostRun -Tmp $tmp -Results $res -Prefix 'self'
  Check 'Initialize-HostRun restarts the sequence' (New-TracePath 'x').Seq 1
  Remove-Item Env:\WINDD_TRACE -ErrorAction SilentlyContinue
} finally { Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue }

# The DedicatedDumpFile sidecar: shape check and the start-up restore decision.
function New-St($kind, $value) { [pscustomobject]@{ Existed = $true; Kind = $kind; Value = $value } }
$absent = [pscustomobject]@{ Existed = $false; Kind = ''; Value = $null }
$orig = New-St 'String' 'C:\orig.dmp'
$set = New-St 'String' 'F:\windd-dedicated.dmp'
$other = New-St 'String' 'D:\operator.dmp'
$side = [pscustomobject]@{ Original = $orig; Set = $set }
Check 'sidecar shape: Original and Set valid' ($null -eq (Test-DumpFileSidecar $side)) True
Check 'sidecar shape: absent original valid' ($null -eq (Test-DumpFileSidecar ([pscustomobject]@{ Original = $absent; Set = $set }))) True
Check 'sidecar shape: round-trips through JSON' ($null -eq (Test-DumpFileSidecar ((ConvertTo-Json -InputObject $side -Compress) | ConvertFrom-Json))) True
Check 'sidecar shape: old flat format refused' ((Test-DumpFileSidecar $orig) -like 'no Original*') True
Check 'sidecar shape: missing Set refused' ((Test-DumpFileSidecar ([pscustomobject]@{ Original = $orig })) -like 'no Set*') True
Check 'sidecar shape: bad Set path refused' ((Test-DumpFileSidecar ([pscustomobject]@{ Original = $orig; Set = (New-St 'String' '\\evil\share\x') })) -like 'Set:*') True
Check 'sidecar shape: bad Original path refused' ((Test-DumpFileSidecar ([pscustomobject]@{ Original = (New-St 'String' 'rel\x'); Set = $set })) -like 'Original:*') True
Check 'restore decision: current is the set value -> Restore' (Get-DumpRestoreDecision $side $set) 'Restore'
Check 'restore decision: current is the original -> RemoveOnly' (Get-DumpRestoreDecision $side $orig) 'RemoveOnly'
Check 'restore decision: operator changed it -> Refuse' (Get-DumpRestoreDecision $side $other) 'Refuse'
Check 'restore decision: value now absent, original present -> Refuse' (Get-DumpRestoreDecision $side $absent) 'Refuse'
Check 'restore decision: original absent, now absent -> RemoveOnly' (Get-DumpRestoreDecision ([pscustomobject]@{ Original = $absent; Set = $set }) $absent) 'RemoveOnly'
Check 'restore decision: original absent, set value present -> Restore' (Get-DumpRestoreDecision ([pscustomobject]@{ Original = $absent; Set = $set }) $set) 'Restore'
Check 'restore decision: kind differs -> Refuse' (Get-DumpRestoreDecision $side (New-St 'ExpandString' 'F:\windd-dedicated.dmp')) 'Refuse'

if ($failures -gt 0) { Write-Host "HOSTRUN-SELFTEST: FAIL ($failures)"; exit 1 }
Write-Host 'HOSTRUN-SELFTEST: PASS'
