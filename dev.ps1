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
if ($Command -eq 'rules') {
  if ($Paths.Count -gt 0) { Fail 'rules takes no path' }
  $Command = 'test'
  $Paths = @(Join-Path $repo 'tests\unit\t_compile_rules.nim')
  $env:WINDD_RULES_FULL = '1'
  # A hang is caught by the per-check deadline in t_compile_rules (runAll,
  # checkTimeoutMs); this outer bound only guards a sweep that has grown out of
  # hand. About three times the worst reading on a loaded machine (the same tree
  # read 300.7 s and 335.8 s; a bound near the quiet time timed out under load).
  $env:WINDD_TEST_TIMEOUT_SEC = '1000'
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
$testLimit = @(if ($env:WINDD_TEST_TIMEOUT_SEC) { '-e'; "WINDD_TEST_TIMEOUT_SEC=$($env:WINDD_TEST_TIMEOUT_SEC)" })
$rulesMode = @(if ($env:WINDD_RULES_FULL) { '-e'; "WINDD_RULES_FULL=$($env:WINDD_RULES_FULL)" })
foreach ($a in @('-H', $engine, 'run', '--rm', '--name', $name, '-m', '8g',
                 '-e', "WINDD_VERSION_STR=$($version.Str)",
                 '-e', "WINDD_VERSION_QUAD=$($version.Quad)",
                 '-e', "WINDD_RULES_ADDED=$(Get-AddedRuleRows $repo)") + $testLimit + $rulesMode +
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
try { Assert-WinddBuild -Exe (Join-Path $repo 'bin\windd.exe') -Repo $repo -AllowDirty | Out-Null }
catch { Fail $_.Exception.Message }
exit 0
