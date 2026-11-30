# device_relaunch_e2e.ps1 - RFC-0009 s5b gate: the relaunch plumbing on the host.
# A device write through the relaunch with the seam exe (bin\seam\windd.exe),
# every row through ptyrun. Requires elevation (the runner is an administrator
# with UAC off, so the product ShellExecuteExW `runas` launcher starts the
# elevated child with no dialog and the child attaches: fact f), bin\windd.exe,
# bin\seam\windd.exe and bin\ptyrun.exe (dev.ps1 build).
#
# The seam exe is the product exe plus fault hooks. The marker `.limited.` in
# the source file's name makes the run answer a limited token on an interactive
# desktop, so a device target needs administrator rights and the run relaunches
# through the PRODUCT launcher (no `.ctlaunch.`: that marker is the container's
# CreateProcessW stand-in, which this script never asks for). The child is a
# real elevated windd that attaches to ptyrun's pseudo console.
#
# Fixtures: a copy of one 64 MiB NTFS VHD per row that needs a mounted volume
# (the locks, the dismount, the update and the unlock are traced only then),
# attached READ-WRITE. The image is 64 MiB of random bytes with no table, so
# Windows mounts nothing after the write and the whole disk reads back
# byte-exact. The bus is BusTypeFileBackedVirtual, so every row passes
# --allow-fixed.
#
# Rows (the child's lines follow the parent's `elevate via=relaunch` line in the
# one trace file; the child writes the parent's WINDD_TRACE path):
#   R1  a wrong token typed at the prompt: the child reads it (exit 1, "not
#       confirmed", no lock), which is the proof that a typed line reaches the
#       child; the right token then writes the image: exit 0, byte-exact
#       readback, trace order xfer < every lock < dismount < flush < update <
#       every unlock.
#   R2  Ctrl+C at the prompt (--ctrl-c-on): exit 4, no lock, ptyrun's code (the
#       parent's) 4, the disk unchanged.
#   R3  a press at the notice, before or as the child attaches: exit 4, no lock.
#   R4  Ctrl+C mid-copy (--ctrl-c-after): exit 4, `stop via=console`, a clean
#       tail (flush, update, unlock).
#   R5  CTRL_BREAK mid-copy (--break-after): ptyrun sends it to its child's
#       process group only. The `runas` child is created by AppInfo and is
#       outside that group when the trace says `stop via=parent-event` (the
#       break reached the parent alone and the stop channel carried it); the
#       group is shared when the trace says `stop via=console` (the break
#       reached both), and the script says so: the event-only proof is then
#       s4a's container row. Either way exit 4 with a clean tail. The observed
#       branch prints as `BREAK-GROUP:`.
#   R6  the parent killed mid-copy: the child's trace ends `stop via=parent-death`,
#       flush, update, unlock, and no windd is left.
#   R7  --yes with --stderr-file: the file holds `locked and dismounted` and the
#       summary.
#   R8  a second press mid-copy (two --ctrl-c-after values): the parent ends with
#       status 0xC000013A (the child's) and there is no `without a result` line.
#   R9  a device source (if=disk:N of=out.limited.needsrc.bin): the markers are read from#       either operand's name, so the run relaunches; the file matches the disk bytes.
# Ends with DEVICE-RELAUNCH-E2E: PASS.
$ErrorActionPreference = 'Stop'

$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  [Console]::Error.WriteLine('device_relaunch_e2e: this script must run from an elevated shell')
  exit 1
}
. "$PSScriptRoot\New-FixedVhd.ps1"

$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$exe = Join-Path $repo 'bin\windd.exe'
$seam = Join-Path $repo 'bin\seam\windd.exe'
$ptyrun = Join-Path $repo 'bin\ptyrun.exe'
Import-Module "$PSScriptRoot\WinddBuild.psm1" -Force
Import-Module "$PSScriptRoot\HostRun.psm1" -Force
Assert-WinddBuild -Exe $exe -Repo $repo -Ptyrun -Seam | Out-Null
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

