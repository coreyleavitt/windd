# session.ps1 - the RFC-0003 bench session as one elevated command: s2's grids
# and red baseline, s12's same-shape cells, s19's queue-depth cells, s12's
# device_write_e2e host gate, and s10's CancelIoEx latency. Everything measured
# or recorded for those slices comes from one run on one sha.
#
#   pwsh -NoProfile -File bench\session.ps1          (from an ELEVATED shell)
#   pwsh -NoProfile -Command "& .\bench\session.ps1 -Only s20,disk0"   (a rerun of some groups)
#   pwsh -NoProfile -Command "& .\bench\session.ps1 -Only disk0 -Quiesce"   (the session quiets the host)
#
# -Only takes a list, and -File passes a comma list as one string, which fails
# the parameter's validation: name more than one group with the -Command form.
# A rerun that needs a quiet host: without -Quiesce the session prints how
# (Stop-Service WSearch, Defender real-time protection off) and changes neither.
# With -Quiesce it quiets the host itself and puts it back (see -Quiesce below).
#
# What it does, in order:
#   preflight   elevation; a clean tree; one `dev.ps1 test bench/build_cancelprobe.nim`
#               container build (bin\windd.exe, bin\ptyrun.exe, bin\bench\cancelprobe.exe),
#               then Assert-WinddBuild (the exe names HEAD and is not -dirty); the
#               stick, found as the single USB disk that is neither system nor boot,
#               and its number and size confirmed by you before anything writes to it;
#               the quiesce record (Windows Search, Defender, mains power).
#   s2          compare.ps1 -Regrid disk:0; -Regrid disk:1 -Flat; -Default disk:0
#               (the baseline; at queue depth 1 it was red, since s20 it is the default's cell)
#   s12         -Shape: disk:0 to null; file to the stick (a write; the stick is
#               wiped first, diskspd cannot write into a mounted volume); the
#               stick to null; and the ungated figures: the stick to a file and
#               disk:0 to a file (their scratch file is on the system drive and
#               windd's target is an extending file: outside the RFC's gate)
#   s19         -Shape -Transfer 1M -QueueDepth 2 and 8, disk:0 to null
#   s20         -Default (windd at default operands, queue depth 8, against the
#               cached grid's nominated cell) on disk:0 to null and on the stick
#               to null; a missing grid cache is made first (-Regrid, the stick -Flat);
#               then the stick's two copy cells at default operands (file to the
#               stick, wiping it, gated; the stick to a file, an ungated figure),
#               whose reference on the flat stick grid is the copy reference at
#               windd's default shape
#   disk0       not in the default set: s12's disk:0 to null at depth 1 and s19's
#               depth 2 and 8 cells again, for a rerun on a quiesced host
#   gate        tests\host\device_e2e.ps1, device_write_e2e.ps1 (VHD fixtures; the stick
#               is untouched) and awake_e2e.ps1 (a 40 GiB read of disk:0 to null)
#   s10         the stick is re-formatted (FAT32) so there is a volume to lock,
#               then bin\bench\cancelprobe.exe: lock and dismount, an in-flight
#               16 MiB overlapped write, CancelIoEx, the time to the reaped
#               completion, 7 repeats, median and max
#
# A step that errors is recorded and the session goes on. The stick's contents
# are destroyed. Output: bench\results\session-<stamp>\ holds transcript.txt,
# summary.md (every verdict and figure, with the windd --version sha) and a copy
# of each compare run's .md and .csv. Each step's result is compared with its
# Expect; the last line is `SESSION: PASS windd <version>` or `SESSION: FAIL
# <n mismatches, aborted, host not quiet and/or ran noisy by choice> windd <version>`,
# so a session on a host that was not quiet never reads as a plain PASS; also the summary's first line,
# and the exit code is 0 for PASS and 1 for FAIL (or for any Stop-Session refusal).
# The window waits for a key at the end unless -NoPause is given.
[CmdletBinding()]
param(
  [int] $Repeats = 7,
  [int] $CancelAfterMs = 200,
  # The step groups to run, for a rerun of what an earlier session lost:
  # s2 (grids, red baseline), s12 (same-shape cells), s19, s20 (default-target),
  # disk0 (s12's disk:0 to null and s19's depth 2 and 8 cells, for a quiesced
  # rerun; not in the default set), gate (device_e2e, device_write_e2e, awake_e2e), s10 (cancel latency).
  [ValidateSet('s2', 's12', 's19', 's20', 'disk0', 'gate', 's10')]
  [string[]] $Only = @('s2', 's12', 's19', 's20', 'gate', 's10'),
  # Quiet the host for the session and restore it after, whatever the ending
  # (an error, Ctrl+C, an abort): Windows Search is disabled and stopped, and
  # Defender real-time protection is turned off both now (Set-MpPreference) and
  # by policy (HKLM\SOFTWARE\Policies\Microsoft\Windows Defender\Real-Time
  # Protection\DisableRealtimeMonitoring = 1), since Windows turns the preference
  # back on by itself. The policy takes effect only with Tamper Protection off.
  # Restoring removes the policy and turns the preference back on, but Defender
  # keeps a policy it has loaded: after a long session (2026-11-23, about two
  # hours) real-time stayed off through Set-MpPreference and gpupdate. The
  # session then warns; the Windows Security toggle or a reboot turns it back on.
  # Before each compare cell the host is checked again: a setting Windows has
  # reverted is re-applied once, and a host still not quiet ends the session's
  # steps there (recorded), rather than measuring noise. The original states and
  # every change are in the transcript and the summary.
  [switch] $Quiesce,
  # Only restore the host from bench\results\quiesce-restore.json (written before
  # -Quiesce changes anything, deleted after a successful restore) and exit. Every
  # run does this first when the file exists; this switch does nothing else. The
  # record is kept when Defender real-time still reads off after the restore (rerun
  # this switch once it is on), and it names the session that owns it: a record
  # whose session is still running is not replayed, the run stops instead.
  [switch] $RestoreHost,
  # Do not wait for a key at the end (the default keeps an elevated window open).
  [switch] $NoPause
)
$ErrorActionPreference = 'Stop'

