# windd developer entry point (host side).
#
#   pwsh dev.ps1 build              build bin\windd.exe in the container
#   pwsh dev.ps1 test <path>...     build windd.exe, then compile and run each
#                                   test file (a directory means its t_*.nim)
#   pwsh dev.ps1 rules              t_compile_rules alone, every rules.list row
#                                   (the Definition-of-done sweep)
#
# Everything runs in one Windows container per invocation, built FROM
# ghcr.io/coreyleavitt/nim:2.2.10-windows. The engine is chosen by asking each
# candidate endpoint for its OSType rather than trusting the docker context:
# on this machine Docker Desktop serves Windows containers on
# docker_engine_windows while the desktop-windows context names a pipe that
# does not exist. Never run two invocations at once: a second one on the same
# machine stops at once (a named mutex, tools\gate.ps1). Bounds: the whole run
# by WINDD_GATE_TIMEOUT_MIN (default 45 min; on expiry the container is removed
# and the run fails), and each test executable by WINDD_TEST_TIMEOUT_SEC
# (default 300 s, tools\container.ps1; on expiry its process tree is killed).
#requires -Version 7
param(
  [Parameter(Position = 0)][string] $Command,
  [Parameter(Position = 1, ValueFromRemainingArguments = $true)][string[]] $Paths = @()
)
$ErrorActionPreference = 'Stop'
$repo = $PSScriptRoot
$image = 'windd-dev'

function Fail([string] $msg) { [Console]::Error.WriteLine("dev.ps1: $msg"); exit 1 }

if ($Command -notin @('build', 'test', 'rules')) {
  Fail "usage: dev.ps1 build | dev.ps1 test <path>... | dev.ps1 rules"
}
if ($Command -eq 'test' -and $Paths.Count -eq 0) { Fail 'test needs at least one path' }
. (Join-Path $PSScriptRoot 'tools\gate.ps1')
# Only `dev.ps1 rules` runs the full sweep. An ambient WINDD_RULES_FULL (or the
# sweep's cost variables) must not turn `dev.ps1 test tests` into a full sweep
# under the per-file bound (L27): both are set from the command alone.
$env:WINDD_RULES_FULL = Get-RulesFullFor $Command
$env:WINDD_RULES_COST_WORKER_SEC = ''
$env:WINDD_RULES_FACTOR = ''
if ($Command -eq 'rules') {
  if ($Paths.Count -gt 0) { Fail 'rules takes no path' }
  $Command = 'test'
  $Paths = @(Join-Path $repo 'tests\unit\t_compile_rules.nim')
  # The outer bound of the sweep, traced to its source: the full sweep's
  # measured cost in worker-seconds, over the workers the container has
  # (container.ps1 divides, Get-RulesSweepBoundSec), times the safety factor.
  # Reading: 462 s, the worst of w1 to w7 (docs/rfc/0007-base-hardening.handoff.md,
  # 2026-11-03/04), taken on the author's workstation (Docker Desktop, Windows
  # containers) on 2 workers, the count that container reports (the harness prints
  # "on N workers"): 924 worker-s. Re-measured for RFC-0009 s1b-i-c (8300726,
  # 2026-11-29, 304 rows): 355 s on 2 workers, 710 worker-s, under the reading,
  # which stands. To re-measure: run `dev.ps1 rules` and take the
  # sweep's wall seconds times its printed worker count; a slice whose rows outgrow
  # the reading, or a machine that reads slower, raises the constant. The workers
  # container.ps1 divides by are cross-checked against the ones the sweep runs on
  # (WINDD_RULES_WORKERS, t_compile_rules): a disagreement fails the sweep.
  # Factor 2, the RFC-0007 s1 rule (twice the measured full-sweep time).
  # On 2 workers that is 924 s; on 4, 462 s. A hang is caught by the per-check deadline in t_compile_rules (checkTimeoutMs); this
  # bound only guards a sweep that has grown out of hand. A slice whose rows
  # outgrow it re-measures the reading and raises the cost.
  $env:WINDD_RULES_COST_WORKER_SEC = '924'
  $env:WINDD_RULES_FACTOR = '2'
  # The sweep's own bound replaces any ambient per-file bound.
  $env:WINDD_TEST_TIMEOUT_SEC = ''
}
if (-not (Get-Command docker -CommandType Application -ErrorAction SilentlyContinue)) {
  Fail 'docker is not on PATH; install Docker Desktop and switch it to Windows containers'
}
Import-Module (Join-Path $PSScriptRoot 'tests\host\HostGuards.psm1') -Force
. (Join-Path $PSScriptRoot 'tools\gate.ps1')
# One container build at a time: the nimcache volume and the image tag are
# shared, and two runs corrupt each other.
try { $gateLock = Enter-GateLock } catch { Fail $_.Exception.Message }
if (-not $gateLock) { Fail 'another dev.ps1 run is in progress on this machine; wait for it (one container build at a time)' }

# Pick the first engine that reports a Windows OSType.
$candidates = @($env:DOCKER_HOST,
                'npipe:////./pipe/docker_engine_windows',
                'npipe:////./pipe/docker_engine',
                'npipe:////./pipe/dockerDesktopWindowsEngine') | Where-Object { $_ }
