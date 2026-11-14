# HostRun_selftest.ps1 - unelevated check of the pure helpers in HostRun.psm1:
# trace-line reading, the prompt token, argument quoting, and the trace
# bookkeeping (a kept trace is named by prefix, sequence and label; the
# sequence restarts at Initialize-HostRun). No device and no elevation.
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'HostRun.psm1') -Force

$failures = 0
function Check([string] $what, $got, $want) {
  if ("$got" -cne "$want") { Write-Host "FAIL $what : got $got, want $want"; $script:failures++ }
  else { Write-Host "ok   $what" }
}

Check 'Get-Field reads a key' (Get-Field 'open role=dst kind=disk mode=0x8' 'kind') 'disk'
Check 'Get-Field: a key that is only a suffix does not match' ($null -eq (Get-Field 'xkind=a' 'kind')) True
Check 'Get-Field: absent key is null' ($null -eq (Get-Field 'open role=dst' 'kind')) True
$run = [pscustomobject]@{ Trace = @('open role=dst x=1', 'lock a', 'open role=src') }
Check 'Get-TraceLine selects by prefix' (Get-TraceLine $run 'open ').Count 2
Check 'Get-TraceLine: one line stays an array' ((Get-TraceLine $run 'lock ') -is [array]) True
Check 'Get-TraceLine: no line is an empty array' (Get-TraceLine $run 'zzz').Count 0

$p = Get-PromptToken 'Type 5.0 MiB to write disk 7:'
Check 'prompt token, disk form: token' $p.Token '5.0 MiB'
Check 'prompt token, disk form: disk' $p.Disk 7
$p = Get-PromptToken 'Type ABC123 to write volume E: on disk 9:'
Check 'prompt token, volume form: token' $p.Token 'ABC123'
Check 'prompt token, volume form: disk' $p.Disk 9
Check 'prompt token: absent is null' ($null -eq (Get-PromptToken 'nothing here')) True