$tmp = Join-Path ([IO.Path]::GetTempPath()) ('windd-relaunch-' + [guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($tmp) | Out-Null
$runSeconds = 120
Initialize-HostRun -Exe $seam -Tmp $tmp -Results $results -Prefix 'device_relaunch_e2e' `
  -AssertVhdDisk { param($p, $n, $s) Assert-VhdDisk -Path $p -DiskNumber $n -SizeBytes $s }

$diskBytes = 64MB
$savedInterval = $env:WINDD_PROGRESS_INTERVAL_MS

# The seam exe in ptyrun's pseudo console with ptyrun's own options first. The
# console merges the two streams; Output is that stream.
function Invoke-SeamPty([string] $label, [string[]] $PtyArgs, [string[]] $SeamArgs) {
  $t = New-TracePath $label
  $out = ''
  $code = -1
  try {
    $out = & $ptyrun @PtyArgs '--timeout' "$runSeconds" '--' $seam @SeamArgs | Out-String
    $code = $LASTEXITCODE
  } finally { $r = Complete-Run $t $code $out '' }
  $r
}

# The same, started and not waited for (the parent-death row polls it).
function Start-SeamPty([string] $label, [string[]] $PtyArgs, [string[]] $SeamArgs) {
  $t = New-TracePath $label
  $outFile = Join-Path $tmp ("pty{0}.out.txt" -f $t.Seq)
  $errFile = Join-Path $tmp ("pty{0}.err.txt" -f $t.Seq)
  $all = @($PtyArgs) + @('--timeout', "$runSeconds", '--', $seam) + @($SeamArgs)
  $p = Start-Process -FilePath $ptyrun -NoNewWindow -PassThru -RedirectStandardOutput $outFile -RedirectStandardError $errFile `
    -ArgumentList @($all | ForEach-Object { Format-ProcessArg $_ })
  $null = $p.Handle
  Remove-Item Env:\WINDD_TRACE -ErrorAction SilentlyContinue
  [pscustomobject]@{ Process = $p; T = $t; OutFile = $outFile }
}

function Get-TraceIndex([string[]] $trace, [string] $prefix, [int] $from = 0) {
  $all = @()
  for ($i = $from; $i -lt $trace.Count; $i++) { if ($trace[$i].StartsWith($prefix)) { $all += $i } }
  , $all
}

# The write's order in the lines after the parent's `elevate via=relaunch`:
# xfer, then every lock, then the dismount, flush, update, and every unlock.
function Test-WriteOrder($run, [int] $disk) {
  $t = @($run.Trace)
  $e = Get-TraceIndex $t 'elevate via=relaunch'
  if ($e.Count -ne 1) { return $false }
  $iX = Get-TraceIndex $t 'xfer ' $e[0]
  $iL = Get-TraceIndex $t 'lock ' $e[0]
  $iD = Get-TraceIndex $t 'dismount ' $e[0]
  $iF = Get-TraceIndex $t 'flush role=dst' $e[0]
  $iU = Get-TraceIndex $t "update disk=$disk" $e[0]
  $iN = Get-TraceIndex $t 'unlock ' $e[0]
  if (-not ($iX.Count -eq 1 -and $iL.Count -ge 1 -and $iD.Count -eq 1 -and $iF.Count -eq 1 -and $iU.Count -eq 1 -and $iN.Count -ge 1)) { return $false }
  $lockMax = ($iL | Measure-Object -Maximum).Maximum
  $unlockMin = ($iN | Measure-Object -Minimum).Minimum
  $e[0] -lt $iX[0] -and $iX[0] -lt $iL[0] -and $lockMax -lt $iD[0] -and $iD[0] -lt $iF[0] -and $iF[0] -lt $iU[0] -and $iU[0] -lt $unlockMin
}

function Test-NoLock($run) { (Get-TraceLine $run 'lock ').Count -eq 0 }

function Get-StopWords($run) { @(Get-TraceLine $run 'stop ' | ForEach-Object { $_ }) -join ' | ' }

$template = Join-Path $tmp 'template.vhd'
$mounted = New-Object System.Collections.Generic.List[string]
# A fresh copy of the formatted VHD, attached read-write with its volume up.
function New-Fixture([string] $name) {
  $vhd = Join-Path $tmp "$name.vhd"
  Copy-Item -LiteralPath $template -Destination $vhd
  $m = Mount-TestVhd -Path $vhd -ReadWrite
  $mounted.Add($vhd)
  Set-FixtureWritable -Path $vhd -Number $m.Number -SizeBytes $diskBytes
  Wait-FixtureVolume $m.Number | Out-Null
  Write-Host "fixture ${name}: PhysicalDrive$($m.Number)"
  [pscustomobject]@{ Vhd = $vhd; Number = $m.Number }
}
function Remove-Fixture($f) {
  Dismount-TestVhd -Path $f.Vhd
  $mounted.Remove($f.Vhd) | Out-Null
}

try {
  New-FormattedVhd -Path $template -SizeBytes $diskBytes | Out-Null
  $image = New-Object byte[] $diskBytes
  [Random]::new(9091).NextBytes($image)
  $image[510] = 0; $image[511] = 0       # never an MBR signature: Windows must keep seeing a raw disk
  $imageHash = Get-Hash $image
  # `.limited.` makes the run answer a limited token: the device target then needs
  # administrator rights and the run relaunches. Nothing else is faked.
  $img = Join-Path $tmp 'image.limited.bin'
  [IO.File]::WriteAllBytes($img, $image)

  # ---------------- R1: the typed token, the write, the order ----------------
  $a = New-Fixture 'a'
  $n = $a.Number
  $r = Invoke-SeamPty 'wrong token' @('--answer', 'wrong', '--answer-on', 'to write disk') @("if=$img", "of=disk:$n", '--allow-fixed')
  $prompt = Get-PromptToken $r.Output
  $detail = "code=$($r.Code) output=$($r.Output.Trim()) trace=$($r.Trace -join ' | ')"
  Vector 'R1 wrong token: the run relaunched (elevate via=relaunch) and the prompt names the disk' `
    ((Get-TraceLine $r 'elevate via=relaunch').Count -eq 1 -and $null -ne $prompt -and $prompt.Disk -eq $n) $detail
  Vector 'R1 wrong token: the child read the typed line (exit 1, not confirmed), no lock' `
    ($r.Code -eq 1 -and $r.Output.Contains('not confirmed') -and (Test-NoLock $r)) $detail
  Vector 'R1 wrong token: the disk is unchanged' ((Get-Hash (Read-PhysicalDisk $n $diskBytes)) -ne $imageHash)
  if ($null -eq $prompt) { throw 'no prompt line was printed; the token rows cannot run' }
  $token = $prompt.Token
  Write-Host "prompt token: '$token'"

  $r = Invoke-SeamPty 'right token' @('--answer', $token, '--answer-on', 'to write disk') @("if=$img", "of=disk:$n", '--allow-fixed')
  $detail = "code=$($r.Code) output=$($r.Output.Trim()) trace=$($r.Trace -join ' | ')"
  Vector 'R1 right token: exit 0 through the relaunch' ($r.Code -eq 0) $detail
  Vector 'R1 right token: the trace order after the relaunch line: xfer < every lock < dismount < flush < update < every unlock' `
    (Test-WriteOrder $r $n) $detail
  Vector 'R1 right token: the disk reads back byte-exact' ((Get-Hash (Read-PhysicalDisk $n $diskBytes)) -eq $imageHash)

  # ---------------- R2 and R3: a press before any lock ----------------
  # The disk now holds the image, so a refused write leaves its hash.
  $r = Invoke-SeamPty 'ctrl-c at the prompt' @('--ctrl-c-on', 'to write disk') @("if=$img", "of=disk:$n", '--allow-fixed')
  $detail = "code=$($r.Code) output=$($r.Output.Trim()) trace=$($r.Trace -join ' | ')"
  Vector 'R2 Ctrl+C at the prompt: exit 4 (the parent mirrors the child), no lock line' ($r.Code -eq 4 -and (Test-NoLock $r)) $detail
  Vector 'R2 Ctrl+C at the prompt: the disk is unchanged' ((Get-Hash (Read-PhysicalDisk $n $diskBytes)) -eq $imageHash)

  $r = Invoke-SeamPty 'ctrl-c at the notice' @('--ctrl-c-on', 'approve the elevation prompt') @("if=$img", "of=disk:$n", '--allow-fixed')
  $detail = "code=$($r.Code) output=$($r.Output.Trim()) trace=$($r.Trace -join ' | ')"
  Vector 'R3 Ctrl+C at the notice: exit 4, no lock line' ($r.Code -eq 4 -and (Test-NoLock $r)) $detail
  Vector 'R3 Ctrl+C at the notice: the disk is unchanged' ((Get-Hash (Read-PhysicalDisk $n $diskBytes)) -eq $imageHash)
  Remove-Fixture $a

  # ---------------- R4 and R5: a stop mid-copy ----------------
  $slow = @('--yes', 'bs=512', '--transfer-size=512', 'status=progress')
  $env:WINDD_PROGRESS_INTERVAL_MS = '1'
  try {
    foreach ($mode in @('ctrl-c', 'break')) {
      $f = New-Fixture $mode
      $fn = $f.Number
      $flag = if ($mode -eq 'ctrl-c') { '--ctrl-c-after' } else { '--break-after' }
      $r = Invoke-SeamPty "$mode mid-copy" @($flag, "$(4MB)") (@("if=$img", "of=disk:$fn", '--allow-fixed') + $slow)
      $detail = "code=$($r.Code) output=$($r.Output.Trim()) trace=$($r.Trace -join ' | ')"
      $outRecs = -1
      if ($r.Output -match '(\d+)\+0 records out') { $outRecs = [long]$Matches[1] }
      $stops = Get-StopWords $r
      Vector "R$(if ($mode -eq 'ctrl-c') { 4 } else { 5 }) $mode mid-copy: exit 4 with a partial copy in the summary" `
        ($r.Code -eq 4 -and $outRecs -gt 0 -and $outRecs -lt ($diskBytes / 512)) "records out=$outRecs $detail"
      Vector "R$(if ($mode -eq 'ctrl-c') { 4 } else { 5 }) $mode mid-copy: a clean tail (xfer, locks, dismount, flush, update, unlock in order)" `
        (Test-WriteOrder $r $fn) $detail
      if ($mode -eq 'ctrl-c') {
        Vector 'R4 Ctrl+C mid-copy: the stop is traced `stop via=console`' ($stops -eq 'stop via=console') "stops=$stops"
      } else {
        if ($stops -eq 'stop via=parent-event') {
          Write-Host 'BREAK-GROUP: the runas child is outside ptyrun''s process group: the break reached the parent alone and the child stopped through the parent''s event (stop via=parent-event)'
          Vector 'R5 CTRL_BREAK mid-copy: the break reached the parent alone and the child took it as stop via=parent-event' $true
        } elseif ($stops -match 'stop via=console') {
          Write-Host 'BREAK-GROUP: the runas child shares ptyrun''s process group: the break reached both processes (stop via=console), so the event path is not isolated on the host; its proof is s4a''s container row'
          Vector 'R5 CTRL_BREAK mid-copy: the group is shared and the break took the child as stop via=console' $true
        } else {
          Vector 'R5 CTRL_BREAK mid-copy: the stop is traced stop via=parent-event or stop via=console' $false "stops=$stops"
        }
      }
      Remove-Fixture $f
    }

    # ---------------- R6: the parent killed mid-copy ----------------
    $f = New-Fixture 'kill'
    $fn = $f.Number
    $h = Start-SeamPty 'parent killed mid-copy' @() (@("if=$img", "of=disk:$fn", '--allow-fixed') + $slow)
    $tracePath = $h.T.Path
    $deadline = [DateTime]::UtcNow.AddSeconds(90)
    $parentPid = 0
    $childPid = 0
    $copied = $false
    $probeFrom = 512KB; $probeLen = 512KB      # the image's bytes [512 KiB, 1 MiB) on the disk: the copy is past them
    $probeWant = Get-Hash ([byte[]]$image[$probeFrom..($probeFrom + $probeLen - 1)])
    while ([DateTime]::UtcNow -lt $deadline -and -not $h.Process.HasExited) {
      $has = (Test-Path -LiteralPath $tracePath) -and (@(Get-Content -LiteralPath $tracePath) -match '^xfer ').Count -gt 0
      if ($has -and -not $copied) {
        $disk = Read-PhysicalDisk $fn ($probeFrom + $probeLen)
        $copied = (Get-Hash ([byte[]]$disk[$probeFrom..($probeFrom + $probeLen - 1)])) -eq $probeWant
      }
      if ($has -and $copied) {
        $procs = @(Get-CimInstance Win32_Process -Filter "Name='windd.exe'" | Where-Object { $_.ExecutablePath -eq $seam })
        $ids = @($procs | ForEach-Object { [int] $_.ProcessId })
        $pp = @($procs | Where-Object { $_.ParentProcessId -notin $ids })
        $cc = @($procs | Where-Object { $_.ParentProcessId -in $ids })
        if ($pp.Count -eq 1 -and $cc.Count -eq 1) { $parentPid = [int] $pp[0].ProcessId; $childPid = [int] $cc[0].ProcessId; break }
      }
      Start-Sleep -Milliseconds 50
    }
    Vector 'R6 parent killed: the kill was mid-copy (data already on the disk, one parent windd and one child windd found)' ($copied -and $parentPid -gt 0 -and $childPid -gt 0) "the kill was not mid-copy: copied=$copied parent=$parentPid child=$childPid"
    if ($parentPid -gt 0) {
      Stop-Process -Id $parentPid -Force
      $gone = $false
      $end = [DateTime]::UtcNow.AddSeconds(30)
      while ([DateTime]::UtcNow -lt $end) {
        if (-not (Get-Process -Id $childPid -ErrorAction SilentlyContinue)) { $gone = $true; break }
        Start-Sleep -Milliseconds 100
      }
      Vector 'R6 parent killed: the child exits by itself' $gone "child=$childPid still running after 30 s"
    }
    if (-not $h.Process.WaitForExit(60000)) { & taskkill.exe /T /F /PID $h.Process.Id | Out-Null }
    $r = Complete-Run $h.T 0 '' ''
    $detail = "trace=$($r.Trace -join ' | ')"
    $stops = Get-StopWords $r
    Vector 'R6 parent killed: the child traced `stop via=parent-death`' ($stops -eq 'stop via=parent-death') "stops=$stops"
    Vector 'R6 parent killed: the child ran its tail (flush < update < unlock, in order)' (Test-WriteOrder $r $fn) $detail
    $left = @(Get-CimInstance Win32_Process -Filter "Name='windd.exe'" | Where-Object { $_.ExecutablePath -eq $seam })
    Vector 'R6 parent killed: no windd process is left' ($left.Count -eq 0) "left=$($left.ProcessId -join ',')"
    Remove-Fixture $f
  } finally {
    if ($null -eq $savedInterval) { Remove-Item Env:\WINDD_PROGRESS_INTERVAL_MS -ErrorAction SilentlyContinue } else { $env:WINDD_PROGRESS_INTERVAL_MS = $savedInterval }
  }

  # ---------------- R7: --yes with stderr on a file ----------------
  $f = New-Fixture 'yes'
  $fn = $f.Number
  $errFile = Join-Path $tmp 'stderr.txt'
  $r = Invoke-SeamPty '--yes with --stderr-file' @('--stderr-file', $errFile) @("if=$img", "of=disk:$fn", '--allow-fixed', '--yes')
  $errText = if (Test-Path -LiteralPath $errFile) { Get-Content -LiteralPath $errFile -Raw } else { '' }
  $detail = "code=$($r.Code) console=$($r.Output.Trim()) stderr=$errText trace=$($r.Trace -join ' | ')"
  Vector 'R7 --yes with --stderr-file: exit 0' ($r.Code -eq 0) $detail
  Vector 'R7 --yes with --stderr-file: the file holds the `locked and dismounted` line' ($errText.Contains('locked and dismounted')) $detail
  Vector 'R7 --yes with --stderr-file: the file holds the summary' ($errText -match 'records out' -and $errText -match 'copied,') $detail
  Vector 'R7 --yes with --stderr-file: the disk reads back byte-exact' ((Get-Hash (Read-PhysicalDisk $fn $diskBytes)) -eq $imageHash)
  Remove-Fixture $f

  # ---------------- R8: a second press mid-copy ----------------
  # Two presses at the same progress, back to back: the first starts the child's stop, the second
  # is the default handler's end (STATUS_CONTROL_C_EXIT) of the child, and the parent
  # (stopped) ends with the same status. The parent reads the status from the child's
  # process, so its code is also the child's. No `without a result` line: that is the
  # words of a child's second press with the parent's stop NOT set.
  $env:WINDD_PROGRESS_INTERVAL_MS = '1'
  try {
    $f = New-Fixture 'twice'
    $fn = $f.Number
    $r = Invoke-SeamPty 'second press mid-copy' @('--ctrl-c-after', "$(2MB)", '--ctrl-c-after', "$(2MB)") (@("if=$img", "of=disk:$fn", '--allow-fixed') + $slow)
    $detail = "code=$($r.Code) output=$($r.Output.Trim()) trace=$($r.Trace -join ' | ')"
    Vector 'R8 second press mid-copy: both processes end with status 0xC000013A (the parent mirrors the child)' `
      ($r.Code -eq -1073741510 -or $r.Code -eq 3221225786) $detail
    Vector 'R8 second press mid-copy: no `without a result` line' (-not $r.Output.Contains('without a result')) $detail
    Remove-Fixture $f
  } finally {
    if ($null -eq $savedInterval) { Remove-Item Env:\WINDD_PROGRESS_INTERVAL_MS -ErrorAction SilentlyContinue } else { $env:WINDD_PROGRESS_INTERVAL_MS = $savedInterval }
  }

  # ---------------- R9: a device source ----------------
# `if=disk:N of=out.limited.needsrc.bin`: the markers are read from either operand's name, so  # the destination file carries the faked limited token and `.needsrc.` (the source is a  # device that needs): the run relaunches, the child reads the disk and the file matches  # the disk's bytes.
  $f = New-Fixture 'source'
  $fn = $f.Number
  $diskNow = Read-PhysicalDisk $fn $diskBytes
  $outBin = Join-Path $tmp 'out.limited.needsrc.bin'
  $r = Invoke-SeamPty 'device source' @() @("if=disk:$fn", "of=$outBin", 'bs=1M', 'count=64')
  $detail = "code=$($r.Code) output=$($r.Output.Trim()) trace=$($r.Trace -join ' | ')"
  Vector 'R9 device source: the run relaunched (elevate via=relaunch)' ((Get-TraceLine $r 'elevate via=relaunch').Count -eq 1) $detail
  Vector 'R9 device source: exit 0' ($r.Code -eq 0) $detail
  $got = if (Test-Path -LiteralPath $outBin) { [IO.File]::ReadAllBytes($outBin) } else { [byte[]]@() }
  Vector 'R9 device source: the output file matches the disk bytes' ($got.Length -eq $diskBytes -and (Get-Hash $got) -eq (Get-Hash $diskNow)) "length=$($got.Length)"
  Remove-Fixture $f
} catch {
  Write-Host "FAIL exception: $($_.Exception.Message)"
  Write-Host $_.ScriptStackTrace
  $failures++
} finally {
  Remove-Item Env:\WINDD_TRACE -ErrorAction SilentlyContinue
  if ($null -eq $savedInterval) { Remove-Item Env:\WINDD_PROGRESS_INTERVAL_MS -ErrorAction SilentlyContinue } else { $env:WINDD_PROGRESS_INTERVAL_MS = $savedInterval }
  foreach ($v in @($mounted.ToArray())) {
    try { Dismount-TestVhd -Path $v } catch { Write-Host "warning: could not detach ${v}: $($_.Exception.Message)" }
  }
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

if ($failures -gt 0) { Write-Host "DEVICE-RELAUNCH-E2E: FAIL ($failures)"; exit 1 }
Write-Host 'DEVICE-RELAUNCH-E2E: PASS'
