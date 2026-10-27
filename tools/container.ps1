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

# Version string and numeric quad from git, computed once per run:
# vX.Y.Z-N-gSHA[-dirty] becomes X.Y.Z-N-gSHA[-dirty]; with no tag it is
# 0.0.0-<commit count>-g<sha>[-dirty].
function Get-Version {
  # git writes to stderr when there is no tag; that is not an error here.
  $ErrorActionPreference = 'Continue'
  $dirty = if (git status --porcelain 2>$null) { '-dirty' } else { '' }
  $d = git describe --tags --long --match 'v*' 2>$null
  if ($LASTEXITCODE -eq 0 -and "$d" -match '^v(\d+)\.(\d+)\.(\d+)-(\d+)-g([0-9a-f]+)$') {
    $m = $Matches
    return @{ Str = "$($m[1]).$($m[2]).$($m[3])-$($m[4])-g$($m[5])$dirty"
              Quad = "$($m[1]),$($m[2]),$($m[3]),$([Math]::Min([int]$m[4], 65535))" }
  }
  $count = [int](git rev-list --count HEAD)
  $sha = git rev-parse --short HEAD
  @{ Str = "0.0.0-$count-g$sha$dirty"; Quad = "0,0,0,$([Math]::Min($count, 65535))" }
}
$version = Get-Version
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
