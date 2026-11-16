# spike.ps1 - RFC-0003 spike s0: the measurement that fixes the io-model fork,
# the default bs and queue depth, and how a file target is prepared.
#
# Puts bin\bench\iospike.exe's prototypes (sync, threads, events, iocp, ioring;
# see bench\iospike.nim) beside diskspd, the cost target's reference (RFC-0003
# D-cost-target), on the disks named by -Disks. diskspd runs in its three
# engines: its default (synchronous at -o1, a completion port above it),
# completion routines (-x) and IoRing (-u). Every run is unbuffered and not
# write-through (diskspd -Su), as windd opens without oflag=sync.
#
# Phases (-Phases, default all):
#   A  model      per disk, read (the raw disk) and write (a scratch file on one
#                 of its volumes): bs 4K, 64K, 1M x QD 1, 4, 16, every engine.
#                 Small blocks are where a completion model's cost shows.
#   B  profile    per disk, read and write: bs 64K..16M x QD 1..16, diskspd and
#                 -ProfileModels (default events, iocp). The device's curve and
#                 whether the engine holds 95% of diskspd across it.
#   C  target     per disk with a scratch volume: writes at bs 1M QD 4 into a
#                 file that is extended, has its end set, has its valid data
#                 length set (SetFileValidData), or is rewritten.
#   D  copy       each ordered pair of disks, a disk with itself included: the
#                 raw source disk to a file on the target disk's volume, bs 1M
#                 and 4M x QD 2 and 8, every iospike model, plus today's
#                 windd.exe (RFC-0001's engine) at the same bs, and an
#                 extending target for iocp. With -RawWriteDisk, also "flash":
#                 a file on another disk's volume to that raw disk.
#
# Reads touch the raw disk read-only. Writes go to scratch files the script
# creates (iospike-*.dat, diskspd-*.dat, windd-*.dat, source-*.dat in a
# windd-spike folder at the root of the chosen volume) and removes on every
# exit path. A disk with no lettered volume holding -FileGiB plus 1 GiB free
# gets read cells only. No raw disk is written unless -RawWriteDisk N names a
# USB or SD disk (never a system or boot disk) that is also in -Disks: after you
# type WIPE N it is cleared (Clear-Disk -RemoveData -RemoveOEM) and its first
# -FileGiB are written raw by the write and flash cells; initialize and format
# it afterwards. That is how windd's commonest job, an image onto a stick, is
# measured.
#
# Stopped part way (Ctrl+C), the rows so far are in the csv; -Summarize builds
# the .md from it.
#
# Wear: a write cell moves up to -Seconds of the device's bandwidth (an NVMe
# drive at 3 GB/s writes about 15 GB per 5 s cell); the full matrix writes a
# few TB to a fast SSD. Use -Quick, fewer -Phases or a smaller -Seconds to cut it.
#
# Each cell runs -Repeats times; repeats are interleaved (every cell once, then
# again in a rotated order) so drift falls on every engine alike, and the figure
# is the median. Results: bench\results\spike-<stamp>.csv (one row per run) and
# .md (medians, and each engine's ratio to diskspd's default engine at the same
# disk, direction, bs and QD). The machine's name is never recorded.
#
# Needs elevation (raw disk reads, SetFileValidData), bin\windd.exe and
# bin\bench\iospike.exe built from HEAD (dev.ps1 test bench/build_iospike.nim
# builds both and checks every model copies byte-exact), and diskspd 2.3 or
# later (-DiskSpd PATH, on PATH, or -FetchDiskSpd to download Microsoft's
# release with gh into bench\tools, which git ignores).
#
#   pwsh -NoProfile -File bench\spike.ps1 -Disks 0,1,2 -Quick          # about a quarter hour per disk
#   pwsh -NoProfile -File bench\spike.ps1 -Disks 0,1,2                 # the full matrix; prints its estimate first
#   pwsh -NoProfile -File bench\spike.ps1 -Disks 0,1 -RawWriteDisk 1       # disk 1 is a USB stick to wipe
#   pwsh -NoProfile -File bench\spike.ps1 -Disks 1 -Phases A -Repeats 5
#   pwsh -NoProfile -File bench\spike.ps1 -Disks 0,1,2 -Plan          # the matrix and estimate only; runs nothing
#   pwsh -NoProfile -File bench\spike.ps1 -Summarize bench\results\spike-<stamp>.csv   # rebuild the .md
[CmdletBinding()]
param(
  [int[]] $Disks = @(),
  [ValidateSet('A', 'B', 'C', 'D')][string[]] $Phases = @('A', 'B', 'C', 'D'),
  [string[]] $ProfileModels = @('events', 'iocp'),
  [double] $Seconds = 5,
  [double] $Warmup = 1,
  [int] $Repeats = 3,
  [int] $FileGiB = 4,
  [int] $SrcGiB = 32,
  [string] $DiskSpd = '',
  [switch] $FetchDiskSpd,
  [switch] $Quick,
  [switch] $AllowDirty,
  [switch] $Yes,
  [int] $RawWriteDisk = -1,
  [switch] $Plan,
  [string] $Summarize = ''
)
$ErrorActionPreference = 'Stop'

