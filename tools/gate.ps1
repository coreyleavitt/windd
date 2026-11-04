# The bound on one dev.ps1 run (F68). Dot-sourced by dev.ps1 and by
# tests/host/Tools_selftest.ps1, so the timeout is a function of its arguments
# and can be exercised with a stand-in process.
#
#   Get-GateTimeoutMinutes <raw> [-Default 45]   -> int minutes, or throws
#   Wait-GateProcess <process> <limitMs> [-OnTimeout {scriptblock}]
#       -> $true when the process exited within the limit; otherwise runs
#          OnTimeout, kills the process and everything it started, and
#          returns $false.

#   Enter-GateLock [-Name n]   -> the held mutex, or $null when another run holds
#       it. One container build at a time on this machine (the shared nimcache
#       volume and the image tag are not safe under two). The OS releases the
#       mutex when the process ends, however it ends; the caller keeps the
#       returned object referenced for its lifetime.

#       A mutex that exists but cannot be opened (an elevated run created it with
#       the default DACL, which a non-elevated run may not touch) throws a plain
#       message: the lock is held or was created by a run at another privilege
#       level, and the DACL is left alone (fail closed).

#   Get-AddedRuleRows <repo>   -> 'rule:module;...': the src/windd/rules.list rows
#       this change added, for t_compile_rules' gate mode. The change is the
#       uncommitted edit when there is one, else HEAD's own commit, so a clean
#       worktree at a sha certifies that sha's rows. Asked here because git
#       works on the host in a checkout and a worktree alike, and not in the
#       container. No history to compare with (a first commit, a shallow clone)
#       gives '': the gate still runs its canaries.

function Get-AddedRuleRows([string] $Repo) {
  $list = 'src/windd/rules.list'
  $diff = @(& git -C $Repo diff --unified=0 HEAD -- $list 2>$null)
  if ($LASTEXITCODE -ne 0) { return '' }
  if (-not ($diff -match '^\+')) {
    $diff = @(& git -C $Repo diff --unified=0 'HEAD~1' HEAD -- $list 2>$null)
    if ($LASTEXITCODE -ne 0) { return '' }
  }
  $keys = foreach ($line in $diff) {
    if ($line -notmatch '^\+' -or $line -match '^\+\+\+') { continue }
    $cols = $line.Substring(1).Split('|')
    if ($cols.Count -eq 6) { "$($cols[0].Trim()):$($cols[1].Trim())" }
  }
  @($keys) -join ';'
}

function Enter-GateLock([string] $Name = 'Global\windd-dev-container') {
  try { $m = [Threading.Mutex]::new($false, $Name) }
  catch [UnauthorizedAccessException] {
    throw "the dev.ps1 lock '$Name' exists and this shell may not open it: another run, possibly an elevated one, holds or created it. Wait for that run to finish, or run this one from the same kind of shell."
  }
  try { if ($m.WaitOne(0)) { return $m } }
  catch [Threading.AbandonedMutexException] { return $m }   # a killed run held it: now ours
  $m.Dispose()
  $null
}

function Get-GateTimeoutMinutes([string] $Raw, [int] $Default = 45) {
  if ([string]::IsNullOrEmpty($Raw)) { return $Default }
  $n = 0
  if (-not [int]::TryParse($Raw, [ref] $n) -or $n -lt 1) {
    throw "WINDD_GATE_TIMEOUT_MIN must be a positive integer, not '$Raw'"
  }
  $n
}

function Wait-GateProcess([Diagnostics.Process] $Process, [int] $LimitMs, [scriptblock] $OnTimeout = $null) {
  if ($Process.WaitForExit($LimitMs)) { return $true }
  if ($OnTimeout) { & $OnTimeout | Out-Null }
  try { $Process.Kill($true) } catch { }
  $false
}

# The workers t_compile_rules runs its nim checks on: the cores, at most four
# (maxWorkers in tests/unit/t_compile_rules.nim, workerCount). The container,
# not the host, counts them: a Hyper-V container has its own vCPU count.
$script:RulesMaxWorkers = 4

function Get-RulesWorkers([int] $Cores) { [Math]::Max(1, [Math]::Min($Cores, $script:RulesMaxWorkers)) }

# The outer bound of the full sweep, in seconds: a measured cost in worker-seconds
# (a reading times the workers it ran on) divided by the workers this run has,
# times the safety factor. A reading taken on N workers bounds a run on M workers
# only through this scaling: the sweep is checks spread over the workers.
function Get-RulesSweepBoundSec([double] $CostWorkerSec, [int] $Workers, [double] $Factor) {
  if ($Workers -lt 1) { throw "workers must be at least 1, not $Workers" }
  [int][Math]::Ceiling($CostWorkerSec / $Workers * $Factor)
}

# Only `dev.ps1 rules` runs the full sweep, and the sweep's bound is not the
# per-file bound a test run carries, so an ambient WINDD_RULES_FULL must not reach
# any other command (L27). The value the container gets for $Command.
function Get-RulesFullFor([string] $Command) { if ($Command -eq 'rules') { '1' } else { '' } }
