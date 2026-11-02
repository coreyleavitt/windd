# span_e2e.ps1 - `windd list` and a copy on a real spanned volume (issue #1).
# Requires elevation (to attach the fixtures and start the demoted process) and
# bin\windd.exe (dev.ps1 build).
#
# Fixture: two 64 MiB fixed VHDs in this elevated TEMP, attached read-write,
# converted to dynamic, with one NTFS volume spanning both. Teardown deletes
# the volume and converts both disks back to basic before detaching, so the
# machine's dynamic group keeps no missing-disk record.
#
# Elevated, the volume has two extents, so `diskExtents` takes its two-call path:
# the one-extent buffer answers ERROR_MORE_DATA, then the sized call. Its rows
# must match DiskOracle's one-call reading, under both disks, and a whole read
# of the volume must cross the join.
#
# Demoted, this measures issue #1's first item: whether a spanned volume with
# this image's ACL refuses the zero-access open. The partition fallback only
# covers basic volumes, so a refusal must leave an unmapped row with the open's
# reason and the elevation hint, and an open must give the same two extents. The
# script prints which one the machine did and passes on either.
#
# Mutation record (host only; nothing in the container sees a real span):
#   * `diskExtents` not growing the buffer on ERROR_MORE_DATA: the elevated row
#     under one disk goes missing and the volume gets a problem text.
#   * `parseDiskExtents` reading only the first entry: the row under the second
#     disk goes missing.
$ErrorActionPreference = 'Stop'

$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  [Console]::Error.WriteLine('span_e2e: this script must run from an elevated shell')
  exit 1
}
. "$PSScriptRoot\New-FixedVhd.ps1"
Import-Module "$PSScriptRoot\Demote.psm1" -Force
Import-Module "$PSScriptRoot\DiskOracle.psm1" -Force
Import-Module "$PSScriptRoot\ListRows.psm1" -Force

$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$exe = Join-Path $repo 'bin\windd.exe'
Import-Module "$PSScriptRoot\WinddBuild.psm1" -Force
Assert-WinddBuild -Exe $exe -Repo $repo | Out-Null
$results = Join-Path $repo 'testresults'
[IO.Directory]::CreateDirectory($results) | Out-Null

$failures = 0
function Vector([string] $name, [bool] $ok, [string] $detail = '') {
  if ($ok) { Write-Host "ok   $name" }
  else {
    Write-Host "FAIL $name $detail"
    $script:failures++
  }
}

function Invoke-Diskpart([string] $Tag, [string[]] $Lines, [switch] $Tolerate) {
  $file = Join-Path $tmp "$Tag.txt"
  [IO.File]::WriteAllLines($file, $Lines)
  $out = & diskpart.exe /s $file 2>&1 | Out-String
  [IO.File]::WriteAllText((Join-Path $results "span_e2e_diskpart_$Tag.txt"), $out)
  if ($LASTEXITCODE -ne 0 -and -not $Tolerate) { throw "diskpart $Tag exit ${LASTEXITCODE}: $out" }
  $out
}