$engine = $null
foreach ($c in $candidates) {
  $os = & docker -H $c info --format '{{.OSType}}' 2>$null
  if ($LASTEXITCODE -eq 0 -and "$os".Trim() -eq 'windows') { $engine = $c; break }
}
if (-not $engine) {
  Fail ("no Docker engine reports OSType windows (tried: $($candidates -join ', ')). " +
        'Switch Docker Desktop to Windows containers.')
}

& docker -H $engine build --quiet -t $image $repo | Out-Null
if ($LASTEXITCODE -ne 0) { Fail "docker build of $image failed" }

# Test paths are passed repo-relative so they resolve under C:\app.
$rel = @(foreach ($p in $Paths) {
  # An absolute $p stands as written (Join-Path would glue it onto the cwd and
  # throw); a relative one resolves against the shell's location, not the
  # process directory. Test-PathUnder below refuses anything outside the repo.
  $full = [IO.Path]::GetFullPath($p, (Get-Location).Path)
  if (-not (Test-PathUnder -Path $full -Root $repo)) {
    Fail "$p is outside the repository"
  }
  $full.Substring($repo.Length).TrimStart('\', '/').Replace('/', '\')
})

# The version is computed here, where git works in a checkout and in a
# `git worktree` alike (a worktree's .git file names a host path the container
# cannot see), and handed to the container.
. (Join-Path $PSScriptRoot 'tools\version.ps1')
try { $version = Get-WinddVersion $repo } catch { Fail $_.Exception.Message }

# One run is bounded as a whole: a hung test fails the gate with a message
# instead of holding it forever. WINDD_GATE_TIMEOUT_MIN overrides the default.
. (Join-Path $PSScriptRoot 'tools\gate.ps1')
try { $limitMin = Get-GateTimeoutMinutes $env:WINDD_GATE_TIMEOUT_MIN } catch { Fail $_.Exception.Message }
$name = "windd-run-$PID"
$psi = [Diagnostics.ProcessStartInfo]::new('docker')
$psi.UseShellExecute = $false
$sweepCost = @(if ($env:WINDD_RULES_COST_WORKER_SEC) { '-e'; "WINDD_RULES_COST_WORKER_SEC=$($env:WINDD_RULES_COST_WORKER_SEC)"; '-e'; "WINDD_RULES_FACTOR=$($env:WINDD_RULES_FACTOR)" })
$testLimit = @(if ($env:WINDD_TEST_TIMEOUT_SEC) { '-e'; "WINDD_TEST_TIMEOUT_SEC=$($env:WINDD_TEST_TIMEOUT_SEC)" })
# The engine fuzz target's long run (tests/unit/t_engine_fuzz.nim): seconds of
# coverage-guided search, outside the gate; raise WINDD_TEST_TIMEOUT_SEC above it.
$fuzzRun = @(if ($env:WINDD_FUZZ_SEC) { '-e'; "WINDD_FUZZ_SEC=$($env:WINDD_FUZZ_SEC)" })
$rulesMode = @(if ($env:WINDD_RULES_FULL) { '-e'; "WINDD_RULES_FULL=$($env:WINDD_RULES_FULL)" })
foreach ($a in @('-H', $engine, 'run', '--rm', '--name', $name, '-m', '8g',
                 '-e', "WINDD_VERSION_STR=$($version.Str)",
                 '-e', "WINDD_VERSION_QUAD=$($version.Quad)",
                 '-e', "WINDD_RULES_ADDED=$(Get-AddedRuleRows $repo)") + $testLimit + $fuzzRun + $rulesMode + $sweepCost +
               @('-v', "${repo}:C:\app", '-v', 'windd-nimcache:C:\nc',
                 $image, 'powershell', '-NoProfile', '-File', 'C:\app\tools\container.ps1',
                 $Command) + $rel) { $psi.ArgumentList.Add($a) }
# Ctrl+C (or any terminating error) while the container runs would end this
# script and release the lock with the container still going on the shared
# nimcache volume, so a second run could overlap it (F112). The finally removes
# this run's container, by its own name and no other, before the lock goes. The
# exit code is held in a variable and returned after the finally: nothing in
# the cleanup can change it.
$timedOut = $false
$code = 1
try {
  $proc = [Diagnostics.Process]::Start($psi)
  if (-not (Wait-GateProcess $proc ($limitMin * 60 * 1000) { & docker -H $engine rm -f $name 2>&1 | Out-Null })) {
    $timedOut = $true
  } else {
    $code = $proc.ExitCode
  }
} finally {
  try { & docker -H $engine rm -f $name 2>&1 | Out-Null } catch { }
  try { $gateLock.ReleaseMutex() } catch { }
}
if ($timedOut) {
  Fail "the run exceeded $limitMin min and was stopped (container $name removed); a test is hung, or raise WINDD_GATE_TIMEOUT_MIN"
}
if ($code -ne 0) { exit $code }

# The exe the run left in bin\ must name this checkout's HEAD: a build that lost
# its version (the F16 worktree case) or a stale binary fails here. A dirty
# build is allowed (this is the developer loop); the commit must still match.
Import-Module (Join-Path $PSScriptRoot 'tests\host\WinddBuild.psm1') -Force
try { Assert-WinddBuild -Exe (Join-Path $repo 'bin\windd.exe') -Repo $repo -AllowDirty -Ptyrun | Out-Null }
catch { Fail $_.Exception.Message }
exit 0