Check 'Format-ProcessArg: plain is unchanged' (Format-ProcessArg 'abc') 'abc'
Check 'Format-ProcessArg: a space is quoted' (Format-ProcessArg 'a b') '"a b"'
Check 'Format-ProcessArg: empty is quoted' (Format-ProcessArg '') '""'
Check 'Format-ProcessArg: a quote is escaped' (Format-ProcessArg 'a"b') '"a\"b"'
Check 'Format-ProcessArg: a trailing backslash is doubled' (Format-ProcessArg 'a b\') '"a b\\"'

$savedGha = $env:GITHUB_ACTIONS
try {
  $env:GITHUB_ACTIONS = 'true'
  $all = @(Write-PreconditionMiss 'vec' 'no disk' 6>&1)
  Check 'Write-PreconditionMiss on CI: prints the PRECONDITION line' "$($all | Where-Object { $_ -is [Management.Automation.InformationRecord] })" 'PRECONDITION vec: no disk'
  Check 'Write-PreconditionMiss on CI: returns true' ($all | Where-Object { $_ -is [bool] }) True
  Remove-Item Env:\GITHUB_ACTIONS
  $all = @(Write-PreconditionMiss 'vec' 'no disk' 6>&1)
  Check 'Write-PreconditionMiss off CI: prints the skip line' "$($all | Where-Object { $_ -is [Management.Automation.InformationRecord] })" 'skip vec (no disk)'
  Check 'Write-PreconditionMiss off CI: returns false' ($all | Where-Object { $_ -is [bool] }) False
} finally {
  if ($null -eq $savedGha) { Remove-Item Env:\GITHUB_ACTIONS -ErrorAction SilentlyContinue } else { $env:GITHUB_ACTIONS = $savedGha }
}

Check 'Get-Hash of empty' (Get-Hash ([byte[]]@())) 'E3B0C44298FC1C149AFBF4C8996FB92427AE41E4649B934CA495991B7852B855'

$tmp = Join-Path ([IO.Path]::GetTempPath()) ('windd-hostrun-' + [guid]::NewGuid().ToString('N'))
$res = Join-Path $tmp 'results'
New-Item -ItemType Directory -Force $res | Out-Null
try {
  Initialize-HostRun -Tmp $tmp -Results $res -Prefix 'self'
  $t = New-TracePath 'a b/c'
  Check 'trace path: first sequence is 1' $t.Seq 1
  Check 'trace path: WINDD_TRACE is set' ($env:WINDD_TRACE -eq $t.Path) True
  Set-Content -LiteralPath $t.Path -Value @('one', '', 'two')
  $r = Complete-Run $t 3 'out' 'err'
  Check 'Complete-Run: WINDD_TRACE cleared' ($null -eq $env:WINDD_TRACE) True
  Check 'Complete-Run: code' $r.Code 3
  Check 'Complete-Run: blank trace lines dropped' $r.Trace.Count 2
  Check 'Complete-Run: kept trace named prefix_seq_label' (Test-Path (Join-Path $res 'self_01_a_b_c.trace')) True
  Initialize-HostRun -Tmp $tmp -Results $res -Prefix 'self'
  Check 'Initialize-HostRun restarts the sequence' (New-TracePath 'x').Seq 1
  Remove-Item Env:\WINDD_TRACE -ErrorAction SilentlyContinue
} finally { Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue }

# The DedicatedDumpFile sidecar: shape check and the start-up restore decision.
function New-St($kind, $value) { [pscustomobject]@{ Existed = $true; Kind = $kind; Value = $value } }
$absent = [pscustomobject]@{ Existed = $false; Kind = ''; Value = $null }
$orig = New-St 'String' 'C:\orig.dmp'
$set = New-St 'String' 'F:\windd-dedicated.dmp'
$other = New-St 'String' 'D:\operator.dmp'
$side = [pscustomobject]@{ Original = $orig; Set = $set }
Check 'sidecar shape: Original and Set valid' ($null -eq (Test-DumpFileSidecar $side)) True
Check 'sidecar shape: absent original valid' ($null -eq (Test-DumpFileSidecar ([pscustomobject]@{ Original = $absent; Set = $set }))) True
Check 'sidecar shape: round-trips through JSON' ($null -eq (Test-DumpFileSidecar ((ConvertTo-Json -InputObject $side -Compress) | ConvertFrom-Json))) True
Check 'sidecar shape: old flat format refused' ((Test-DumpFileSidecar $orig) -like 'no Original*') True
Check 'sidecar shape: missing Set refused' ((Test-DumpFileSidecar ([pscustomobject]@{ Original = $orig })) -like 'no Set*') True
Check 'sidecar shape: bad Set path refused' ((Test-DumpFileSidecar ([pscustomobject]@{ Original = $orig; Set = (New-St 'String' '\\evil\share\x') })) -like 'Set:*') True
Check 'sidecar shape: bad Original path refused' ((Test-DumpFileSidecar ([pscustomobject]@{ Original = (New-St 'String' 'rel\x'); Set = $set })) -like 'Original:*') True
Check 'restore decision: current is the set value -> Restore' (Get-DumpRestoreDecision $side $set) 'Restore'
Check 'restore decision: current is the original -> RemoveOnly' (Get-DumpRestoreDecision $side $orig) 'RemoveOnly'
Check 'restore decision: operator changed it -> Refuse' (Get-DumpRestoreDecision $side $other) 'Refuse'
Check 'restore decision: value now absent, original present -> Refuse' (Get-DumpRestoreDecision $side $absent) 'Refuse'
Check 'restore decision: original absent, now absent -> RemoveOnly' (Get-DumpRestoreDecision ([pscustomobject]@{ Original = $absent; Set = $set }) $absent) 'RemoveOnly'
Check 'restore decision: original absent, set value present -> Restore' (Get-DumpRestoreDecision ([pscustomobject]@{ Original = $absent; Set = $set }) $set) 'Restore'
Check 'restore decision: kind differs -> Refuse' (Get-DumpRestoreDecision $side (New-St 'ExpandString' 'F:\windd-dedicated.dmp')) 'Refuse'
$noOrig = [pscustomobject]@{ Original = $absent; Set = $set }
Check 'restore decision: original absent, a third current value -> Refuse' (Get-DumpRestoreDecision $noOrig $other) 'Refuse'
Check 'restore decision: original equals set, current equals both -> RemoveOnly' (Get-DumpRestoreDecision ([pscustomobject]@{ Original = $orig; Set = $orig }) $orig) 'RemoveOnly'
$dw = New-St 'DWord' 7
$dwSide = [pscustomobject]@{ Original = $dw; Set = (New-St 'DWord' 9) }
Check 'sidecar shape: DWord states valid' ($null -eq (Test-DumpFileSidecar $dwSide)) True
Check 'sidecar shape: DWord out of range refused' ((Test-DumpFileSidecar ([pscustomobject]@{ Original = (New-St 'DWord' 4294967296); Set = $set })) -like 'Original:*') True
Check 'restore decision: DWord current is the set value -> Restore' (Get-DumpRestoreDecision $dwSide (New-St 'DWord' 9)) 'Restore'
Check 'restore decision: DWord current is the original -> RemoveOnly' (Get-DumpRestoreDecision $dwSide $dw) 'RemoveOnly'
Check 'restore decision: DWord, other number -> Refuse' (Get-DumpRestoreDecision $dwSide (New-St 'DWord' 1)) 'Refuse'
$ms = New-St 'MultiString' @('C:\a.dmp', 'D:\b.dmp')
$msSide = [pscustomobject]@{ Original = $ms; Set = $set }
$msJson = (ConvertTo-Json -InputObject $msSide -Compress) | ConvertFrom-Json
Check 'sidecar shape: MultiString states valid, through JSON' ($null -eq (Test-DumpFileSidecar $msJson)) True
Check 'restore decision: MultiString current equals original -> RemoveOnly' (Get-DumpRestoreDecision $msJson (New-St 'MultiString' @('C:\a.dmp', 'D:\b.dmp'))) 'RemoveOnly'
Check 'restore decision: MultiString differing in one element -> Refuse' (Get-DumpRestoreDecision $msJson (New-St 'MultiString' @('C:\a.dmp', 'D:\c.dmp'))) 'Refuse'

# The typed parse and the disposition policy.
$parsed = ConvertFrom-DumpSidecarText (ConvertTo-Json -InputObject $side -Compress)
Check 'sidecar text: valid is Ok' $parsed.Kind 'Ok'
Check 'sidecar text: valid carries State.Original' (Test-DumpFileStateEqual $parsed.State.Original $orig) True
Check 'sidecar text: valid carries State.Set' (Test-DumpFileStateEqual $parsed.State.Set $set) True
Check 'sidecar text: bad JSON is Invalid' (ConvertFrom-DumpSidecarText '{not json').Kind 'Invalid'
Check 'sidecar text: bad shape is Invalid with a problem' ((ConvertFrom-DumpSidecarText '{"Original":1}').Problem -like 'Original:*') True
Check 'sidecar text: empty is Invalid' (ConvertFrom-DumpSidecarText '').Kind 'Invalid'
Check 'disposition: Ok + RemoveOnly acts' (Get-DumpSidecarDisposition 'Ok' 'RemoveOnly') 'Act'
Check 'disposition: Ok + Restore acts' (Get-DumpSidecarDisposition 'Ok' 'Restore') 'Act'
Check 'disposition: Ok + Refuse goes aside' (Get-DumpSidecarDisposition 'Ok' 'Refuse') 'Aside'
Check 'disposition: Unreadable stays in place' (Get-DumpSidecarDisposition 'Unreadable') 'InPlace'
Check 'disposition: NotAdminOnly goes aside' (Get-DumpSidecarDisposition 'NotAdminOnly') 'Aside'
Check 'disposition: Invalid goes aside' (Get-DumpSidecarDisposition 'Invalid') 'Aside'
Check 'disposition: Ok without a decision throws' $(try { Get-DumpSidecarDisposition 'Ok'; 'no' } catch { 'throws' }) 'throws'
Check 'disposition: unknown kind throws' $(try { Get-DumpSidecarDisposition 'Bogus'; 'no' } catch { 'throws' }) 'throws'

# The DedicatedDumpFile value parse (pure), as win32system.nim dumpVolume reads it.
function Show-Ref($r) { "$($r.Kind)/$($r.Letter)/$($r.Guid)" }
$g = '0f8a1c52-77aa-4d0b-9f55-1d2c3b4a5e6f'
Check 'dump ref: null (absent) is None' (Show-Ref (ConvertTo-DumpVolumeRef $null)) 'None//'
Check 'dump ref: empty is None' (Show-Ref (ConvertTo-DumpVolumeRef '')) 'None//'
Check 'dump ref: only a NUL is None (parseRegSz stops at it)' (Show-Ref (ConvertTo-DumpVolumeRef "`0E:\x")) 'None//'
Check 'dump ref: text after a NUL is ignored' (Show-Ref (ConvertTo-DumpVolumeRef "E:\x`0F:\y")) 'Letter/E/'
Check 'dump ref: \??\ alone is None (winPath strips it to empty)' (Show-Ref (ConvertTo-DumpVolumeRef '\??\')) 'None//'
Check 'dump ref: E:\x' (Show-Ref (ConvertTo-DumpVolumeRef 'E:\x')) 'Letter/E/'
Check 'dump ref: E:\ (a bare root)' (Show-Ref (ConvertTo-DumpVolumeRef 'E:\')) 'Letter/E/'
Check 'dump ref: \??\E:\x' (Show-Ref (ConvertTo-DumpVolumeRef '\??\E:\x')) 'Letter/E/'
Check 'dump ref: lower case letter keeps its case' (Show-Ref (ConvertTo-DumpVolumeRef 'f:\x')) 'Letter/f/'
Check 'dump ref: \\?\E:\x is unread (not resolvable)' (Show-Ref (ConvertTo-DumpVolumeRef '\\?\E:\x')) 'Unread//'
Check 'dump ref: drive-relative E:foo is unread' (Show-Ref (ConvertTo-DumpVolumeRef 'E:foo')) 'Unread//'
Check 'dump ref: a bare E: is unread' (Show-Ref (ConvertTo-DumpVolumeRef 'E:')) 'Unread//'
Check 'dump ref: a digit is not a drive letter' (Show-Ref (ConvertTo-DumpVolumeRef '1:\x')) 'Unread//'
Check 'dump ref: \\?\Volume{G}\x resolves to the GUID' (Show-Ref (ConvertTo-DumpVolumeRef "\\?\Volume{$g}\x")) "Guid//$g"
Check 'dump ref: \\?\Volume{G}\ (a bare volume root)' (Show-Ref (ConvertTo-DumpVolumeRef "\\?\Volume{$g}\")) "Guid//$g"
Check 'dump ref: \??\Volume{G}\x resolves to the GUID (winPath)' (Show-Ref (ConvertTo-DumpVolumeRef "\??\Volume{$g}\x")) "Guid//$g"
Check 'dump ref: Volume{G} without a trailing backslash is unread' (Show-Ref (ConvertTo-DumpVolumeRef "\\?\Volume{$g}")) 'Unread//'
Check 'dump ref: an empty brace group is unread' (Show-Ref (ConvertTo-DumpVolumeRef '\\?\Volume{}\x')) 'Unread//'
Check 'dump ref: \\?\volume{G}\x resolves to the GUID (startsWithNoCase)' (Show-Ref (ConvertTo-DumpVolumeRef "\\?\volume{$g}\x")) "Guid//$g"
Check 'dump ref: \\?\VOLUME{G}\x resolves to the GUID, as written' (Show-Ref (ConvertTo-DumpVolumeRef "\\?\VOLUME{$g}\x")) "Guid//$g"
Check 'dump ref: \??\volume{G}\x resolves to the GUID (winPath)' (Show-Ref (ConvertTo-DumpVolumeRef "\??\volume{$g}\x")) "Guid//$g"
Check 'dump ref: \??\VOLUME{G}\x resolves to the GUID (winPath)' (Show-Ref (ConvertTo-DumpVolumeRef "\??\VOLUME{$g}\x")) "Guid//$g"
Check 'state shape: a lower case volume{GUID} path stays accepted (guards a case-sensitive regression)' ($null -eq (Test-DumpFileState ([pscustomobject]@{ Existed = $true; Kind = 'String'; Value = "\\?\volume{$g}\x" }))) True
Check 'dump ref: a UNC path is unread' (Show-Ref (ConvertTo-DumpVolumeRef '\\server\share\x')) 'Unread//'
Check 'dump ref: a GLOBALROOT path is unread' (Show-Ref (ConvertTo-DumpVolumeRef '\\?\GLOBALROOT\Device\HarddiskVolume3\x')) 'Unread//'
Check 'dump ref: an unexpanded %SystemRoot% path is unread' (Show-Ref (ConvertTo-DumpVolumeRef '%SystemRoot%\x')) 'Unread//'
Check 'dump ref: a relative path is unread' (Show-Ref (ConvertTo-DumpVolumeRef 'x\E:')) 'Unread//'
Check 'dump ref: a string array (REG_MULTI_SZ) is unread' (Show-Ref (ConvertTo-DumpVolumeRef @('E:\x', 'F:\y'))) 'Unread//'
Check 'dump ref: a number (REG_DWORD) is unread' (Show-Ref (ConvertTo-DumpVolumeRef 7)) 'Unread//'

# The sidecar shape check, directly (Test-DumpFileState), over every kind.
function Test-One($kind, $value) { Test-DumpFileState (New-St $kind $value) }
Check 'state shape: not an object' (Test-DumpFileState 'x') 'not a JSON object'
Check 'state shape: no Value' ((Test-DumpFileState ([pscustomobject]@{ Existed = $true; Kind = 'String' })) -like 'no Value') True
Check 'state shape: Existed is not a bool' ((Test-DumpFileState ([pscustomobject]@{ Existed = 1; Kind = 'String'; Value = '' })) -like 'Existed is not a bool') True
Check 'state shape: absent needs no kind or value' ($null -eq (Test-DumpFileState $absent)) True
Check 'state shape: String, a bare drive root' ($null -eq (Test-One 'String' 'E:\')) True
Check 'state shape: String, empty' ($null -eq (Test-One 'String' '')) True
Check 'state shape: ExpandString, %VAR%\x' ($null -eq (Test-One 'ExpandString' '%SystemDrive%\x.dmp')) True
Check 'state shape: String, \??\X:\x' ($null -eq (Test-One 'String' '\??\E:\x')) True
Check 'state shape: String, \\?\Volume{G}\x' ($null -eq (Test-One 'String' "\\?\Volume{$g}\x")) True
Check 'state shape: String, \??\Volume{G}\x' ($null -eq (Test-One 'String' "\??\Volume{$g}\x")) True
Check 'state shape: String, a UNC path refused' ($null -ne (Test-One 'String' '\\server\share\x')) True
Check 'state shape: String, drive-relative refused' ($null -ne (Test-One 'String' 'E:foo')) True
Check 'state shape: String, a control character refused' ($null -ne (Test-One 'String' "E:\x`ny")) True
Check 'state shape: unknown kind refused' ((Test-One 'Unknown' 'x') -like "Kind 'Unknown'*") True
Check 'state shape: kind is case-sensitive' ($null -ne (Test-One 'string' 'E:\x')) True
Check 'state shape: Binary, base64' ($null -eq (Test-One 'Binary' 'AQID')) True
Check 'state shape: Binary, not base64' (Test-One 'Binary' '***') 'Value is not base64'
Check 'state shape: QWord, a long' ($null -eq (Test-One 'QWord' 4294967296)) True
Check 'state shape: QWord, a string refused' (Test-One 'QWord' 'x') 'Value is not a number'
Check 'state shape: DWord, a string refused' (Test-One 'DWord' 'x') 'Value is not a 32-bit integer'

# The decision table beyond the String rows.
$bin = New-St 'Binary' 'AQID'
$qw = New-St 'QWord' 5
$ex = New-St 'ExpandString' '%SystemDrive%\x.dmp'
$exSide = [pscustomobject]@{ Original = $ex; Set = $set }
Check 'restore decision: ExpandString current equals original -> RemoveOnly' (Get-DumpRestoreDecision $exSide (New-St 'ExpandString' '%SystemDrive%\x.dmp')) 'RemoveOnly'
Check 'restore decision: the original value as a String, not ExpandString -> Refuse' (Get-DumpRestoreDecision $exSide (New-St 'String' '%SystemDrive%\x.dmp')) 'Refuse'
Check 'restore decision: a path differing only in case -> Refuse (case is kept)' (Get-DumpRestoreDecision $side (New-St 'String' 'c:\ORIG.dmp')) 'Refuse'
$binSide = [pscustomobject]@{ Original = $bin; Set = $set }
Check 'restore decision: Binary current equals original -> RemoveOnly' (Get-DumpRestoreDecision $binSide (New-St 'Binary' 'AQID')) 'RemoveOnly'
Check 'restore decision: Binary differing -> Refuse' (Get-DumpRestoreDecision $binSide (New-St 'Binary' 'AQIE')) 'Refuse'
Check 'restore decision: Binary base64 differing only in case -> Refuse' (Get-DumpRestoreDecision ([pscustomobject]@{ Original = (New-St 'Binary' 'AbCd'); Set = $set }) (New-St 'Binary' 'abcd')) 'Refuse'
$qwSide = [pscustomobject]@{ Original = $qw; Set = (New-St 'QWord' 6) }
Check 'restore decision: QWord current is the set value -> Restore' (Get-DumpRestoreDecision $qwSide (New-St 'QWord' 6)) 'Restore'
Check 'restore decision: QWord, DWord of the same number -> Refuse (kind differs)' (Get-DumpRestoreDecision $qwSide (New-St 'DWord' 5)) 'Refuse'
Check 'restore decision: a non-String original, a String current -> Refuse' (Get-DumpRestoreDecision $binSide $other) 'Refuse'
Check 'restore decision: original absent, current is a non-String third value -> Refuse' (Get-DumpRestoreDecision $noOrig $dw) 'Refuse'
Check 'restore decision: original absent, current a Binary -> Refuse' (Get-DumpRestoreDecision $noOrig $bin) 'Refuse'
Check 'restore decision: set absent, current absent -> Restore' (Get-DumpRestoreDecision ([pscustomobject]@{ Original = $orig; Set = $absent }) $absent) 'Restore'
Check 'restore decision: original equals set, current a third value -> Refuse' (Get-DumpRestoreDecision ([pscustomobject]@{ Original = $orig; Set = $orig }) $other) 'Refuse'
Check 'restore decision: original equals set, current absent -> Refuse' (Get-DumpRestoreDecision ([pscustomobject]@{ Original = $orig; Set = $orig }) $absent) 'Refuse'
Check 'restore decision: both absent, current present -> Refuse' (Get-DumpRestoreDecision ([pscustomobject]@{ Original = $absent; Set = $absent }) $orig) 'Refuse'
Check 'restore decision: both absent, current absent -> RemoveOnly' (Get-DumpRestoreDecision ([pscustomobject]@{ Original = $absent; Set = $absent }) $absent) 'RemoveOnly'

# The small decisions the elevated scripts share.
Check 'vol field: names the GUID' (Test-VolFieldMatches "\\?\Volume{$g}\" $g) True
Check 'vol field: names it in another case' (Test-VolFieldMatches "\\?\Volume{$($g.ToUpper())}\" $g) True
Check 'vol field: names another GUID' (Test-VolFieldMatches '\\?\Volume{ffffffff-0000-0000-0000-000000000000}\' $g) False
Check 'vol field: an empty GUID matches nothing' (Test-VolFieldMatches "\\?\Volume{$g}\" '') False
Check 'vol field: an absent field matches nothing' (Test-VolFieldMatches $null $g) False
$now = [datetime]::new(2026, 1, 1, 12, 0, 0, [DateTimeKind]::Utc)
Check 'stale temp: older than the limit' (Test-StaleTemp $now.AddMinutes(-11) $now ([timespan]::FromMinutes(10))) True
Check 'stale temp: exactly the limit' (Test-StaleTemp $now.AddMinutes(-10) $now ([timespan]::FromMinutes(10))) True
Check 'stale temp: fresh (a concurrent writer) is kept' (Test-StaleTemp $now.AddSeconds(-5) $now ([timespan]::FromMinutes(10))) False
Check 'race next: reproduced stops' (Get-RaceAttemptNext $true 1 5) 'Reproduced'
Check 'race next: reproduced on the last attempt stops' (Get-RaceAttemptNext $true 5 5) 'Reproduced'
Check 'race next: a miss on attempt 1 retries' (Get-RaceAttemptNext $false 1 5) 'Retry'
Check 'race next: a miss on attempt 4 of 5 retries' (Get-RaceAttemptNext $false 4 5) 'Retry'
Check 'race next: a miss on the last attempt is exhausted' (Get-RaceAttemptNext $false 5 5) 'Exhausted'

# Test-ElevationRefusal separates the host's refusal from a module defect.
$denied = try { throw [UnauthorizedAccessException]::new('Access to the path is denied.') } catch { $_ }
$wrapped = try { throw [Management.Automation.RuntimeException]::new('outer', [UnauthorizedAccessException]::new('x')) } catch { $_ }
$access = try { throw 'Access is denied' } catch { $_ }
$strict = try { & { Set-StrictMode -Version Latest; $o = [pscustomobject]@{ A = 1 }; $o.Missing } } catch { $_ }
$undef = try { & { Set-StrictMode -Version Latest; $undefinedVariable } } catch { $_ }
Check 'elevation refusal: UnauthorizedAccessException' (Test-ElevationRefusal $denied) True
Check 'elevation refusal: wrapped in an inner exception' (Test-ElevationRefusal $wrapped) True
Check 'elevation refusal: an access-denied message' (Test-ElevationRefusal $access) True
$elev = try { throw 'this operation requires elevation' } catch { $_ }
$admin = try { throw 'run as an administrator' } catch { $_ }
$hr = try { throw [Runtime.InteropServices.COMException]::new('denied by the host', -2147024891) } catch { $_ }
Check 'elevation refusal: a message that only says requires elevation is not excused' (Test-ElevationRefusal $elev) False
Check 'elevation refusal: a message that only mentions an administrator is not excused' (Test-ElevationRefusal $admin) False
$w5 = try { throw [ComponentModel.Win32Exception]::new(5, 'denied by the host') } catch { $_ }
$w2 = try { throw [ComponentModel.Win32Exception]::new(2, 'not found') } catch { $_ }
Check 'elevation refusal: Win32Exception NativeErrorCode 5' (Test-ElevationRefusal $w5) True
Check 'elevation refusal: Win32Exception with another code is a defect' (Test-ElevationRefusal $w2) False
Check 'elevation refusal: E_ACCESSDENIED HResult' (Test-ElevationRefusal $hr) True
Check 'elevation refusal: a strict-mode property throw is a defect' (Test-ElevationRefusal $strict) False
Check 'elevation refusal: a strict-mode undefined variable is a defect' (Test-ElevationRefusal $undef) False

# Smoke: the module's I/O functions run under its strict mode, as the real
# callers (the elevated scripts) run them. Get-DumpDisk reads a Users-readable
# key; it throws on purpose only for a value windd reads no volume from. Get-HostedRoles
# reads Get-Disk, which may need elevation: unelevated, only the host's access
# refusal (Test-ElevationRefusal) is skipped; a strict-mode throw fails.
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$smoke = try { $null = @(Get-DumpDisk); 'returned' } catch { if ($_.Exception.Message -like '*names no volume windd reads*') { 'returned' } else { "threw: $($_.Exception.Message)" } }
Check 'smoke: Get-DumpDisk returns without a strict-mode throw' $smoke 'returned'
$smokeErr = $null
$smoke = try { $null = @(Get-HostedRoles 0); 'returned' } catch { $smokeErr = $_; "threw: $($_.Exception.Message)" }
if ($smokeErr -and -not $isAdmin -and (Test-ElevationRefusal $smokeErr)) {
  Write-Host "skip smoke: Get-HostedRoles 0 (unelevated, the host refused: $smoke)"
} elseif ($smokeErr -and $smokeErr.Exception.Message -like '*names no volume windd reads*') {
  Write-Host 'ok   smoke: Get-HostedRoles 0 reached the dump read (an unread DedicatedDumpFile throws by design)'
} else {
  Check 'smoke: Get-HostedRoles 0 returns without throwing' $smoke 'returned'
}

if ($failures -gt 0) { Write-Host "HOSTRUN-SELFTEST: FAIL ($failures)"; exit 1 }
Write-Host 'HOSTRUN-SELFTEST: PASS'