$repo = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$windd = Join-Path $repo 'bin\windd.exe'
$probe = Join-Path $repo 'bin\bench\cancelprobe.exe'

function Stop-Session([string] $msg) {
  [Console]::Error.WriteLine("session: $msg")
  exit 1
}

# ---- preflight, part 1: nothing is touched yet ----

$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
  [Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) {
  Stop-Session 'this session reads and writes raw disks and must run from an ELEVATED shell (start pwsh as administrator, then run: pwsh -NoProfile -File bench\session.ps1)'
}
Import-Module (Join-Path $PSScriptRoot 'Compare.psm1') -Force
Import-Module (Join-Path $repo 'tests\host\WinddBuild.psm1') -Force

# ---- the host's restore record: put the host back before anything else ----
# A previous -Quiesce session that was closed or killed left Windows Search
# disabled and the Defender policy set, and its original state only in
# bench\results\quiesce-restore.json. Restoring from it is the first thing every
# run does; -RestoreHost does only that.

$transcript = $null
$preLog = [Collections.Generic.List[string]]::new()   # lines logged before the transcript exists
function Write-Log([string] $line) {
  Write-Host $line
  if ($transcript) { Add-Content -LiteralPath $transcript -Value $line } else { $preLog.Add($line) }
}
$defKey = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Real-Time Protection'
$svcKey = 'HKLM:\SYSTEM\CurrentControlSet\Services\WSearch'
$restorePath = Join-Path $repo 'bench\results\quiesce-restore.json'
$quiesceLog = [Collections.Generic.List[string]]::new()
function Write-QuiesceLog([string] $line) { Write-Log "quiesce-switch: $line"; $quiesceLog.Add($line) }
function Get-RegValue([string] $key, [string] $name) {
  $p = Get-ItemProperty -LiteralPath $key -Name $name -ErrorAction SilentlyContinue
  if ($p) { $p.$name } else { $null }
}
function Restore-Host($rec) {
  # $rec: the original state (live from -Quiesce, or read from the restore
  # record). True when everything it could restore was restored.
  $ok = $true
  # Defender first: the policy is removed (or put back) before the preference, which it would override.
  try {
    if ($null -eq $rec.PolicyValue) {
      Remove-ItemProperty -LiteralPath $defKey -Name DisableRealtimeMonitoring -ErrorAction SilentlyContinue
      # a key the session created goes too, empty or not it was not there before
      if (-not $rec.PolicyKeyWas) { Remove-Item -LiteralPath $defKey -Recurse -Force -ErrorAction SilentlyContinue }
    }
    else {
      if (-not (Test-Path -LiteralPath $defKey)) { New-Item -Path $defKey -Force | Out-Null }
      Set-ItemProperty -LiteralPath $defKey -Name DisableRealtimeMonitoring -Value ([int]$rec.PolicyValue) -Type DWord
    }
    if ($rec.RtWasOn) {
      Set-MpPreference -DisableRealtimeMonitoring $false
      $deadline = (Get-Date).AddSeconds(30)
      while ((Get-Date) -lt $deadline -and -not (Get-MpComputerStatus).RealTimeProtectionEnabled) { Start-Sleep -Milliseconds 500 }
    }
    $rtNow = [bool](Get-MpComputerStatus).RealTimeProtectionEnabled
    Write-QuiesceLog "restored Defender: policy $(if ($null -eq $rec.PolicyValue) { 'removed' } else { "= $($rec.PolicyValue)" }); real-time now on=$rtNow (was $($rec.RtWasOn))"
    if ($rec.RtWasOn -and -not $rtNow) {
      # not restored: the caller keeps the restore record, so -RestoreHost can retry
      $ok = $false
      Write-QuiesceLog "WARNING DEFENDER REAL-TIME IS STILL OFF: Defender still holds the policy it loaded. Turn Real-time protection on in Windows Security (Virus & threat protection > Manage settings), or reboot; then run bench\session.ps1 -RestoreHost."
    }
  } catch {
    $ok = $false
    Write-QuiesceLog "COULD NOT RESTORE DEFENDER: $($_.Exception.Message)"
    Write-QuiesceLog "  by hand, elevated: Remove-ItemProperty '$defKey' DisableRealtimeMonitoring; Set-MpPreference -DisableRealtimeMonitoring `$false"
  }
  if ($rec.SearchExists) {
    $plan = Get-SearchRestorePlan -StartType $rec.SearchStart -WasRunning ([bool]$rec.SearchRunning)
    try {
      if ($plan.SetStartType) { Set-Service WSearch -StartupType $plan.SetStartType }
      if ($plan.StartService) { Start-Service WSearch }
      Write-QuiesceLog $plan.Message
    } catch {
      $ok = $false
      Write-QuiesceLog "COULD NOT RESTORE WINDOWS SEARCH: $($_.Exception.Message)"
      Write-QuiesceLog "  by hand, elevated: $(if ($plan.SetStartType) { "Set-Service WSearch -StartupType $($plan.SetStartType); " })Start-Service WSearch"
    }
  }
  $ok
}
if (Test-Path -LiteralPath $restorePath) {
  Write-Log "found ${restorePath}: an earlier -Quiesce session did not put the host back; restoring from it first"
  try { $recFile = ConvertFrom-QuiesceRecordJson (Get-Content -Raw -LiteralPath $restorePath) }
  catch { Stop-Session "$restorePath is unreadable or invalid ($($_.Exception.Message)); nothing was replayed. Restore the host by hand, then delete it" }
  # A record whose session is still running is that session's to restore: replaying
  # it here would put the host back under it. Its pid must be alive and have the
  # start time the record names (a reused pid starts at another time).
  $ownerTicks = $null
  if ($recFile.PSObject.Properties['OwnerPid']) {
    $ownerProc = Get-Process -Id ([int]$recFile.OwnerPid) -ErrorAction SilentlyContinue
    if ($ownerProc) { try { $ownerTicks = $ownerProc.StartTime.ToUniversalTime().Ticks } catch { $ownerTicks = $null } }
  }
  if (Test-RecordOwnerAlive -Record $recFile -ProcessStartTicks $ownerTicks) {
    Stop-Session "${restorePath} belongs to a running session (pid $($recFile.OwnerPid)); it restores the host when it ends. Not replayed; wait for it, or end it, then rerun"
  }
  if (Restore-Host $recFile) {
    Remove-Item -LiteralPath $restorePath -Force
    Write-Log "host restored; deleted $restorePath"
  } else { Stop-Session "the host could not be restored from $restorePath (kept); fix it by hand, then rerun" }
} elseif ($RestoreHost) { Write-Log "nothing to restore: ${restorePath} does not exist" }
if ($RestoreHost) { exit 0 }

