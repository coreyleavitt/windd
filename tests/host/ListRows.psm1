# ListRows.psm1 - the `windd list` table as rows, for list_e2e and span_e2e.
#
#   Get-ListRows text    rows of Kind disk | vol | err | section | trailing, each
#                        with the Disk it sits under and its Line

# The leading comma keeps a one-row listing an array.
function Get-ListRows([string] $text) {
  $rows = New-Object System.Collections.Generic.List[object]
  $disk = $null
  foreach ($l in ($text -split "`r?`n")) {
    if ($l -match '^disk:(\d+)\s') {
      $disk = [int] $Matches[1]
      $rows.Add([pscustomobject]@{ Kind = 'disk'; Disk = $disk; Line = $l })
    } elseif ($l -match '^  vol:') {
      $rows.Add([pscustomobject]@{ Kind = 'vol'; Disk = $disk; Line = $l })
    } elseif ($l -match '^  ! ') {
      $rows.Add([pscustomobject]@{ Kind = 'err'; Disk = $disk; Line = $l })
    } elseif ($l -match '^(volumes not mapped to a disk|disk interfaces that could not be read):') {
      $disk = $null
      $rows.Add([pscustomobject]@{ Kind = 'section'; Disk = $null; Line = $l })
    } elseif ($l -match '^  \S' -and $null -eq $disk -and $rows.Count -gt 0 -and
              @($rows | Where-Object Kind -eq 'section').Count -gt 0) {
      $rows.Add([pscustomobject]@{ Kind = 'trailing'; Disk = $null; Line = $l })
    }
  }
  , $rows.ToArray()
}

Export-ModuleMember -Function Get-ListRows