$repo = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$windd = Join-Path $repo 'bin\windd.exe'
$iospike = Join-Path $repo 'bin\bench\iospike.exe'
Import-Module (Join-Path $repo 'tests\host\WinddBuild.psm1') -Force

if ($Quick) {
  $Repeats = 2; $Seconds = 3; $Warmup = 1
}
if ($Repeats -lt 1 -or $Seconds -le 0 -or $Warmup -lt 0) { throw '-Repeats, -Seconds and -Warmup must be positive' }

if (-not $Summarize -and $Disks.Count -eq 0) { throw '-Disks is required (or -Summarize CSV)' }
$version = 'unknown'; $spikeVersion = 'unknown'; $diskspdVersion = 'unknown'

# ---- preconditions ----

if (-not $Plan -and -not $Summarize) {
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
  [Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) { throw 'spike.ps1 reads raw disks and sets valid data lengths: run it from an elevated shell' }

$version = Assert-WinddBuild -Exe $windd -Repo $repo -AllowDirty:$AllowDirty
if (-not (Test-Path -LiteralPath $iospike)) {
  throw "$iospike not found; build it with: pwsh -NoProfile -File dev.ps1 test bench/build_iospike.nim"
}
$spikeVersion = (& $iospike --version | Out-String).Trim()
if ($spikeVersion -ne "iospike $version") {
  throw "iospike reports '$spikeVersion' but windd is $version; rebuild with dev.ps1 test bench/build_iospike.nim"
}

function Resolve-DiskSpd {
  if ($DiskSpd) {
    if (-not (Test-Path -LiteralPath $DiskSpd)) { throw "-DiskSpd $DiskSpd not found" }
    return (Resolve-Path -LiteralPath $DiskSpd).Path
  }
  $local = Join-Path $repo 'bench\tools\diskspd\amd64\diskspd.exe'
  if (Test-Path -LiteralPath $local) { return $local }
  $onPath = Get-Command diskspd.exe -ErrorAction SilentlyContinue
  if ($onPath) { return $onPath.Source }
  if (-not $FetchDiskSpd) {
    throw 'diskspd not found: pass -DiskSpd PATH, put it on PATH, or pass -FetchDiskSpd to download the latest release'
  }
  $dir = Join-Path $repo 'bench\tools\diskspd'
  New-Item -ItemType Directory -Force $dir | Out-Null
  & gh release download -R microsoft/diskspd --pattern 'DiskSpd*' --dir $dir --clobber
  if ($LASTEXITCODE -ne 0) { throw 'gh release download of microsoft/diskspd failed' }
  $zip = Get-ChildItem $dir -Filter 'DiskSpd*.zip' | Select-Object -First 1
  Expand-Archive -LiteralPath $zip.FullName -DestinationPath $dir -Force
  if (-not (Test-Path -LiteralPath $local)) { throw "the diskspd release did not unpack to $local" }
  $local
}
$diskspdExe = Resolve-DiskSpd
$diskspdVersion = ((& $diskspdExe 2>&1 | Out-String) -split "`n" | Where-Object { $_ -match 'version' } | Select-Object -First 1)
if ($diskspdVersion) { $diskspdVersion = $diskspdVersion.Trim() } else { $diskspdVersion = 'unknown' }
}