$dirty = (& git -C $repo status --porcelain 2>&1 | Out-String).Trim()
if ($LASTEXITCODE -ne 0) { Stop-Session "cannot read the git status of ${repo}: $dirty" }
if ($dirty) { Stop-Session "the working tree is not clean; commit or stash first, so the build and every verdict name one sha:`n$dirty" }

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$sessionDir = Join-Path $repo "bench\results\session-$stamp"
New-Item -ItemType Directory -Force $sessionDir | Out-Null
$transcript = Join-Path $sessionDir 'transcript.txt'
$summaryPath = Join-Path $sessionDir 'summary.md'
New-Item -ItemType File -Force $transcript | Out-Null
foreach ($l in $preLog) { Add-Content -LiteralPath $transcript -Value $l }

# One step: its command, its output teed into the transcript, its exit code.
# Never throws; the record is what the summary reads.
$steps = [Collections.Generic.List[object]]::new()
function Invoke-Step([string] $Name, [string] $Expect, [string[]] $Command) {
  Write-Log ''
  Write-Log "==== $Name  ($(Get-Date -Format 'HH:mm:ss'))"
  Write-Log "     > $($Command -join ' ')"
  $lines = [Collections.Generic.List[string]]::new()
  $started = Get-Date
  $code = -1
  $err = ''
  try {
    $ErrorActionPreference = 'Continue'
    & $Command[0] @($Command | Select-Object -Skip 1) 2>&1 | ForEach-Object {
      $l = "$_"
      $lines.Add($l)
      Write-Log $l
    }
    $code = $LASTEXITCODE
  } catch {
    $err = $_.Exception.Message
    Write-Log "step error: $err"
  } finally { $ErrorActionPreference = 'Stop' }
  $secs = [math]::Round(((Get-Date) - $started).TotalSeconds)
  Write-Log "---- $Name exit $code in $secs s"
  $rec = [pscustomobject]@{ Name = $Name; Expect = $Expect; Code = $code; Error = $err; Lines = $lines.ToArray(); Seconds = $secs }
  $steps.Add($rec)
  $rec
}

# ---- preflight, part 2: the build ----

Write-Log "session $stamp on $env:COMPUTERNAME"
Write-Log 'building bin\windd.exe, bin\ptyrun.exe and the cancel probe (one container build)'
$build = Invoke-Step 'build' 'exit 0' @('pwsh', '-NoProfile', '-File', (Join-Path $repo 'dev.ps1'), 'test', 'bench/build_cancelprobe.nim')
if ($build.Code -ne 0) { Stop-Session "the build failed (exit $($build.Code)); see $transcript" }
try { $null = Assert-WinddBuild -Exe $windd -Repo $repo -Ptyrun } catch { Stop-Session $_.Exception.Message }
if (-not (Test-Path -LiteralPath $probe)) { Stop-Session "$probe was not built" }
$vt = Test-WinddVersion ((& $windd --version | Out-String).Trim())
if (-not $vt.Ok) { Stop-Session "windd --version: $($vt.Reason)" }
$version = $vt.Version
Write-Log "windd $version"
$steps.Clear()

# ---- preflight, part 3: the stick ----

