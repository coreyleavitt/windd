# windd build and test driver (container side; started by dev.ps1).
#
# windd.exe is written into the bind mount at C:\app\bin so host scripts can
# run it. Test executables and every temp file stay on the container's own
# scratch disk: the C:\app mount is served over VSMB under Hyper-V isolation,
# which is not representative of NTFS for unbuffered I/O.
param(
  [Parameter(Position = 0)][string] $Command,
  [Parameter(Position = 1, ValueFromRemainingArguments = $true)][string[]] $Paths = @()
)
$ErrorActionPreference = 'Stop'
Set-Location 'C:\app'

$exe = 'C:\app\bin\windd.exe'
$scratch = 'C:\scratch'
New-Item -ItemType Directory -Force "$scratch\tmp", "$scratch\bin" | Out-Null

# Version string and numeric quad (F16). dev.ps1 computes them on the host,
# where git works in a checkout and in a `git worktree` alike, and passes them
# in WINDD_VERSION_STR / WINDD_VERSION_QUAD: a worktree's .git file names a
# host path this container cannot see. With neither passed, git must work here;
# otherwise the build stops. A version without a commit is never produced.
. 'C:\app\tools\version.ps1'
function Resolve-Version {
  if ($env:WINDD_VERSION_STR -or $env:WINDD_VERSION_QUAD) {
    Assert-WinddVersionShape $env:WINDD_VERSION_STR $env:WINDD_VERSION_QUAD
    return @{ Str = $env:WINDD_VERSION_STR; Quad = $env:WINDD_VERSION_QUAD }
  }
  try { Get-WinddVersion 'C:\app' }
  catch {
    throw ("no version was passed (WINDD_VERSION_STR / WINDD_VERSION_QUAD) and git cannot " +
           "name HEAD in the container ($($_.Exception.Message)). Run through dev.ps1.")
  }
}
$version = Resolve-Version
Write-Host "windd version $($version.Str)"
$versionDef = "-d:winddVersion=$($version.Str)"
# The flags of the real build, in one place: t_compile_rules reads them from the
# environment, so a nim check that passes there passes the build.
# Hints stay off here and in the test builds (they override nim.cfg); no hint is an error
# (RFC-0007 s10 drops the hint rule): the warnings that matter are errors per module, in
# src/windd/warnings.inc, so these flags need not carry them.
$buildFlags = @('--hints:off', '-d:release', $versionDef)
# A unit test is built without -d:release and with -d:winddUnitHooks (win32file.injectable); t_compile_rules reads these too, so the
# roots it checks as a unit test are checked the way the test is built.
$unitFlags = @('--hints:off', '-d:winddUnitHooks', $versionDef)

function Build([string] $out = $exe, [string] $cache = 'C:\nc\windd', [string[]] $extra = @()) {
  $res = "$cache\windd.res"
  New-Item -ItemType Directory -Force $cache | Out-Null
  & rc.exe /nologo "/fo$res" "/dWINDD_VER_NUM=$($version.Quad)" `
    "/dWINDD_VER_STR=\`"$($version.Str)\`"" src\windd.rc
  if ($LASTEXITCODE -ne 0) { Write-Host 'RC FAILED'; exit 1 }
  # cl.exe links the exe; everything after /link goes to link.exe, and
  # /MANIFEST:NO keeps it from adding a second manifest next to the .res one.
  & nim c @buildFlags @extra "--nimcache:$cache" "-o:$out" `
    "--passL:/link $res /MANIFEST:NO" src\windd.nim
  if ($LASTEXITCODE -ne 0) { Write-Host 'BUILD FAILED'; exit 1 }
}

Build
# The built exe must carry exactly the version this run was given.
$reported = (& $exe --version | Out-String).Trim()
if ($reported -ne "windd $($version.Str)") {
  Write-Host "VERSION MISMATCH: built exe reports '$reported', expected 'windd $($version.Str)'"
  exit 1
}
# bin\ptyrun.exe (RFC-0002 s10a): the host scripts' pseudo-console driver, built
# from tools\ptyrun.nim and tests\e2e\conpty.nim beside windd.exe. It is a test
# tool, so it carries the version but none of windd's resources.
$ptyrun = 'C:\app\bin\ptyrun.exe'
& nim c @buildFlags --nimcache:C:\nc\ptyrun "-o:$ptyrun" tools\ptyrun.nim
if ($LASTEXITCODE -ne 0) { Write-Host 'PTYRUN BUILD FAILED'; exit 1 }
$reportedPty = (& $ptyrun --version | Out-String).Trim()
if ($reportedPty -ne "ptyrun $($version.Str)") {
  Write-Host "VERSION MISMATCH: built ptyrun reports '$reportedPty', expected 'ptyrun $($version.Str)'"
  exit 1
}
# bin\chainhosts.exe (RFC-0002 review R2): windd's own VHD-chain host query on a
# path the host scripts name, so device_guard_e2e can ask it of an attached
# differencing chain. A test tool like ptyrun.
$chainhosts = 'C:\app\bin\chainhosts.exe'
& nim c @buildFlags --nimcache:C:\nc\chainhosts "-o:$chainhosts" tools\chainhosts.nim
if ($LASTEXITCODE -ne 0) { Write-Host 'CHAINHOSTS BUILD FAILED'; exit 1 }
$reportedChain = (& $chainhosts --version | Out-String).Trim()
if ($reportedChain -ne "chainhosts $($version.Str)") {
  Write-Host "VERSION MISMATCH: built chainhosts reports '$reportedChain', expected 'chainhosts $($version.Str)'"
  exit 1
}

