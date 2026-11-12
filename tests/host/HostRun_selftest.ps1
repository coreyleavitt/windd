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
$noOrig = [pscustomobject]@{ Original = $absent; Set = $set }
Check 'restore decision: original absent, a third current value -> Refuse' (Get-DumpRestoreDecision $noOrig $other) 'Refuse'
Check 'restore decision: original equals set, current equals both -> RemoveOnly' (Get-DumpRestoreDecision ([pscustomobject]@{ Original = $orig; Set = $orig }) $orig) 'RemoveOnly'
$dw = New-St 'DWord' 7
$dwSide = [pscustomobject]@{ Original = $dw; Set = (New-St 'DWord' 9) }
Check 'sidecar shape: DWord states valid' ($null -eq (Test-DumpFileSidecar $dwSide)) True
Check 'sidecar shape: DWord out of range refused' ((Test-DumpFileSidecar ([pscustomobject]@{ Original = (New-St 'DWord' 4294967296); Set = $set })) -like 'Original:*') True
Check 'restore decision: DWord current is the set value -> Restore' (Get-DumpRestoreDecision $dwSide (New-St 'DWord' 9)) 'Restore'
Check 'restore decision: DWord current is the original -> RemoveOnly' (Get-DumpRestoreDecision $dwSide $dw) 'RemoveOnly'
Check 'restore decision: DWord, other number -> Refuse' (Get-DumpRestoreDecision $dwSide (New-St 'DWord' 1)) 'Refuse'
$ms = New-St 'MultiString' @('C:\a.dmp', 'D:\b.dmp')
$msSide = [pscustomobject]@{ Original = $ms; Set = $set }
$msJson = (ConvertTo-Json -InputObject $msSide -Compress) | ConvertFrom-Json
Check 'sidecar shape: MultiString states valid, through JSON' ($null -eq (Test-DumpFileSidecar $msJson)) True
Check 'restore decision: MultiString current equals original -> RemoveOnly' (Get-DumpRestoreDecision $msJson (New-St 'MultiString' @('C:\a.dmp', 'D:\b.dmp'))) 'RemoveOnly'
Check 'restore decision: MultiString differing in one element -> Refuse' (Get-DumpRestoreDecision $msJson (New-St 'MultiString' @('C:\a.dmp', 'D:\c.dmp'))) 'Refuse'

# The typed parse and the disposition policy.
$parsed = ConvertFrom-DumpSidecarText (ConvertTo-Json -InputObject $side -Compress)
Check 'sidecar text: valid is Ok' $parsed.Kind 'Ok'
Check 'sidecar text: valid carries State.Original' (Test-DumpFileStateEqual $parsed.State.Original $orig) True
Check 'sidecar text: valid carries State.Set' (Test-DumpFileStateEqual $parsed.State.Set $set) True
Check 'sidecar text: bad JSON is Invalid' (ConvertFrom-DumpSidecarText '{not json').Kind 'Invalid'
Check 'sidecar text: bad shape is Invalid with a problem' ((ConvertFrom-DumpSidecarText '{"Original":1}').Problem -like 'Original:*') True
Check 'sidecar text: empty is Invalid' (ConvertFrom-DumpSidecarText '').Kind 'Invalid'
Check 'disposition: Ok + RemoveOnly acts' (Get-DumpSidecarDisposition 'Ok' 'RemoveOnly') 'Act'
Check 'disposition: Ok + Restore acts' (Get-DumpSidecarDisposition 'Ok' 'Restore') 'Act'
Check 'disposition: Ok + Refuse goes aside' (Get-DumpSidecarDisposition 'Ok' 'Refuse') 'Aside'
Check 'disposition: Unreadable stays in place' (Get-DumpSidecarDisposition 'Unreadable') 'InPlace'
Check 'disposition: NotAdminOnly goes aside' (Get-DumpSidecarDisposition 'NotAdminOnly') 'Aside'
Check 'disposition: Invalid goes aside' (Get-DumpSidecarDisposition 'Invalid') 'Aside'
Check 'disposition: Ok without a decision throws' $(try { Get-DumpSidecarDisposition 'Ok'; 'no' } catch { 'throws' }) 'throws'
Check 'disposition: unknown kind throws' $(try { Get-DumpSidecarDisposition 'Bogus'; 'no' } catch { 'throws' }) 'throws'

# The DedicatedDumpFile value-to-drive-letter parse (pure).
Check 'dump letter: null is none' ($null -eq (ConvertTo-DumpDriveLetter $null)) True
Check 'dump letter: empty is none' ($null -eq (ConvertTo-DumpDriveLetter '')) True
Check 'dump letter: E:\x' (ConvertTo-DumpDriveLetter 'E:\x') 'E'
Check 'dump letter: \??\E:\x' (ConvertTo-DumpDriveLetter '\??\E:\x') 'E'
Check 'dump letter: \\?\E:\x' (ConvertTo-DumpDriveLetter '\\?\E:\x') 'E'
Check 'dump letter: lower case letter is kept' (ConvertTo-DumpDriveLetter 'f:\x') 'f'
Check 'dump letter: a UNC path is none' ($null -eq (ConvertTo-DumpDriveLetter '\\server\share\x')) True
Check 'dump letter: a %SystemRoot% path is none' ($null -eq (ConvertTo-DumpDriveLetter '%SystemRoot%\x')) True
Check 'dump letter: a string array is none' ($null -eq (ConvertTo-DumpDriveLetter @('E:\x', 'F:\y'))) True
Check 'dump letter: a relative path is none' ($null -eq (ConvertTo-DumpDriveLetter 'x\E:')) True

# Smoke: the module's I/O functions run under its strict mode, as the real
# callers (the elevated scripts) run them. Get-DumpDisk reads a Users-readable
# key. Get-HostedRoles reads Get-Disk, which may need elevation unelevated: when
# the host refuses it, that row is reported as skipped, not failed.
$smoke = try { $null = @(Get-DumpDisk); 'returned' } catch { "threw: $($_.Exception.Message)" }
Check 'smoke: Get-DumpDisk returns without throwing' $smoke 'returned'
$smoke = try { $null = @(Get-HostedRoles 0); 'returned' } catch { "threw: $($_.Exception.Message)" }
if ($smoke -like 'threw:*' -and -not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  Write-Host "skip smoke: Get-HostedRoles 0 (unelevated, Get-Disk refused: $smoke)"
} else {
  Check 'smoke: Get-HostedRoles 0 returns without throwing' $smoke 'returned'
}

if ($failures -gt 0) { Write-Host "HOSTRUN-SELFTEST: FAIL ($failures)"; exit 1 }
Write-Host 'HOSTRUN-SELFTEST: PASS'