$candidates = @(Get-Disk | Where-Object { "$($_.BusType)" -eq 'USB' -and -not $_.IsSystem -and -not $_.IsBoot })
if ($candidates.Count -ne 1) {
  Stop-Session "expected exactly one USB disk that is neither system nor boot, found $($candidates.Count): $((Get-Disk | ForEach-Object { "disk $($_.Number) $($_.FriendlyName) $($_.BusType)" }) -join '; ')"
}
$stick = $candidates[0]
$stickNo = [int]$stick.Number
$parts = @(Get-Partition -DiskNumber $stickNo -ErrorAction SilentlyContinue)
Write-Log ''
Write-Log "The stick: disk $stickNo, $($stick.FriendlyName), $([math]::Round($stick.Size / 1GB, 2)) GiB, $($stick.PartitionStyle), $($parts.Count) partition(s)"
foreach ($p in $parts) {
  $v = $p | Get-Volume -ErrorAction SilentlyContinue
  Write-Log "  partition $($p.PartitionNumber): $([math]::Round($p.Size / 1MB)) MiB $(if ($v) { "$($v.FileSystem) '$($v.FileSystemLabel)' $($p.DriveLetter)" })"
}
try { $stickId = Get-DiskIdentityKey -UniqueId "$($stick.UniqueId)" -SerialNumber "$($stick.SerialNumber)" -Size ([int64]$stick.Size) }
catch { Stop-Session "the stick's identity cannot be recorded: $($_.Exception.Message)" }
Write-Log "Identity recorded for the confirmation: $stickId"
Write-Log "ITS CONTENTS WILL BE DESTROYED. Disk 0 is never written."
$answer = Read-Host "Type the disk number ($stickNo) to confirm this is the stick and may be wiped, anything else aborts"
if ($answer.Trim() -ne "$stickNo") { Stop-Session 'not confirmed; nothing was written' }
Add-Content -LiteralPath $transcript -Value "confirmed disk $stickNo ($($stick.FriendlyName), $($stick.Size) bytes, $stickId) at $(Get-Date -Format s)"
function Assert-StickIdentity {
  # Every step that writes the stick re-checks, via compare.ps1 -ExpectDiskId, that
  # the disk at that number is still the one confirmed; the s10 steps here use this.
  $cur = Get-Disk -Number $stickNo -ErrorAction Stop
  $id = Test-DiskIdentity -Expected $stickId -UniqueId "$($cur.UniqueId)" -SerialNumber "$($cur.SerialNumber)" -Size ([int64]$cur.Size)
  if (-not $id.Ok) { throw "refusing to touch disk ${stickNo}: $($id.Reason)" }
}

# ---- the quiesce record ----

function Get-Quiesce {
  $search = (Get-Service WSearch -ErrorAction SilentlyContinue).Status
  $mp = $null; try { $mp = Get-MpComputerStatus -ErrorAction Stop } catch { }
  $defRt = if ($mp) { [bool]$mp.RealTimeProtectionEnabled } else { $null }
  $defScan = if ($mp) { [bool](Get-Process MpCmdRun -ErrorAction SilentlyContinue) } else { $null }
  $battery = Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue
  $onAc = if (-not $battery) { $true } else { @($battery)[0].BatteryStatus -ne 1 }
  [pscustomobject]@{
    Record = @(
      "WSearch: $(if ($null -eq $search) { 'not installed' } else { $search })",
      "Defender real-time: $(if ($null -eq $defRt) { 'unknown' } else { $defRt })",
      "Defender scan running: $(if ($null -eq $defScan) { 'unknown' } else { $defScan })",
      "AC power: $onAc")
    Warnings = @(Get-QuiesceWarning -SearchStatus $search -DefenderRealTime $defRt -DefenderScanning $defScan -OnAc $onAc)
  }
}
# ---- -Quiesce: quiet the host, and put it back in the finally below ----