$sizes = @{ '4K' = 4KB; '16K' = 16KB; '64K' = 64KB; '256K' = 256KB; '1M' = 1MB; '4M' = 4MB; '16M' = 16MB }
function Get-Median([double[]] $v) {
  $s = @($v | Sort-Object)
  if ($s.Count -eq 0) { return $null }
  if ($s.Count % 2) { $s[($s.Count - 1) / 2] } else { ($s[$s.Count / 2 - 1] + $s[$s.Count / 2]) / 2 }
}
$rows = [Collections.Generic.List[object]]::new()
$unsupported = @{}
$targets = @()
if ($Summarize) {
  $csv = (Resolve-Path -LiteralPath $Summarize).Path
  $md = $csv -replace '\.csv$', '.md'
  $stamp = [IO.Path]::GetFileNameWithoutExtension($csv) -replace '^spike-', ''
  foreach ($r in Import-Csv -LiteralPath $csv) { $rows.Add($r) }
} else {

# ---- the disks ----

$targets = foreach ($n in ($Disks | Sort-Object -Unique)) {
  $d = Get-Disk -Number $n -ErrorAction Stop
  if ($d.IsOffline) { throw "disk $n is offline; bring it online or leave it out" }
  $raw = $n -eq $RawWriteDisk
  if ($raw -and ($d.IsSystem -or $d.IsBoot -or "$($d.BusType)" -notin 'USB', 'SD', 'MMC')) {
    throw "-RawWriteDisk $n refused: only a USB or SD disk that is neither system nor boot is wiped (disk $n is $($d.BusType)$(if ($d.IsSystem -or $d.IsBoot) { ', system or boot' }))"
  }
  # A scratch volume: a lettered volume on this disk with room for the files.
  $need = ([int64]$FileGiB + 1) * 1GB
  $vol = Get-Partition -DiskNumber $n -ErrorAction SilentlyContinue |
    Where-Object { $_.DriveLetter } |
    ForEach-Object { Get-Volume -Partition $_ -ErrorAction SilentlyContinue } |
    Where-Object { $_.SizeRemaining -ge $need -and $_.FileSystemType -in 'NTFS', 'ReFS', 'exFAT', 'FAT32' } |
    Sort-Object SizeRemaining -Descending | Select-Object -First 1
  $fileGiB = $FileGiB
  if ($vol -and $vol.FileSystemType -eq 'FAT32' -and $fileGiB -gt 3) { $fileGiB = 3 }   # FAT32 caps a file below 4 GiB
  [pscustomobject]@{
    Number = $n
    Name = $d.FriendlyName
    Bus = "$($d.BusType)"
    SizeGiB = [math]::Round($d.Size / 1GB, 1)
    System = [bool]($d.IsSystem -or $d.IsBoot)
    Raw = "\\.\PhysicalDrive$n"
    DiskSpdTarget = "#$n"
    RawWrite = $raw
    Scratch = if ($vol -and -not $raw) { "$($vol.DriveLetter):\windd-spike" } else { $null }
    Fs = if ($vol) { "$($vol.FileSystemType)" } else { '' }
    FileGiB = if ($raw) { [math]::Min($FileGiB, [math]::Floor($d.Size / 1GB)) } else { $fileGiB }
    SrcGiB = [math]::Min($SrcGiB, [math]::Floor($d.Size / 1GB))
  }
}
if ($RawWriteDisk -ge 0 -and -not ($targets | Where-Object RawWrite)) { throw "-RawWriteDisk $RawWriteDisk must also be in -Disks" }

# ---- the cells ----

$spikeModels = @('sync', 'events', 'iocp', 'ioring')       # one side: threads needs both
$copyModels = @('sync', 'threads', 'events', 'iocp', 'ioring')
$diskspdEngines = @('diskspd', 'diskspd-x', 'diskspd-u')

$cells = [Collections.Generic.List[object]]::new()
function Add-Cell([string] $phase, [string] $dir, $src, $dst, [string] $engine, [string] $bs, [int] $qd, [string] $state = '') {
  # sync is queue depth 1 by construction; one cell stands for it.
  if ($engine -eq 'sync' -and $qd -ne 1) { return }
  $cells.Add([pscustomobject]@{
      Phase = $phase; Dir = $dir; Src = $src; Dst = $dst; Engine = $engine
      Bs = $bs; Qd = $qd; State = $state
    })
}

foreach ($t in $targets) {
  if ('A' -in $Phases) {
    $bsA = if ($Quick) { @('4K', '1M') } else { @('4K', '64K', '1M') }
    foreach ($bs in $bsA) {
      foreach ($qd in 1, 4, 16) {
        foreach ($e in $diskspdEngines + $spikeModels) {
          Add-Cell 'A' 'read' $t $null $e $bs $qd
          if ($t.Scratch) { Add-Cell 'A' 'write' $null $t $e $bs $qd 'rewrite' }
          if ($t.RawWrite) { Add-Cell 'A' 'write' $null $t $e $bs $qd }
        }
      }
    }
  }
  if ('B' -in $Phases) {
    $bsB = if ($Quick) { @('64K', '1M', '16M') } else { @('64K', '256K', '1M', '4M', '16M') }
    $qdB = if ($Quick) { @(1, 4, 16) } else { @(1, 2, 4, 8, 16) }
    foreach ($bs in $bsB) {
      foreach ($qd in $qdB) {
        foreach ($e in @('diskspd') + $ProfileModels) {
          Add-Cell 'B' 'read' $t $null $e $bs $qd
          if ($t.Scratch) { Add-Cell 'B' 'write' $null $t $e $bs $qd 'rewrite' }
          if ($t.RawWrite) { Add-Cell 'B' 'write' $null $t $e $bs $qd }
        }
      }
    }
  }
  if ('C' -in $Phases -and $t.Scratch) {
    foreach ($state in 'extend', 'eof', 'vdl', 'rewrite') {
      foreach ($e in 'events', 'iocp') { Add-Cell 'C' 'write' $null $t $e '1M' 4 $state }
    }
  }
}
if ('D' -in $Phases) {
  foreach ($s in $targets) {
    foreach ($d in $targets) {
      # copy: the raw source disk to a file on the target's volume (the same
      # disk too: one drive both reading and writing). flash: a file on the
      # source's volume to the raw -RawWriteDisk, windd's commonest job.
      $dir = if ($d.Scratch) { 'copy' } elseif ($d.RawWrite -and $s.Scratch -and $s.Number -ne $d.Number) { 'flash' } else { $null }
      if (-not $dir) { continue }
      $state = if ($dir -eq 'copy') { 'rewrite' } else { '' }
      foreach ($bs in '1M', '4M') {
        foreach ($qd in 2, 8) {
          foreach ($e in $copyModels) { Add-Cell 'D' $dir $s $d $e $bs $qd $state }
        }
        Add-Cell 'D' $dir $s $d 'sync' $bs 1 $state     # sync is QD 1; the loop above skips it
        if ($dir -eq 'copy') { Add-Cell 'D' 'copy' $s $d 'iocp' $bs 8 'extend' }
        Add-Cell 'D' $dir $s $d 'windd' $bs 1 $state
      }
    }
  }
}
if ($cells.Count -eq 0) { throw 'no cells: no phase applies to these disks (a write phase needs a scratch volume)' }

# ---- the estimate and the go-ahead ----

$perRun = $Warmup + $Seconds + 1.5
$etaMin = [math]::Ceiling($cells.Count * $Repeats * $perRun / 60)
Write-Host "windd $version, $spikeVersion, $diskspdVersion"
foreach ($t in $targets) {
  $where = if ($t.RawWrite) { "WIPED and written raw (first $($t.FileGiB) GiB)" } elseif ($t.Scratch) { "scratch $($t.Scratch) ($($t.Fs), $($t.FileGiB) GiB files)" } else { 'no scratch volume: read cells only' }
  Write-Host ("disk {0}: {1}, {2}, {3} GiB{4}; {5}" -f $t.Number, $t.Name, $t.Bus, $t.SizeGiB,
    $(if ($t.System) { ', system disk' } else { '' }), $where)
}
Write-Host "$($cells.Count) cells x $Repeats repeats, about $etaMin min. Phases: $($Phases -join ', ')."
$wipe = $targets | Where-Object RawWrite
if ($wipe) { Write-Host "Disk $($wipe.Number) ($($wipe.Name)) is CLEARED (Clear-Disk -RemoveData) and written raw; every other write goes to the scratch files above." }
else { Write-Host 'Writes go only to scratch files under the folders above; no raw disk is written.' }
if ($Plan) {
  $cells | Group-Object Phase, Dir, Engine | Sort-Object Name |
    ForEach-Object { '  {0,-28} {1,4} cells' -f $_.Name, $_.Count } | Write-Host
  exit 0
}
if ($wipe) {
  # Always typed, -Yes or not: this erases a disk.
  $answer = Read-Host "Type WIPE $($wipe.Number) to erase disk $($wipe.Number) ($($wipe.Name)) and start"
  if ($answer -ne "WIPE $($wipe.Number)") { Write-Host 'not started'; exit 1 }
} elseif (-not $Yes) {
  $answer = Read-Host 'Type GO to start'
  if ($answer -ne 'GO') { Write-Host 'not started'; exit 1 }
}

# ---- running ----

$stamp = Get-Date -Format 'yyyyMMdd-HHmm'
$resultsDir = Join-Path $repo 'bench\results'
New-Item -ItemType Directory -Force $resultsDir | Out-Null
$csv = Join-Path $resultsDir "spike-$stamp.csv"
$md = Join-Path $resultsDir "spike-$stamp.md"
$scratchDirs = @($targets | Where-Object Scratch | ForEach-Object Scratch)
$wouldRate = @{}

function Get-Label($t) { if ($t) { "disk$($t.Number)" } else { '' } }

function Invoke-DiskSpd($c) {
  $b = $sizes[$c.Bs]
  $engineFlag = switch ($c.Engine) { 'diskspd-x' { @('-x') } 'diskspd-u' { @('-u') } default { @() } }
  $common = @("-b$b", "-o$($c.Qd)", '-t1', '-s', '-Su', "-d$([int][math]::Ceiling($Seconds))",
    "-W$([int][math]::Ceiling($Warmup))", '-C0', '-Rxml') + $engineFlag
  if ($c.Dir -eq 'read') {
    $argv = $common + @('-w0', "-f$($c.Src.SrcGiB)G", $c.Src.DiskSpdTarget)
  } else {
    $argv = if ($c.Dst.RawWrite) { $common + @('-w100', "-f$($c.Dst.FileGiB)G", $c.Dst.DiskSpdTarget) }
            else { $common + @('-w100', "-c$($c.Dst.FileGiB)G", (Join-Path $c.Dst.Scratch "diskspd-$($c.Dst.Number).dat")) }
  }
  # The XML is stdout alone; stderr is kept for the message.
  $merged = & $diskspdExe @argv 2>&1
  $code = $LASTEXITCODE
  $out = $merged | Where-Object { $_ -is [string] } | Out-String
  $err = $merged | Where-Object { $_ -isnot [string] } | Out-String
  if ($code -ne 0) { return @{ Error = "diskspd exit $code`: $(($out + $err).Trim())" } }
  try { $x = [xml]$out } catch { return @{ Error = "diskspd output is not XML: $($out.Substring(0, [math]::Min(300, $out.Length)))" } }
  $secs = $x.SelectSingleNode('//TimeSpan/TestTimeSeconds')
  $bytes = $x.SelectNodes('//TimeSpan/Thread/Target/BytesCount')
  if (-not $secs -or $bytes.Count -eq 0) { return @{ Error = 'diskspd XML has no TimeSpan/TestTimeSeconds or Thread/Target/BytesCount' } }
  $total = 0.0
  foreach ($n in $bytes) { $total += [double]$n.InnerText }
  $s = [double]$secs.InnerText
  @{ Mbps = $total / $s / 1e6; CyclesPerIo = $null; Wrapped = $false }
}

function Get-SourceFile($t) { Join-Path $t.Scratch "source-$($t.Number).dat" }

function Get-EndpointArgs($c) {
  # The source: the raw disk (read, copy), nothing (write), or a file on the
  # source's volume (flash). The target: nothing (read), the raw -RawWriteDisk,
  # or a file on the target's volume in the cell's state.
  $a = switch ($c.Dir) {
    'write' { @('--src', 'zero') }
    'flash' { @('--src', (Get-SourceFile $c.Src), '--src-bytes', "$($c.Src.FileGiB)G") }
    default { @('--src', $c.Src.Raw, '--src-bytes', "$($c.Src.SrcGiB)G") }
  }
  if ($c.Dir -eq 'read') { return $a + @('--dst', 'null') }
  if ($c.Dst.RawWrite) { return $a + @('--dst', $c.Dst.Raw, '--dst-bytes', "$($c.Dst.FileGiB)G") }
  $name = if ($c.State -eq 'rewrite') { "iospike-$($c.Dst.Number).dat" } else { "iospike-$($c.Dst.Number)-$($c.State).dat" }
  $a + @('--dst', (Join-Path $c.Dst.Scratch $name), '--dst-bytes', "$($c.Dst.FileGiB)G", '--dst-state', $c.State)
}

function Invoke-IoSpike($c) {
  # Phase C measures one pass over a freshly prepared region, no warmup and no
  # wrap: an extend or eof target is only that state until it is written once,
  # so a timed run past the region end measures rewrites instead.
  $timing = if ($c.Phase -eq 'C') { @('--seconds', '3600', '--warmup', '0', '--bytes', "$($c.Dst.FileGiB)G") }
            else { @('--seconds', "$Seconds", '--warmup', "$Warmup") }
  $argv = @('--model', $c.Engine, '--bs', $c.Bs, '--qd', "$($c.Qd)") + $timing + (Get-EndpointArgs $c)
  $out = & $iospike @argv 2>&1 | Out-String
  if ($LASTEXITCODE -eq 3) { return @{ Unsupported = $out.Trim() } }
  if ($LASTEXITCODE -ne 0) { return @{ Error = "iospike exit $LASTEXITCODE`: $($out.Trim())" } }
  $j = ($out.Trim() -split "`n")[-1] | ConvertFrom-Json
  @{ Mbps = [double]$j.mbps; CyclesPerIo = [double]$j.cycles_per_io; Wrapped = [bool]$j.wrapped }
}

function Invoke-Windd($c) {
  # Today's engine (RFC-0001): byte-bounded, so the count is sized from a short
  # sync probe of the same pair to take about -Seconds.
  $key = "$($c.Src.Number)>$($c.Dst.Number)>$($c.Bs)"
  $flash = $c.Dir -eq 'flash'
  $file = if ($flash) { $null } else { Join-Path $c.Dst.Scratch "windd-$($c.Dst.Number).dat" }
  if (-not $wouldRate.ContainsKey($key)) {
    $probeCell = [pscustomobject]@{ Dir = $c.Dir; Src = $c.Src; Dst = $c.Dst; State = 'rewrite' }
    $probeArgs = Get-EndpointArgs $probeCell
    if (-not $flash) {
      # The probe prefills the file windd then rewrites (conv=notrunc).
      $i = [array]::IndexOf($probeArgs, '--dst'); $probeArgs[$i + 1] = $file
    }
    $probe = & $iospike --model sync --bs $c.Bs --qd 1 --seconds 2 --warmup 0.5 @probeArgs 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { return @{ Error = "windd probe: $($probe.Trim())" } }
    $wouldRate[$key] = [double](($probe.Trim() -split "`n")[-1] | ConvertFrom-Json).mbps
  }
  $b = $sizes[$c.Bs]
  $want = [math]::Min($wouldRate[$key] * 1e6 * $Seconds, [double]$c.Dst.FileGiB * 1GB)
  $count = [math]::Max(16, [int64][math]::Floor($want / $b))
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $operands = if ($flash) { @("if=$(Get-SourceFile $c.Src)", "of=disk:$($c.Dst.Number)", '--yes') }
              else { @("if=disk:$($c.Src.Number)", "of=$file", 'conv=notrunc') }
  $out = & $windd @operands "bs=$b" "--transfer-size=$b" "count=$count" 'status=none' 2>&1 | Out-String
  $sw.Stop()
  if ($LASTEXITCODE -ne 0) { return @{ Error = "windd exit $LASTEXITCODE`: $($out.Trim())" } }
  @{ Mbps = $count * $b / $sw.Elapsed.TotalSeconds / 1e6; CyclesPerIo = $null; Wrapped = $false }
}


try {
  foreach ($dir in $scratchDirs) { New-Item -ItemType Directory -Force $dir | Out-Null }
  if ($wipe) {
    Write-Host "clearing disk $($wipe.Number) ($($wipe.Name))"
    Clear-Disk -Number $wipe.Number -RemoveData -RemoveOEM -Confirm:$false
  }
  # The flash cells' source files, filled once.
  foreach ($src in @($cells | Where-Object Dir -eq 'flash' | ForEach-Object Src | Sort-Object Number -Unique)) {
    $o = & $iospike --model sync --src zero --dst (Get-SourceFile $src) --dst-bytes "$($src.FileGiB)G" `
      --dst-state rewrite --bytes 1M --seconds 1 --warmup 0 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { throw "preparing the flash source on disk $($src.Number): $($o.Trim())" }
  }
  $total = $cells.Count * $Repeats
  $done = 0
  $clock = [Diagnostics.Stopwatch]::StartNew()
  for ($rep = 1; $rep -le $Repeats; $rep++) {
    # Rotate the order each repeat so drift falls on every engine alike.
    $shift = (($rep - 1) * [math]::Max(1, [int]($cells.Count / $Repeats))) % $cells.Count
    $order = @($cells[$shift..($cells.Count - 1)]) + @(if ($shift) { $cells[0..($shift - 1)] })
    foreach ($c in $order) {
      $done++
      $tag = "$($c.Engine)/$($c.Dir)"
      if ($unsupported.ContainsKey($tag)) { continue }
      $r = if ($c.Engine -like 'diskspd*') { Invoke-DiskSpd $c }
           elseif ($c.Engine -eq 'windd') { Invoke-Windd $c }
           else { Invoke-IoSpike $c }
      if ($r.Unsupported) {
        $unsupported[$tag] = $r.Unsupported
        Write-Host "  $tag is not supported here, skipped: $($r.Unsupported)"
        continue
      }
      $row = [pscustomobject]@{
        phase = $c.Phase; dir = $c.Dir; src = Get-Label $c.Src; dst = Get-Label $c.Dst
        engine = $c.Engine; bs = $c.Bs; qd = $c.Qd; state = $c.State; rep = $rep
        mbps = if ($r.Error) { $null } else { [math]::Round($r.Mbps, 2) }
        cycles_per_io = if ($r.CyclesPerIo) { [math]::Round($r.CyclesPerIo, 0) } else { $null }
        wrapped = [bool]$r.Wrapped
        error = if ($r.Error) { $r.Error -replace '[\r\n]+', ' ' } else { '' }
      }
      $rows.Add($row)
      $row | Export-Csv -LiteralPath $csv -Append -NoTypeInformation
      $left = ($total - $done) * $clock.Elapsed.TotalSeconds / $done / 60
      $fig = if ($r.Error) { "ERROR $($row.error)" } else { '{0:N1} MB/s' -f $r.Mbps }
      Write-Host ("[{0}/{1}, ~{2:N0} min left] {3} {4} {5}{6} bs={7} qd={8} {9}: {10}" -f $done, $total, $left,
        $c.Phase, $c.Dir, $row.src, $(if ($row.dst) { ">$($row.dst)" } else { '' }), $c.Bs, $c.Qd, $c.Engine, $fig)
    }
  }
} finally {
  if ($wipe) {
    Write-Host "disk $($wipe.Number) ($($wipe.Name)) was cleared and written raw; initialize and format it before use."
  }
  foreach ($dir in $scratchDirs) {
    if (Test-Path -LiteralPath $dir) { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
  }
}

}   # not -Summarize

# ---- the summary ----

$os = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
$cpu = (Get-CimInstance Win32_Processor | Select-Object -First 1).Name
$lines = [Collections.Generic.List[string]]::new()
$lines.Add("# RFC-0003 spike s0: $stamp")
$lines.Add('')
$lines.Add("windd $version; $spikeVersion; $diskspdVersion. Windows $($os.DisplayVersion) build $($os.CurrentBuild).$($os.UBR); $cpu.")
if ($Summarize) { $Repeats = ($rows | ForEach-Object { [int]$_.rep } | Measure-Object -Maximum).Maximum }
$lines.Add("Each figure is the median MB/s (10^6 bytes) of $Repeats runs$(if (-not $Summarize) { " of $Seconds s after $Warmup s of warmup" }); unbuffered, not write-through.")
$lines.Add('')
foreach ($t in $targets) {
  $lines.Add("- disk$($t.Number): $($t.Name), $($t.Bus), $($t.SizeGiB) GiB; $(if ($t.RawWrite) { "written raw (first $($t.FileGiB) GiB)" } elseif ($t.Scratch) { "scratch $($t.Fs), $($t.FileGiB) GiB files" } else { 'no scratch' })")
}
foreach ($k in $unsupported.Keys) { $lines.Add("- $k not supported here: $($unsupported[$k])") }
$errs = @($rows | Where-Object error)
if ($errs.Count) { $lines.Add("- $($errs.Count) runs failed; see the error column of $(Split-Path -Leaf $csv)") }

$groups = $rows | Where-Object { -not $_.error } |
  Group-Object phase, dir, src, dst, bs, qd, state, engine
$med = @{}
foreach ($g in $groups) {
  $f = $g.Group[0]
  $med["$($f.phase)|$($f.dir)|$($f.src)|$($f.dst)|$($f.bs)|$($f.qd)|$($f.state)|$($f.engine)"] = [pscustomobject]@{
    Mbps = Get-Median @($g.Group | ForEach-Object { [double]$_.mbps })
    Cyc = Get-Median @($g.Group | Where-Object cycles_per_io | ForEach-Object { [double]$_.cycles_per_io })
    Wrapped = [bool]($g.Group | Where-Object { $_.wrapped -eq $true -or $_.wrapped -eq 'True' })
  }
}
$keys = $rows | Where-Object { -not $_.error } | Select-Object phase, dir, src, dst, state -Unique
foreach ($k in $keys) {
  $engines = @($rows | Where-Object { $_.phase -eq $k.phase -and $_.dir -eq $k.dir -and $_.src -eq $k.src -and
      $_.dst -eq $k.dst -and $_.state -eq $k.state -and -not $_.error } | ForEach-Object engine | Select-Object -Unique)
  $points = @($rows | Where-Object { $_.phase -eq $k.phase -and $_.dir -eq $k.dir -and $_.src -eq $k.src -and
      $_.dst -eq $k.dst -and $_.state -eq $k.state } | Select-Object bs, qd -Unique |
    Sort-Object @{ e = { $sizes[$_.bs] } }, @{ e = { [int]$_.qd } })
  $title = "$($k.phase) $($k.dir) $(@($k.src, $k.dst) -ne '' -join ' -> ')$(if ($k.state) { " ($($k.state))" })"
  $lines.Add('')
  $lines.Add("## $title")
  $lines.Add('')
  $lines.Add($(if ($k.phase -eq 'D') { "MB/s, and in brackets the ratio to the slower of diskspd reading the source and writing the target at the same bs and QD (phase B); c/io is process CPU cycles per I/O." } else { "MB/s, and in brackets the ratio to diskspd's default engine at the same bs and QD; c/io is process CPU cycles per I/O." }))
  $lines.Add('')
  $lines.Add('| bs | QD | ' + (($engines | ForEach-Object { $_ }) -join ' | ') + ' |')
  $lines.Add('|---|---|' + (($engines | ForEach-Object { '---' }) -join '|') + '|')
  foreach ($p in $points) {
    $base = $med["$($k.phase)|$($k.dir)|$($k.src)|$($k.dst)|$($p.bs)|$($p.qd)|$($k.state)|diskspd"]
    if ($k.phase -eq 'D') {
      # A copy's reference: the slower of diskspd reading the source and
      # writing the target at the same bs and QD (phase B), when both ran.
      $rd = $med["B|read|$($k.src)||$($p.bs)|$($p.qd)||diskspd"]
      $wr = $med["B|write||$($k.dst)|$($p.bs)|$($p.qd)|rewrite|diskspd"]
      if (-not $wr) { $wr = $med["B|write||$($k.dst)|$($p.bs)|$($p.qd)||diskspd"] }   # a raw target
      $base = if ($rd -and $wr) { [pscustomobject]@{ Mbps = [math]::Min($rd.Mbps, $wr.Mbps) } } else { $null }
    }
    $cellsTxt = foreach ($e in $engines) {
      $m = $med["$($k.phase)|$($k.dir)|$($k.src)|$($k.dst)|$($p.bs)|$($p.qd)|$($k.state)|$e"]
      if (-not $m) { '' ; continue }
      $txt = '{0:N0}' -f $m.Mbps
      if ($base -and $e -ne 'diskspd' -and $base.Mbps -gt 0) { $txt += ' ({0:N2})' -f ($m.Mbps / $base.Mbps) }
      if ($m.Cyc) { $txt += ', {0:N0} c/io' -f $m.Cyc }
      if ($m.Wrapped) { $txt += ' w' }
      $txt
    }
    $lines.Add("| $($p.bs) | $($p.qd) | " + ($cellsTxt -join ' | ') + ' |')
  }
}
$lines.Add('')
$lines.Add('`w`: the target region was rewritten within the run (a file-extend run that wrapped measured rewrites after the wrap).')
Set-Content -LiteralPath $md -Value $lines -Encoding utf8
Write-Host ''
Write-Host "results: $csv"
Write-Host "summary: $md"
if ($errs.Count) { Write-Host "$($errs.Count) runs failed (see the csv's error column)"; exit 1 }
