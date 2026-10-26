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

function Build {
  & nim c --hints:off -d:release --nimcache:C:\nc\windd "-o:$exe" src\windd.nim
  if ($LASTEXITCODE -ne 0) { Write-Host 'BUILD FAILED'; exit 1 }
}

Build
if ($Command -eq 'build') { exit 0 }

$tests = foreach ($p in $Paths) {
  if (Test-Path $p -PathType Container) {
    Get-ChildItem $p -Recurse -Filter 't_*.nim' | ForEach-Object { $_.FullName }
  } else { $p }
}
if (-not $tests) { Write-Host 'no tests matched'; exit 1 }

$env:WINDD_EXE = $exe
$env:TEMP = "$scratch\tmp"
$env:TMP = "$scratch\tmp"
$failed = @()
foreach ($t in $tests) {
  $name = [IO.Path]::GetFileNameWithoutExtension($t)
  Write-Host "== $t"
  & nim c --hints:off -r "--nimcache:C:\nc\t\$name" "-o:$scratch\bin\$name.exe" $t
  if ($LASTEXITCODE -ne 0) { $failed += $t }
}
if ($failed) { Write-Host "FAILED: $($failed -join ', ')"; exit 1 }
Write-Host "PASSED: $($tests.Count) test file(s)"
