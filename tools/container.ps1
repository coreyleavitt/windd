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

function Build([string] $out = $exe, [string] $cache = 'C:\nc\windd', [string[]] $extra = @()) {
  $res = "$cache\windd.res"
  New-Item -ItemType Directory -Force $cache | Out-Null
  & rc.exe /nologo "/fo$res" "/dWINDD_VER_NUM=$($version.Quad)" `
    "/dWINDD_VER_STR=\`"$($version.Str)\`"" src\windd.rc
  if ($LASTEXITCODE -ne 0) { Write-Host 'RC FAILED'; exit 1 }
  # cl.exe links the exe; everything after /link goes to link.exe, and
  # /MANIFEST:NO keeps it from adding a second manifest next to the .res one.
  & nim c --hints:off -d:release $versionDef @extra "--nimcache:$cache" "-o:$out" `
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
if ($Command -eq 'build') { exit 0 }

# The seam build (bin\seam\windd.exe, apart from the release exe): the same exe
# plus -d:winddNobufSeam, which compiles faults.nim in so a marker in an
# operand can stand in for a filesystem that refuses FILE_FLAG_NO_BUFFERING. It
# is a test fixture; the release exe above never contains it.
$seamExe = 'C:\app\bin\seam\windd.exe'
New-Item -ItemType Directory -Force (Split-Path $seamExe) | Out-Null
Build $seamExe 'C:\nc\windd-seam' @('-d:winddNobufSeam')

$tests = foreach ($p in $Paths) {
  if (Test-Path $p -PathType Container) {
    Get-ChildItem $p -Recurse -Filter 't_*.nim' | ForEach-Object { $_.FullName }
  } else { $p }
}
if (-not $tests) { Write-Host 'no tests matched'; exit 1 }

$env:WINDD_EXE = $exe
$env:WINDD_SEAM_EXE = $seamExe
$env:TEMP = "$scratch\tmp"
$env:TMP = "$scratch\tmp"
$failed = @()
foreach ($t in $tests) {
  $name = [IO.Path]::GetFileNameWithoutExtension($t)
  Write-Host "== $t"
  & nim c --hints:off $versionDef -r "--nimcache:C:\nc\t\$name" "-o:$scratch\bin\$name.exe" $t
  if ($LASTEXITCODE -ne 0) { $failed += $t }
}
if ($failed) { Write-Host "FAILED: $($failed -join ', ')"; exit 1 }
Write-Host "PASSED: $($tests.Count) test file(s)"