$vhdBytes = 64MB
$label = 'WINDDSPAN'
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('windd-span-' + [guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($tmp) | Out-Null
$vhdA = Join-Path $tmp 'a.vhd'
$vhdB = Join-Path $tmp 'b.vhd'
$a = $null; $b = $null; $letter = $null

try {
  # ---------------- fixture ----------------
  New-FixedVhd -Path $vhdA -ZeroBytes $vhdBytes | Out-Null
  New-FixedVhd -Path $vhdB -ZeroBytes $vhdBytes | Out-Null
  $a = (Mount-TestVhd -Path $vhdA -ReadWrite).Number
  $b = (Mount-TestVhd -Path $vhdB -ReadWrite).Number
  Assert-VhdDisk -Path $vhdA -DiskNumber $a -SizeBytes $vhdBytes
  Assert-VhdDisk -Path $vhdB -DiskNumber $b -SizeBytes $vhdBytes
  Invoke-Diskpart 'create' @(
    "select disk $a", 'online disk noerr', 'attributes disk clear readonly noerr', 'convert mbr noerr', 'convert dynamic',
    "select disk $b", 'online disk noerr', 'attributes disk clear readonly noerr', 'convert mbr noerr', 'convert dynamic',
    "create volume simple size=32 disk=$a",
    "extend size=32 disk=$b",
    "format fs=ntfs label=$label quick",
    'assign') | Out-Null

  $deadline = [DateTime]::UtcNow.AddSeconds(60)
  $vol = $null
  while ([DateTime]::UtcNow -lt $deadline -and -not $vol) {
    $vol = Get-Volume -ErrorAction SilentlyContinue | Where-Object { $_.FileSystemLabel -eq $label -and $_.DriveLetter } | Select-Object -First 1
    if (-not $vol) { Start-Sleep -Milliseconds 500 }
  }
  if (-not $vol) { throw "timed out waiting for the $label volume" }
  $letter = "$($vol.DriveLetter)"
  $spell = "vol:$letter"
  Write-Host "span fixture: disks $a and $b, $spell"

  $extents = Get-VolumeExtents $letter
  Vector 'oracle: the volume has two extents, so the two-call path runs' ($extents.Count -eq 2) "count=$($extents.Count)"
  Vector "oracle: the extents are on disks $a and $b" `
    ((@($extents | ForEach-Object Disk | Sort-Object) -join ',') -eq (@($a, $b | Sort-Object) -join ',')) ($extents | Out-String)
  $total = [int64] 0
  foreach ($e in $extents) { $total += $e.Length }

  # ---------------- elevated: the extents route ----------------
  $elev = & $exe list 2>&1 | Out-String
  $elevExit = $LASTEXITCODE
  [IO.File]::WriteAllText((Join-Path $results 'span_e2e_list_elevated.txt'), $elev)
  Write-Host '--- windd list (elevated) ---'
  Write-Host $elev
  Vector 'elevated windd list exits 0' ($elevExit -eq 0) "exit=$elevExit"
  $rows = Get-ListRows $elev
  foreach ($e in $extents) {
    $other = if ($e.Disk -eq $a) { $b } else { $a }
    $mine = @($rows | Where-Object { $_.Kind -eq 'vol' -and $_.Disk -eq $e.Disk -and $_.Line -match ('^  ' + $spell + '\s') })
    Vector "elevated: $spell is listed once under disk:$($e.Disk)" ($mine.Count -eq 1) "rows: $($mine | ForEach-Object Line)"
    if ($mine.Count -eq 1) {
      Vector "elevated: disk:$($e.Disk) shows offset $($e.Offset)" ($mine[0].Line -match "\boff\s+$($e.Offset)\b") $mine[0].Line
      Vector "elevated: disk:$($e.Disk) shows length $($e.Length)" ($mine[0].Line -match "\blen\s+$($e.Length)\b") $mine[0].Line
      Vector "elevated: disk:$($e.Disk) says spanned with disk $other" ($mine[0].Line -match "spanned with disk $other\b") $mine[0].Line
      Vector "elevated: the row under disk:$($e.Disk) carries no problem" ($mine[0].Line -notmatch ' ! ') $mine[0].Line
    }
  }
  $unmappedHere = @($rows | Where-Object { $_.Kind -eq 'trailing' -and $_.Line.Contains($spell) })
  Vector "elevated: $spell is not in a trailing section" ($unmappedHere.Count -eq 0) ($unmappedHere | ForEach-Object Line)

  # ---------------- the spelling reads across the join ----------------
  $o = & $exe "if=$spell" 'of=nul' 'bs=1M' 2>&1 | Out-String
  $copyExit = $LASTEXITCODE
  Vector "whole read of $spell exits 0" ($copyExit -eq 0) "exit=$copyExit $($o.Trim())"
  Vector "whole read of $spell copies the extents' $total bytes" ($o -match "\b$total\b") $o.Trim()

  # ---------------- demoted: issue #1's measurement ----------------
  $who = Invoke-Demoted -FilePath 'whoami.exe' -ArgumentList '/groups'
  Vector "demoted process ($($who.TokenKind) via $($who.Method)) lacks the high integrity label" `
    ($who.ExitCode -eq 0 -and $who.StdOut -notmatch 'S-1-16-12288') "exit=$($who.ExitCode) $($who.StdErr)"
  $run = Invoke-Demoted -FilePath $exe -ArgumentList @('list')
  [IO.File]::WriteAllText((Join-Path $results 'span_e2e_list_demoted.txt'), $run.StdOut)
  Write-Host '--- windd list (demoted) ---'
  Write-Host $run.StdOut
  Vector 'demoted windd list exits 0 with nothing on stderr' `
    ($run.ExitCode -eq 0 -and $run.StdErr.Trim().Length -eq 0) "exit=$($run.ExitCode) stderr=$($run.StdErr.Trim())"
  $drows = Get-ListRows $run.StdOut
  $mapped = @($drows | Where-Object { $_.Kind -eq 'vol' -and $null -ne $_.Disk -and $_.Line -match ('^  ' + $spell + '\s') })
  $refused = @($drows | Where-Object { $_.Kind -in 'vol', 'trailing' -and $null -eq $_.Disk -and $_.Line -match ('^  ' + $spell + '\s') })
  if ($mapped.Count -gt 0) {
    Write-Host "MEASURED: a demoted token opens the spanned volume; mapped through its extents"
    Vector "demoted: $spell is under both disks" `
      ((@($mapped | ForEach-Object Disk | Sort-Object) -join ',') -eq (@($a, $b | Sort-Object) -join ',')) ($mapped | ForEach-Object Line)
  } else {
    Write-Host "MEASURED: a demoted token is refused the spanned volume; the fallback cannot map it"
    Vector "demoted: $spell has one unmapped row" ($refused.Count -eq 1) ($refused | ForEach-Object Line)
    if ($refused.Count -eq 1) {
      Vector 'demoted: the row names the refused open' ($refused[0].Line -match 'opening volume') $refused[0].Line
      Vector 'demoted: the row gives the elevation hint' ($refused[0].Line -match 'elevat|[Aa]dministrator') $refused[0].Line
    }
  }
} catch {
  Write-Host "FAIL exception: $($_.Exception.Message)"
  Write-Host $_.ScriptStackTrace
  $failures++
} finally {
  try { Remove-DemotionUser } catch { Write-Host "warning: Remove-DemotionUser: $($_.Exception.Message)" }
  try {
    if ($letter) { Invoke-Diskpart 'delete' @("select volume $letter", 'delete volume') -Tolerate | Out-Null }
    foreach ($n in @($a, $b)) {
      if ($null -ne $n) { Invoke-Diskpart "basic$n" @("select disk $n", 'convert basic') -Tolerate | Out-Null }
    }
  } catch { Write-Host "warning: span teardown: $($_.Exception.Message)" }
  foreach ($v in @($vhdA, $vhdB)) {
    try { Dismount-TestVhd -Path $v } catch { Write-Host "warning: could not detach ${v}: $($_.Exception.Message)" }
  }
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

if ($failures -gt 0) { Write-Host "SPAN-E2E: FAIL ($failures)"; exit 1 }
Write-Host 'SPAN-E2E: PASS'
