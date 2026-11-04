# Tools_selftest.ps1 - unelevated check of tools/version.ps1 (F68) and
# tools/gate.ps1 (the run bound and the one-build-at-a-time lock). No container
# and no device: version cases use throwaway git repositories, the timeout uses
# a sleeping pwsh as the stand-in for a hung container run.
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
. (Join-Path $repo 'tools\version.ps1')
. (Join-Path $repo 'tools\gate.ps1')
$pwsh = (Get-Command pwsh).Source

$failures = 0
function Check([string] $what, $got, $want) {
  if ("$got" -ne "$want") { Write-Host "FAIL $what : got $got, want $want"; $script:failures++ }
  else { Write-Host "ok   $what" }
}
function Outcome([scriptblock] $b) { try { & $b } catch { 'threw' } }

# ---- Get-WinddVersion -------------------------------------------------------
function New-Repo([string] $Root, [string] $Tag) {
  New-Item -ItemType Directory -Force $Root | Out-Null
  & git -C $Root init -q 2>&1 | Out-Null
  & git -C $Root -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q --allow-empty -m one 2>&1 | Out-Null
  if ($Tag) { & git -C $Root -c user.name=t -c user.email=t@t -c tag.gpgsign=false tag -a $Tag -m $Tag 2>&1 | Out-Null }
  $Root
}
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('windd-tools-' + [guid]::NewGuid().ToString('N'))
try {
  $r = New-Repo (Join-Path $tmp 'untagged') $null
  $v = Get-WinddVersion $r
  Check 'no tag: 0.0.0-<count>-g<sha>' ($v.Str -match '^0\.0\.0-1-g[0-9a-f]{7,40}$') True
  Check 'no tag: quad' $v.Quad '0,0,0,1'

  $r = New-Repo (Join-Path $tmp 'tagged') 'v1.2.3'
  $v = Get-WinddVersion $r
  Check 'v1.2.3 on HEAD: 1.2.3-0-g<sha>' ($v.Str -match '^1\.2\.3-0-g[0-9a-f]{7,40}$') True
  Check 'v1.2.3 on HEAD: quad' $v.Quad '1,2,3,0'
  Set-Content -LiteralPath (Join-Path $r 'f.txt') -Value x
  Check 'untracked file: -dirty' ((Get-WinddVersion $r).Str -match '-dirty$') True

  foreach ($bad in 'v1.2', 'v2-beta', 'v1.2.3-rc1', 'v1.70000.0', 'vNext') {
    $r = New-Repo (Join-Path $tmp ('bad' + [guid]::NewGuid().ToString('N'))) $bad
    Check "tag '$bad' is refused, not read as 0.0.0" (Outcome { Get-WinddVersion $r }) 'threw'
  }
  $e = try { Get-WinddVersion $r } catch { $_.Exception.Message }
  Check 'the refusal names the tag text' ($e -like "*not vX.Y.Z-N-g<sha>*") True

  Check 'ConvertFrom-WinddDescribe accepts v3.4.5-6-gabcdef0' (ConvertFrom-WinddDescribe 'v3.4.5-6-gabcdef0' '').Str '3.4.5-6-gabcdef0'
  Check 'ConvertFrom-WinddDescribe caps the commit count at 65535 in the quad' (ConvertFrom-WinddDescribe 'v0.0.1-99999-gabcdef0' '').Quad '0,0,1,65535'
  Check 'shape check accepts a good pair' (Outcome { Assert-WinddVersionShape '1.2.3-4-gabcdef0' '1,2,3,4'; 'ok' }) 'ok'
  Check 'shape check refuses a string without a commit' (Outcome { Assert-WinddVersionShape '1.2.3' '1,2,3,0' }) 'threw'
} finally {
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

# ---- Get-AddedRuleRows --------------------------------------------------------
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('windd-rules-' + [guid]::NewGuid().ToString('N'))
try {
  $r = New-Repo $tmp $null
  $list = Join-Path $r 'src\windd\rules.list'
  New-Item -ItemType Directory -Force (Split-Path $list) | Out-Null
  function Commit-List { & git -C $r add -A; & git -C $r -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q -m rows }
  Set-Content $list 'pending | a.nim | - | - | - | -'
  Check 'rules: an untracked list has no row to name' (Get-AddedRuleRows $r) ''
  Commit-List
  Check 'rules: a clean tree names its commit''s rows' (Get-AddedRuleRows $r) 'pending:a.nim'
  Set-Content $list @('raises | a.nim | - | push | raise | can raise', 'tags | a.nim | - | push | getenv | can have')
  Check 'rules: a dirty edit names the rows it adds, not those it removes' (Get-AddedRuleRows $r) 'raises:a.nim;tags:a.nim'
  Commit-List
  & git -C $r -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q --allow-empty -m other
  Check 'rules: a commit that leaves the list alone adds no row' (Get-AddedRuleRows $r) ''
  $bare = Join-Path ([IO.Path]::GetTempPath()) ('windd-norepo-' + [guid]::NewGuid().ToString('N'))
  New-Item -ItemType Directory $bare | Out-Null
  Check 'rules: no repository gives none' (Get-AddedRuleRows $bare) ''
  Remove-Item -Recurse -Force $bare
} finally {
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('windd-rules-' + [guid]::NewGuid().ToString('N'))
try {
  $r = New-Repo $tmp $null
  Check 'rules: a first commit has no parent, so no row' (Get-AddedRuleRows $r) ''
} finally {
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

# ---- Get-GateTimeoutMinutes ---------------------------------------------------
Check 'timeout: unset gives the default' (Get-GateTimeoutMinutes '') 45
Check 'timeout: 7' (Get-GateTimeoutMinutes '7') 7
foreach ($bad in '0', '-3', 'abc', '1.5') {
  Check "timeout: '$bad' is refused" (Outcome { Get-GateTimeoutMinutes $bad }) 'threw'
}

# ---- Wait-GateProcess ---------------------------------------------------------
$hung = Start-Process $pwsh -ArgumentList '-NoProfile', '-Command', 'Start-Sleep 120' -PassThru -WindowStyle Hidden
$null = $hung.Handle
$script:hook = 0
$ok = Wait-GateProcess $hung 1500 { $script:hook++ }
Check 'a process past the limit reports false' $ok False
Check 'the OnTimeout hook ran once' $script:hook 1
$hung.WaitForExit(10000) | Out-Null
Check 'a process past the limit was killed' $hung.HasExited True

$quick = Start-Process $pwsh -ArgumentList '-NoProfile', '-Command', 'exit 0' -PassThru -WindowStyle Hidden
$null = $quick.Handle
$script:hook = 0
Check 'a process inside the limit reports true' (Wait-GateProcess $quick 60000 { $script:hook++ }) True
Check 'the OnTimeout hook did not run' $script:hook 0

# ---- Enter-GateLock -----------------------------------------------------------
$lockName = 'Local\windd-selftest-' + [guid]::NewGuid().ToString('N')
$probe = "`$ErrorActionPreference='Stop'; . '$repo\tools\gate.ps1'; if (Enter-GateLock '$lockName') { 'FREE' } else { 'BUSY' }"
$held = Enter-GateLock $lockName
Check 'the first run takes the lock' ([bool]$held) True
Check 'a second run, from another process, is refused' ((& $pwsh -NoProfile -Command $probe) -join '') 'BUSY'
$held.ReleaseMutex(); $held.Dispose()
Check 'after release the lock is free' ((& $pwsh -NoProfile -Command $probe) -join '') 'FREE'

# F113: a lock whose DACL denies this caller (what an elevated run's default
# DACL does to a non-elevated one) gives a plain message, not the raw
# UnauthorizedAccessException, and still refuses.
$denyName = 'Local\windd-selftest-deny-' + [guid]::NewGuid().ToString('N')
$sec = [Security.AccessControl.MutexSecurity]::new()
$sec.AddAccessRule([Security.AccessControl.MutexAccessRule]::new(
  [Security.Principal.SecurityIdentifier]'S-1-5-18', 'FullControl', 'Allow'))
$created = $false
$denyHolder = [Threading.MutexAcl]::Create($false, $denyName, [ref] $created, $sec)
try {
  $msg = try { Enter-GateLock $denyName | Out-Null; 'no error' } catch { $_.Exception.Message }
  Check 'an unopenable lock: the error says another run, possibly elevated' ($msg -match 'another run, possibly an elevated one') True
  Check 'an unopenable lock: it is not the raw .NET exception text' ($msg -match 'Access to the path') False
} finally { $denyHolder.Dispose() }

# ---- The rules sweep bound (M7) and the ambient full-sweep flag (L27) --------
Check 'workers: 8 cores run 4 (the cap)' (Get-RulesWorkers 8) 4
Check 'workers: 2 cores run 2' (Get-RulesWorkers 2) 2
Check 'workers: 0 cores run 1' (Get-RulesWorkers 0) 1
Check 'bound: 924 worker-s on 2 workers, factor 2' (Get-RulesSweepBoundSec 924 2 2) 924
Check 'bound: 924 worker-s on 4 workers, factor 2' (Get-RulesSweepBoundSec 924 4 2) 462
Check 'bound: halving the workers doubles it' ((Get-RulesSweepBoundSec 924 1 2) -eq 2 * (Get-RulesSweepBoundSec 924 2 2)) True
Check 'bound: a partial second rounds up' (Get-RulesSweepBoundSec 100 3 1) 34
Check 'bound: no workers is refused' (Outcome { Get-RulesSweepBoundSec 924 0 2 }) 'threw'
Check 'the worker cap is the harness cap' (Select-String -Path (Join-Path $repo 'tests\unit\t_compile_rules.nim') -SimpleMatch 'maxWorkers = 4' -Quiet) True
Check 'full flag: rules sets it' (Get-RulesFullFor 'rules') 1
Check 'full flag: test does not' (Get-RulesFullFor 'test') ''
Check 'full flag: build does not' (Get-RulesFullFor 'build') ''
# An ambient flag does not reach a test run: dev.ps1's own assignment, evaluated
# with the ambient set, is empty for `test`.
$env:WINDD_RULES_FULL = '1'
$env:WINDD_RULES_FULL = Get-RulesFullFor 'test'
Check 'an ambient WINDD_RULES_FULL does not survive for test' ([bool]$env:WINDD_RULES_FULL) False
Check 'dev.ps1 assigns the flag from the command alone' (Select-String -Path (Join-Path $repo 'dev.ps1') -SimpleMatch '$env:WINDD_RULES_FULL = Get-RulesFullFor $Command' -Quiet) True

if ($failures -gt 0) { Write-Host "TOOLS-SELFTEST: FAIL ($failures)"; exit 1 }
Write-Host 'TOOLS-SELFTEST: PASS'