# The seam build (bin\seam\windd.exe, apart from the release exe): the same exe
# plus -d:winddNobufSeam, which compiles faults.nim in so a marker in an
# operand can stand in for a filesystem that refuses FILE_FLAG_NO_BUFFERING. It
# is a test fixture; the release exe above never contains it.
$seamExe = 'C:\app\bin\seam\windd.exe'
New-Item -ItemType Directory -Force (Split-Path $seamExe) | Out-Null
Build $seamExe 'C:\nc\windd-seam' @('-d:winddNobufSeam')

if ($Command -eq 'build') { exit 0 }

$tests = foreach ($p in $Paths) {
  if (Test-Path $p -PathType Container) {
    Get-ChildItem $p -Recurse -Filter 't_*.nim' | ForEach-Object { $_.FullName }
  } else { $p }
}
if (-not $tests) { Write-Host 'no tests matched'; exit 1 }

$env:WINDD_EXE = $exe
$env:WINDD_IN_CONTAINER = '1'   # a test needing a container fact (NTFS compression) fails, not skips, here
$env:WINDD_SEAM_EXE = $seamExe
$env:WINDD_BUILD_FLAGS = $buildFlags -join ' '
$env:WINDD_UNIT_FLAGS = $unitFlags -join ' '
$env:TEMP = "$scratch\tmp"
$env:TMP = "$scratch\tmp"

# Each test executable is bounded on its own (the compile is not: it is bounded
# by dev.ps1's whole-run limit). When the bound expires the test's process tree
# is killed (taskkill /T /F: the test exe and everything it spawned, such as the
# windd.exe children and conpty hosts) and the file is reported as FAILED with
# the timeout named. Bound: WINDD_TEST_TIMEOUT_SEC, default 300.
# `dev.ps1 rules` passes the full sweep's measured cost instead of a bound: the
# bound is that cost over the workers this container has, which only the
# container knows (WINDD_RULES_COST_WORKER_SEC, WINDD_RULES_FACTOR).
. 'C:\app\tools\gate.ps1'
if ($env:WINDD_RULES_COST_WORKER_SEC) {
  $workers = Get-RulesWorkers ([Environment]::ProcessorCount)
  $env:WINDD_RULES_WORKERS = "$workers"
  $env:WINDD_TEST_TIMEOUT_SEC = "$(Get-RulesSweepBoundSec ([double]$env:WINDD_RULES_COST_WORKER_SEC) $workers ([double]$env:WINDD_RULES_FACTOR))"
  Write-Host "rules sweep bound: $($env:WINDD_TEST_TIMEOUT_SEC) s ($($env:WINDD_RULES_COST_WORKER_SEC) worker-s on $workers workers, x$($env:WINDD_RULES_FACTOR))"
}
$testLimitSec = 300
if ($env:WINDD_TEST_TIMEOUT_SEC) {
  if (-not [int]::TryParse($env:WINDD_TEST_TIMEOUT_SEC, [ref] $testLimitSec) -or $testLimitSec -lt 1) {
    Write-Host "WINDD_TEST_TIMEOUT_SEC must be a positive integer, not '$($env:WINDD_TEST_TIMEOUT_SEC)'"
    exit 1
  }
}
$failed = @()
foreach ($t in $tests) {
  # The cache and the exe are keyed by the whole relative path: tests/unit and
  # tests/e2e both have a t_operands.nim and must not share either.
  $full = (Resolve-Path -LiteralPath $t).ProviderPath
  $key = ($full.Substring('C:\app\'.Length) -replace '\.nim$', '') -replace '[\\/. ]', '_'
  Write-Host "== $t"
  & nim c @unitFlags "--nimcache:C:\nc\t\$key" "-o:$scratch\bin\$key.exe" $t
  if ($LASTEXITCODE -ne 0) { $failed += $t; continue }
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $p = Start-Process -FilePath "$scratch\bin\$key.exe" -NoNewWindow -PassThru
  $null = $p.Handle   # keep the handle so ExitCode is readable after exit
  if (-not $p.WaitForExit($testLimitSec * 1000)) {
    & taskkill.exe /T /F /PID $p.Id | Out-Host
    $p.WaitForExit(30000) | Out-Null
    Write-Host "TIMEOUT: $t ran longer than $testLimitSec s; its process tree was killed"
    $failed += $t
    continue
  }
  Write-Host ("-- {0}: exit {1} in {2:N1} s" -f $t, $p.ExitCode, $sw.Elapsed.TotalSeconds)
  if ($p.ExitCode -ne 0) { $failed += $t }
}
if ($failed) { Write-Host "FAILED: $($failed -join ', ')"; exit 1 }
Write-Host "PASSED: $($tests.Count) test file(s)"