function Set-QuietHost {
  # Idempotent; each part reports and goes on, so one failure leaves the rest applied.
  if (Get-Service WSearch -ErrorAction SilentlyContinue) {
    # Disabled only when the original start type is known and so can be put back.
    $plan = Get-SearchQuietPlan -OrigStart $orig.SearchStart
    try {
      if ($plan.SetDisabled) { Set-Service WSearch -StartupType Disabled }
      Stop-Service WSearch -Force
      Write-QuiesceLog $plan.Note
    }
    catch { Write-QuiesceLog "Windows Search: $($_.Exception.Message)" }
  }
  try {
    if (-not (Test-Path -LiteralPath $defKey)) { New-Item -Path $defKey -Force | Out-Null }
    Set-ItemProperty -LiteralPath $defKey -Name DisableRealtimeMonitoring -Value 1 -Type DWord
    Set-MpPreference -DisableRealtimeMonitoring $true
    $deadline = (Get-Date).AddSeconds(15)
    while ((Get-Date) -lt $deadline -and (Get-MpComputerStatus).RealTimeProtectionEnabled) { Start-Sleep -Milliseconds 500 }
    Write-QuiesceLog "Defender real-time off by preference and policy (now reports enabled=$((Get-MpComputerStatus).RealTimeProtectionEnabled))"
  } catch { Write-QuiesceLog "Defender: $($_.Exception.Message) (Tamper Protection on? then it cannot be scripted)" }
}
$orig = $null
if ($Quiesce) {
  $mp0 = $null; try { $mp0 = Get-MpComputerStatus -ErrorAction Stop } catch { }
  $svc0 = Get-Service WSearch -ErrorAction SilentlyContinue
  $orig = [pscustomobject]@{
    SearchExists  = [bool]$svc0
    SearchRunning = ($svc0 -and "$($svc0.Status)" -eq 'Running')
    SearchStart   = ConvertTo-StartupType -Start (Get-RegValue $svcKey 'Start') -DelayedAutostart (Get-RegValue $svcKey 'DelayedAutostart')
    PolicyValue   = Get-RegValue $defKey 'DisableRealtimeMonitoring'
    PolicyKeyWas  = Test-Path -LiteralPath $defKey
    RtWasOn       = if ($mp0) { [bool]$mp0.RealTimeProtectionEnabled } else { $null }
    # this session owns the record: a later run replays it only when this process is gone
    OwnerPid        = $PID
    OwnerStartTicks = (Get-Process -Id $PID).StartTime.ToUniversalTime().Ticks
  }
  $orig | Add-Member -NotePropertyName SearchDisabledByUs -NotePropertyValue ([bool]($orig.SearchExists -and $orig.SearchStart)) -Force
  # The record goes to disk before anything is changed, so a closed window or a
  # kill can be undone by the next run (or -RestoreHost).
  New-Item -ItemType Directory -Force (Split-Path $restorePath) | Out-Null
  Write-QuiesceRecord -Path $restorePath -Record $orig
  Write-QuiesceLog "restore record written to $restorePath"
  Write-QuiesceLog ("before: WSearch {0}, start type {1}; Defender real-time on={2}; policy DisableRealtimeMonitoring={3}" -f
    $(if ($orig.SearchExists) { $(if ($orig.SearchRunning) { 'running' } else { 'stopped' }) } else { 'not installed' }),
    $orig.SearchStart, $orig.RtWasOn, $(if ($null -eq $orig.PolicyValue) { 'absent' } else { $orig.PolicyValue }))
}
$aborted = ''
$quietState = 'quiet'   # set by the quiet check below; an abort before it fails the verdict anyway
try {
if ($Quiesce) { Set-QuietHost }

$q = Get-Quiesce
$noisyOverride = $false
# disk0 exists to measure disk:0 on a quiet host, so a noisy host stops the
# session here until it is quiet or Corey says to run anyway. A host that is
# still not quiet when this ends is carried to the verdict (never a plain PASS).
while ($q.Warnings.Count -gt 0) {
  $q.Warnings | ForEach-Object { Write-Log "WARNING host not quiet: $_" }
  Write-Log $(if ($Quiesce) { 'To quiet the host (-Quiesce applied what it can; the rest is yours):' } else { 'To quiet the host (without -Quiesce this session never changes the host itself; with it, it quiets and restores Search and Defender):' })
  Write-Log '  Windows Search: from an elevated shell, run   Stop-Service WSearch'
  Write-Log '  Defender: turn Real-time protection off in Windows Security (Virus & threat protection > Manage settings).'
  Write-Log '    It cannot be scripted while Tamper Protection is on. Turn it back on afterwards.'
  Write-Log '  Power: plug the charger in.'
  if ($Only -notcontains 'disk0') { break }
  $answer = Read-Host "disk0 measures a quiet host: fix the above and press Enter to recheck, or type noisy to run anyway"
  if ($answer.Trim() -eq 'noisy') { $noisyOverride = $true; Add-Content -LiteralPath $transcript -Value "ran noisy by choice at $(Get-Date -Format s)"; break }
  $q = Get-Quiesce
}
$quietState = if ($q.Warnings.Count -eq 0) { 'quiet' } elseif ($noisyOverride) { 'noisy-override' } else { 'noisy' }
if ($quietState -ne 'quiet') { Write-Log "the session's verdict will be FAIL: the host was not quiet ($quietState)" }
$quiesceRecord = $q.Record
$quiesceWarnings = $q.Warnings
$quiesceRecord | ForEach-Object { Write-Log "quiesce: $_" }

# ---- the steps ----

$compare = Join-Path $PSScriptRoot 'compare.ps1'
# the stick-to-file figures' baseline: the stick's file-to-stick/stick-to-file medians
# recorded 2026-11-23 were about 9.7 MB/s (RFC-0003 t-stick task); a figure, not a verdict
$stickFigureBaseline = 9.7
function Assert-StillQuiet([string] $Name, [switch] $RecordOnly) {
  # Every measured step checks the host again (Invoke-Measured; nothing measured
  # calls Invoke-Step directly). A noisy check makes the session's quiet state
  # noisy (its verdict FAIL), with or without -Quiesce: the start-of-session
  # snapshot says nothing of the hours after it. With -Quiesce noise also gets
  # the settings once more; still noisy, the session's steps end here.
  # -RecordOnly (the check after the last step) never re-applies or throws.
  $w = @((Get-Quiesce).Warnings)
  $act = Get-QuietCheckAction -Current $script:quietState -Warnings $w -Quiesce ([bool]$Quiesce -and -not $RecordOnly)
  if ($w.Count -gt 0) {
    if ($script:quietState -eq 'quiet') { Write-Log "the session's verdict will be FAIL: the host was not quiet at '$Name'" }
    Write-Log "WARNING host not quiet at '$Name': $($w -join '; ')"
  }
  $script:quietState = $act.State
  if (-not $act.Reapply) { return }
  Write-QuiesceLog "before '$Name': not quiet ($($w -join '; ')); re-applying"
  Set-QuietHost
  $w = @((Get-Quiesce).Warnings)
  if ($w.Count -gt 0) { throw "host not quiet before '$Name' after re-applying -Quiesce: $($w -join '; ')" }
}
function Invoke-Measured([string] $Name, [string] $Expect, [string[]] $Command) {
  Assert-StillQuiet $Name
  Invoke-Step $Name $Expect $Command
}
function Invoke-Compare([string] $Name, [string] $Expect, [string[]] $CompareArgs) {
  $cmd = @('pwsh', '-NoProfile', '-File', $compare) + $CompareArgs
  $r = Invoke-Measured $Name $Expect $cmd
  # keep each run's own record beside the transcript
  foreach ($l in $r.Lines) {
    if ($l -match '^wrote (?<csv>.+\.csv) and (?<md>.+\.md)$') {
      foreach ($f in $Matches['csv'], $Matches['md']) { if (Test-Path -LiteralPath $f) { Copy-Item -LiteralPath $f -Destination $sessionDir } }
      $r | Add-Member -NotePropertyName Md -NotePropertyValue (Join-Path $sessionDir (Split-Path $Matches['md'] -Leaf)) -Force
    }
  }
}

if ($Only -contains 's2') {
Invoke-Compare 's2 grid disk:0'        'exit 0' @('-Regrid', '-Cell', 'disk:0')
Invoke-Compare "s2 grid stick (disk:$stickNo, flat)" 'exit 0' @('-Regrid', '-Cell', "disk:$stickNo", '-Flat', '-ExpectDiskId', $stickId)
# the red baseline was the default at queue depth 1; since s20 the default is depth 8, so this cell is s20's
Invoke-Compare 's2 baseline: disk:0 default (depth 8 since s20)' 'pass' @('-Default', '-Cell', 'disk:0')
}
if ($Only -contains 's12') {
Invoke-Compare 's12 disk:0 to null, depth 1'   'pass' @('-Shape', '-Cell', 'disk:0', '-Transfer', '1M', '-QueueDepth', '1')
Invoke-Compare "s12 file to stick (disk:$stickNo write)" 'pass' @('-Shape', '-Cell', "disk:$stickNo", '-FromFile', '-ClearTarget', '-ExpectDiskId', $stickId)
# ungated: the scratch file is on the system drive and windd's target is a new extending file (RFC-0003, Definition of done, "Outside the gate")
Invoke-Compare "s12 stick (disk:$stickNo) to file (ungated, vs $stickFigureBaseline)" 'figure only' @('-Shape', '-Cell', "disk:$stickNo", '-ToFile', '-Figure', '-FigureBaseline', "$stickFigureBaseline", '-ExpectDiskId', $stickId)
Invoke-Compare "s12 stick (disk:$stickNo) to null" 'pass' @('-Shape', '-Cell', "disk:$stickNo", '-ExpectDiskId', $stickId)
Invoke-Compare 's12 disk:0 to file (ungated, vs 348)' 'figure only' @('-Shape', '-Cell', 'disk:0', '-ToFile', '-Figure')
}
if ($Only -contains 's19') {
Invoke-Compare 's19 disk:0 1M depth 2' 'pass' @('-Shape', '-Cell', 'disk:0', '-Transfer', '1M', '-QueueDepth', '2')
Invoke-Compare 's19 disk:0 1M depth 8' 'pass' @('-Shape', '-Cell', 'disk:0', '-Transfer', '1M', '-QueueDepth', '8')
}
if ($Only -contains 's20') {
# s20: the default (queue depth 8) against the nominated grid cell. The grid
# is a cache keyed on the disk number; make it when this session has none.
foreach ($cell in @(@{ No = 0; Flat = $false }, @{ No = $stickNo; Flat = $true })) {
  $cache = Join-Path $repo "bench\results\grid-disk$($cell.No).json"
  if (-not (Test-Path -LiteralPath $cache)) {
    $regrid = @('-Regrid', '-Cell', "disk:$($cell.No)")
    if ($cell.Flat) { $regrid += '-Flat', '-ExpectDiskId', $stickId }
    Invoke-Compare "s20 grid disk:$($cell.No) (no cache)" 'exit 0' $regrid
  }
}
Invoke-Compare 's20 default: disk:0 to null' 'pass' @('-Default', '-Cell', 'disk:0')
Invoke-Compare "s20 default: stick (disk:$stickNo) to null" 'pass' @('-Default', '-Cell', "disk:$stickNo", '-ExpectDiskId', $stickId)
# the copy cells at default operands, on the stick's flat grid: the file to stick write is gated (as in s12)
Invoke-Compare "s20 default: file to stick (disk:$stickNo write)" 'pass' @('-Default', '-Cell', "disk:$stickNo", '-FromFile', '-ClearTarget', '-ExpectDiskId', $stickId)
# ungated, as in s12: a new extending file on the system drive
Invoke-Compare "s20 default: stick (disk:$stickNo) to file (ungated, vs $stickFigureBaseline)" 'figure only' @('-Default', '-Cell', "disk:$stickNo", '-ToFile', '-Figure', '-FigureBaseline', "$stickFigureBaseline", '-ExpectDiskId', $stickId)
}
if ($Only -contains 'disk0') {
# a quiesced rerun of disk:0 to null: s12's depth 1 cell and s19's depth 2 and 8 cells
Invoke-Compare 'disk0 rerun: disk:0 to null, depth 1'   'pass' @('-Shape', '-Cell', 'disk:0', '-Transfer', '1M', '-QueueDepth', '1')
Invoke-Compare 'disk0 rerun: disk:0 1M depth 2' 'pass' @('-Shape', '-Cell', 'disk:0', '-Transfer', '1M', '-QueueDepth', '2')
Invoke-Compare 'disk0 rerun: disk:0 1M depth 8' 'pass' @('-Shape', '-Cell', 'disk:0', '-Transfer', '1M', '-QueueDepth', '8')
}
if ($Only -contains 'gate') {
foreach ($gateScript in @(
    @{ Name = 'device_e2e'; Marker = 'DEVICE-E2E: PASS' },
    @{ Name = 'device_write_e2e'; Marker = 'DEVICE-WRITE-E2E: PASS' },
    @{ Name = 'awake_e2e'; Marker = 'AWAKE-E2E: PASS' })) {
  $null = Invoke-Measured "gate: $($gateScript.Name)" $gateScript.Marker @('pwsh', '-NoProfile', '-File', (Join-Path $repo "tests\host\$($gateScript.Name).ps1"))
}
}
if ($Only -contains 's10') {

# s10: give the stick a volume to lock (the compare steps left it blank), then probe.
$probeVolumes = @()
$restage = ''
try {
  $ErrorActionPreference = 'Stop'
  Assert-StickIdentity
  if (@(Get-Partition -DiskNumber $stickNo -ErrorAction SilentlyContinue).Count -eq 0) {
    if ("$((Get-Disk -Number $stickNo).PartitionStyle)" -eq 'RAW') { Initialize-Disk -Number $stickNo -PartitionStyle MBR }
    $np = New-Partition -DiskNumber $stickNo -UseMaximumSize -AssignDriveLetter
    $null = $np | Format-Volume -FileSystem FAT32 -NewFileSystemLabel WINDDBENCH -Confirm:$false
  }
  foreach ($p in @(Get-Partition -DiskNumber $stickNo)) {
    $v = $p | Get-Volume -ErrorAction SilentlyContinue
    if ($v -and $v.UniqueId) { $probeVolumes += ($v.UniqueId.TrimEnd('\') -replace '^\\\\\?\\', '\\.\') }
  }
  $restage = "volumes to lock: $($probeVolumes -join ', ')"
} catch { $restage = "re-staging the stick failed: $($_.Exception.Message); the probe runs on whatever the disk holds" }
Write-Log ''
Write-Log "s10 stage: $restage"
# the probe writes the stick: re-check its identity right before (a failure here is recorded, not run)
Assert-StickIdentity
# parseopt takes a long option's value after = or :, never as the next word
$probeCmd = @($probe, "--disk=$stickNo", "--repeats=$Repeats", "--cancel-after-ms=$CancelAfterMs")
foreach ($v in $probeVolumes) { $probeCmd += "--volume=$v" }
$cancel = Invoke-Measured 's10 CancelIoEx latency, 16 MiB write on the stick' 'recorded' $probeCmd
}
# the last measured step is checked too: noise during it counts
Assert-StillQuiet 'the end of the session' -RecordOnly
} catch {
  $aborted = $_.Exception.Message
  Write-Log ''
  Write-Log "SESSION STEPS ENDED EARLY: $aborted"
} finally {
  if ($orig) {
    if (Restore-Host $orig) { Remove-Item -LiteralPath $restorePath -Force -ErrorAction SilentlyContinue }
    else {
      # This session is done with the record: it names no owner, so -RestoreHost
      # in another window (while this one sits at its final pause) may replay it.
      # The write is atomic and validated, so on failure the record is still the
      # earlier valid one, with its owner.
      try {
        Write-QuiesceRecord -Path $restorePath -Record (Remove-RecordOwner $orig)
        Write-QuiesceLog "the restore record $restorePath is kept (no owner): run bench\session.ps1 -RestoreHost after fixing the above"
      }
      catch {
        Write-QuiesceLog "could not drop this session as the record's owner: $($_.Exception.Message)"
        Write-QuiesceLog "the restore record $restorePath is kept with its owner (unchanged and still valid): end this window, then run bench\session.ps1 -RestoreHost after fixing the above"
      }
    }
  }
}

# ---- the summary ----

function Get-StepResult($s) {
  # -> Result (what the table shows), Note
  $outcomeLine = @($s.Lines | Where-Object { $_ -match '^outcome: ' }) | Select-Object -Last 1
  $figureLine = @($s.Lines | Where-Object { $_ -match '^figure: ' }) | Select-Object -Last 1
  $bestLine = @($s.Lines | Where-Object { $_ -match '^best .* default depth ' }) | Select-Object -Last 1
  $verdictLine = @($s.Lines | Where-Object { $_ -match '^batch \d+: (pass|fail|inconclusive)' }) | Select-Object -Last 1
  if ($s.Error) { return [pscustomobject]@{ Result = 'ERROR'; Note = $s.Error } }
  if ($s.Name -like 'gate: *') {
    $pass = @($s.Lines | Where-Object { $_ -eq $s.Expect }).Count -gt 0
    $fails = @($s.Lines | Where-Object { $_ -match '^FAIL ' })
    return [pscustomobject]@{ Result = $(if ($pass -and $s.Code -eq 0) { 'PASS' } else { 'FAIL' }); Note = "exit $($s.Code); $($fails.Count) FAIL line(s)" }
  }
  if ($s.Name -like 's10*') {
    $sum = @($s.Lines | Where-Object { $_ -match '^summary ' }) | Select-Object -Last 1
    if ($s.Code -ne 0 -or -not $sum) { return [pscustomobject]@{ Result = 'ERROR'; Note = "exit $($s.Code), no summary line" } }
    $m = [regex]::Match($sum, 'repeats=(\d+) aborted=(\d+) median_us=(\d+) max_us=(\d+)')
    $note = "{0} of {1} repeats aborted; median {2:N1} ms, max {3:N1} ms" -f $m.Groups[2].Value, $m.Groups[1].Value, ([double]$m.Groups[3].Value / 1000), ([double]$m.Groups[4].Value / 1000)
    return [pscustomobject]@{ Result = 'RECORDED'; Note = $note }
  }
  if ($outcomeLine) {
    $o = ($outcomeLine -replace '^outcome: ', '')
    $note = if ($verdictLine) { ($verdictLine -replace '^batch \d+: ', '') } elseif ($figureLine) { ($figureLine -replace '^figure: ', '') } else { '' }
    return [pscustomobject]@{ Result = $o; Note = "exit $($s.Code); $note" }
  }
  if ($bestLine) { return [pscustomobject]@{ Result = 'GRID'; Note = $bestLine } }
  [pscustomobject]@{ Result = 'ERROR'; Note = "exit $($s.Code), no outcome line" }
}

# Every step against its Expect, before the summary is written, so the summary
# and the exit code carry one verdict.
$stepResults = @(foreach ($s in $steps) {
    $r = Get-StepResult $s
    $m = Test-StepExpectation -Expect $s.Expect -Result $r.Result -Code $s.Code
    [pscustomobject]@{ Step = $s; Result = $r; Match = $m }
  })
$mismatched = @($stepResults | Where-Object { -not $_.Match.Ok })
$sessionVerdict = Get-SessionVerdict -Mismatches $mismatched.Count -Aborted $aborted -Version $version -QuietState $quietState

$sum = [Collections.Generic.List[string]]::new()
$sum.Add("# RFC-0003 bench session $stamp")
$sum.Add('')
$sum.Add("**$($sessionVerdict.Line)**")
$sum.Add('')
$sum.Add("- windd: $version (``bin\windd.exe --version``, built from clean HEAD $((& git -C $repo rev-parse --short HEAD).Trim()))")
$sum.Add("- host: $env:COMPUTERNAME, $(Get-Date -Format 'yyyy-MM-dd HH:mm')")
$sum.Add("- stick: disk $stickNo, $($stick.FriendlyName), $([math]::Round($stick.Size / 1GB, 2)) GiB, identity $stickId (wiped by the session)")
$sum.Add('- quiesce:')
foreach ($q in $quiesceRecord) { $sum.Add("  - $q") }
foreach ($q in $quiesceWarnings) { $sum.Add("  - WARNING $q") }
if ($Quiesce) {
  $sum.Add('- -Quiesce (the session quieted the host and put it back):')
  foreach ($l in $quiesceLog) { $sum.Add("  - $l") }
}
if ($aborted) { $sum.Add("- **steps ended early:** $aborted") }
$sum.Add('')
$sum.Add('| step | expected | result | match | detail |')
$sum.Add('|---|---|---|---|---|')
foreach ($sr in $stepResults) {
  $sum.Add("| $($sr.Step.Name) | $($sr.Step.Expect) | **$($sr.Result.Result)** | $(if ($sr.Match.Ok) { 'yes' } else { '**MISMATCH**' }) | $(($sr.Result.Note) -replace '\|', '/') |")
}
if ($mismatched.Count -gt 0) {
  $sum.Add('')
  $sum.Add('Mismatches:')
  foreach ($sr in $mismatched) { $sum.Add("- $($sr.Step.Name): $($sr.Match.Reason)") }
}
$sum.Add('')
$sum.Add('The s2 baseline and the s20 -Default cells run the default, queue depth 8 since s20, and are expected to pass. s12''s disk:0 to a file is a figure against s0''s 348 MB/s, and the stick-to-file cells (s12, s20) are figures against 9.7 MB/s, with no verdict: their scratch file is on the system drive and windd''s target is an extending file, both outside the RFC''s gate.')
$sum.Add('')
$sum.Add('## Cancel latency (s10)')
$sum.Add('')
if ($Only -contains 's10') { foreach ($l in $cancel.Lines) { if ($l -match '^(repeat|summary) ') { $sum.Add("    $l") } } }
foreach ($s in $steps) {
  if ($s.PSObject.Properties['Md'] -and (Test-Path -LiteralPath $s.Md)) {
    $sum.Add('')
    $sum.Add("## $($s.Name)")
    $sum.Add('')
    foreach ($l in (Get-Content -LiteralPath $s.Md)) { $sum.Add(($l -replace '^(#+) ', '$1# ')) }
  }
}
$sum | Set-Content -LiteralPath $summaryPath -Encoding utf8

Write-Log ''
Write-Log "summary: $summaryPath"
Write-Log "transcript: $transcript"
foreach ($sr in $mismatched) { Write-Log "MISMATCH $($sr.Step.Name): $($sr.Match.Reason)" }
Write-Log $sessionVerdict.Line
# An elevated window opened for this run vanishes at exit, taking the verdict
# with it, so it waits for a key; -NoPause skips that for a caller that reads
# the exit code. The exit code is the verdict either way.
if (-not $NoPause) {
  Write-Host 'Press any key to close this window.'
  try { $null = [Console]::ReadKey($true) } catch { $null = Read-Host 'Press Enter to close' }
}
exit $sessionVerdict.ExitCode
