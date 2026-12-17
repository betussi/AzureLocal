<#
.SYNOPSIS
  Calculates the available storage capacity in an Azure Local cluster (Storage Spaces Direct).

.DESCRIPTION
  Run this script from a management machine (for example, the Windows Admin Center VM),
  NOT on the cluster nodes. It connects to one cluster node through PowerShell Remoting,
  collects pool, disk and volume data, and reports:

    - Raw pool capacity and how much is already allocated
    - Recommended repair reserve (one capacity drive per node, up to 4)
    - Total and free usable capacity for the selected resiliency (two-way mirror by default)
    - Existing volumes (provisioned size vs. footprint on the pool)
    - Thin provisioning overcommit
    - Suggested maximum size for a new volume or for expanding an existing one

  Optionally generates an HTML + CSV report.

  Azure Local nodes only run signed scripts, so do not run this file on the nodes.
  The commands sent to the nodes are compatible with Constrained Language Mode.

.PARAMETER Node
  Name of any node in the cluster.

.PARAMETER DataCopies
  Number of data copies of the resiliency setting. 2 = two-way mirror (default for 2-node clusters).

.PARAMETER Report
  Generates an HTML + CSV report in the folder set by -OutputFolder.

.PARAMETER OutputFolder
  Folder for the report files. Default: the current user's Desktop.

.EXAMPLE
  .\Get-AzureLocalStorageCapacity.ps1 -Node 'NODE-01'

.EXAMPLE
  .\Get-AzureLocalStorageCapacity.ps1 -Node 'NODE-01' -Report -OutputFolder 'C:\Reports'

.NOTES
  If the file was downloaded, unblock it first: Unblock-File .\Get-AzureLocalStorageCapacity.ps1
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Node,
    [ValidateSet(2, 3)][int]$DataCopies = 2,
    [switch]$Report,
    [string]$OutputFolder = (Join-Path $env:USERPROFILE 'Desktop')
)

$ErrorActionPreference = 'Stop'
$cred = Get-Credential -Message "Administrator credentials for node $Node"

# ---------------------------------------------------------------------------
# Data collection on the node (Constrained Language Mode compatible)
# ---------------------------------------------------------------------------
$collect = {
    $pool   = Get-StoragePool -IsPrimordial $false | Select-Object -First 1
    $disks  = @(Get-PhysicalDisk -StoragePool $pool | Where-Object { $_.Usage -ne 'Journal' })
    $nodes  = @(Get-ClusterNode)
    $csvs   = @(Get-ClusterSharedVolume -ErrorAction SilentlyContinue)

    $volumes = @(Get-VirtualDisk | ForEach-Object {
        $vd  = $_
        $csv = $csvs | Where-Object { $_.Name -like "*($($vd.FriendlyName))*" } | Select-Object -First 1
        [pscustomobject]@{
            Name          = $vd.FriendlyName
            Provisioning  = "$($vd.ProvisioningType)"
            Resiliency    = "$($vd.ResiliencySettingName)"
            Copies        = $vd.NumberOfDataCopies
            SizeBytes     = $vd.Size
            FootprintBytes = $vd.FootprintOnPool
            Health        = "$($vd.HealthStatus)"
            Owner         = if ($csv) { "$($csv.OwnerNode)" } else { '' }
            Path          = if ($csv) { "$($csv.SharedVolumeInfo.FriendlyVolumeName)" } else { '' }
            UsedBytes     = if ($csv) { $csv.SharedVolumeInfo.Partition.UsedSpace } else { $null }
        }
    })

    [pscustomobject]@{
        Cluster       = (Get-Cluster).Name
        Pool          = $pool.FriendlyName
        PoolHealth    = "$($pool.HealthStatus)"
        PoolSize      = $pool.Size
        PoolAllocated = $pool.AllocatedSize
        NodeCount     = $nodes.Count
        DiskCount     = $disks.Count
        LargestDisk   = ($disks | Measure-Object -Property Size -Maximum).Maximum
        DiskSummary   = ($disks | Group-Object MediaType, Size | ForEach-Object { "$($_.Count)x $($_.Name)" }) -join '; '
        Volumes       = $volumes
    }
}

Write-Host "Collecting cluster data through $Node..." -ForegroundColor Cyan
$d = Invoke-Command -ComputerName $Node -Credential $cred -ScriptBlock $collect

# ---------------------------------------------------------------------------
# Calculations (local machine)
# ---------------------------------------------------------------------------
function ConvertTo-TB([double]$Bytes) { [math]::Round($Bytes / 1TB, 2) }

$poolSize        = [double]$d.PoolSize
$poolAllocated   = [double]$d.PoolAllocated
$reserveDisks    = [math]::Min([int]$d.NodeCount, 4)
$reserve         = [double]$d.LargestDisk * $reserveDisks
$usableTotal     = ($poolSize - $reserve) / $DataCopies                     # total usable capacity for the resiliency
$freePhysical    = [math]::Max([double]0, $poolSize - $poolAllocated - $reserve)
$freeUsable      = $freePhysical / $DataCopies                              # usable space still free on the pool
$provisioned     = [double](($d.Volumes | Measure-Object -Property SizeBytes -Sum).Sum)
$freeToProvision = [math]::Max([double]0, $usableTotal - $provisioned)              # without overcommitting

$volumeTable = $d.Volumes | ForEach-Object {
    [pscustomobject]@{
        'Volume'          = $_.Name
        'Provisioning'    = $_.Provisioning
        'Resiliency'      = "$($_.Resiliency) ($($_.Copies) copies)"
        'Size (TB)'       = ConvertTo-TB $_.SizeBytes
        'Used in FS (TB)' = if ($_.UsedBytes -ne $null) { ConvertTo-TB $_.UsedBytes } else { '-' }
        'Pool footprint (TB)' = ConvertTo-TB $_.FootprintBytes
        'Owner'           = $_.Owner
        'Path'            = $_.Path
        'Health'          = $_.Health
    }
}

$summary = [ordered]@{
    'Cluster'                                    = $d.Cluster
    'Storage pool'                               = "$($d.Pool) ($($d.PoolHealth))"
    'Nodes / capacity drives'                    = "$($d.NodeCount) nodes / $($d.DiskCount) drives ($($d.DiskSummary))"
    'Raw pool capacity (TB)'                     = ConvertTo-TB $poolSize
    'Already allocated on pool (TB)'             = ConvertTo-TB $poolAllocated
    "Repair reserve - $reserveDisks drive(s) (TB)" = ConvertTo-TB $reserve
    "Total usable capacity, $DataCopies copies (TB)" = ConvertTo-TB $usableTotal
    'Sum of provisioned volumes (TB)'            = ConvertTo-TB $provisioned
    'Free to provision without overcommit (TB)'  = ConvertTo-TB $freeToProvision
    'Usable physical space still free (TB)'      = ConvertTo-TB $freeUsable
}

# ---------------------------------------------------------------------------
# Console output
# ---------------------------------------------------------------------------
Write-Host "`n===== Storage capacity - $($d.Cluster) =====" -ForegroundColor Green
$summary.GetEnumerator() | ForEach-Object { "{0,-48} {1}" -f $_.Key, $_.Value }

Write-Host "`n===== Volumes =====" -ForegroundColor Green
$volumeTable | Format-Table -AutoSize

Write-Host '===== Recommendation =====' -ForegroundColor Green
$recommendation = @()
if ($provisioned -gt $usableTotal) {
    $recommendation += "WARNING: provisioned volumes ($(ConvertTo-TB $provisioned) TB) exceed the usable capacity ($(ConvertTo-TB $usableTotal) TB)."
    $recommendation += 'Thin volumes are overcommitted. If they fill beyond the real capacity, they go offline. Monitor usage closely.'
    $recommendation | ForEach-Object { Write-Host $_ -ForegroundColor Yellow }
} else {
    $recommendation += ("New volume or expansion without overcommit: up to {0} TB ({1:N0} GB)" -f (ConvertTo-TB $freeToProvision), [math]::Floor($freeToProvision / 1GB))
    $smallest = $d.Volumes |
        Where-Object { $_.Name -notlike 'Infrastructure*' -and $_.Name -notlike 'ClusterPerformanceHistory*' } |
        Sort-Object SizeBytes | Select-Object -First 1
    if ($smallest) {
        $expandTo = [double]$smallest.SizeBytes + $freeToProvision
        $recommendation += ("Expand '{0}' up to: {1} TB ({2:N0} GB)" -f $smallest.Name, (ConvertTo-TB $expandTo), [math]::Floor($expandTo / 1GB))
    }
    $recommendation += 'Tip: to balance I/O, prefer one workload volume per node (for example, CSV01 and CSV02).'
    $recommendation | ForEach-Object { $_ }
}

# ---------------------------------------------------------------------------
# Optional report
# ---------------------------------------------------------------------------
if ($Report) {
    if (-not (Test-Path $OutputFolder)) { New-Item -ItemType Directory -Path $OutputFolder -Force | Out-Null }
    $stamp = Get-Date -Format 'yyyyMMdd_HHmm'
    $base  = Join-Path $OutputFolder "StorageCapacity_$($d.Cluster)_$stamp"
    $volumeTable | Export-Csv "$base.csv" -NoTypeInformation -Encoding UTF8

    $css = @'
<style>
 body { font-family: Segoe UI, Arial, sans-serif; margin: 24px; color: #1f2328; }
 h1 { font-size: 22px; } h2 { font-size: 17px; margin-top: 28px; border-bottom: 1px solid #d0d7de; }
 table { border-collapse: collapse; font-size: 13px; margin-top: 8px; }
 th { background: #f6f8fa; text-align: left; padding: 6px 8px; border: 1px solid #d0d7de; }
 td { padding: 6px 8px; border: 1px solid #d0d7de; }
 .meta, .note { color: #57606a; font-size: 12px; }
</style>
'@
    $summaryTable = $summary.GetEnumerator() | ForEach-Object { [pscustomobject]@{ Item = $_.Key; Value = $_.Value } }
    $body  = "<h1>Storage capacity - $($d.Cluster)</h1>"
    $body += "<div class='meta'>Generated on $(Get-Date -Format 'yyyy-MM-dd HH:mm') from $env:COMPUTERNAME</div>"
    $body += '<h2>Summary</h2>' + ($summaryTable | ConvertTo-Html -Fragment | Out-String)
    $body += '<h2>Volumes</h2>' + ($volumeTable | ConvertTo-Html -Fragment | Out-String)
    $body += '<h2>Recommendation</h2>' + (($recommendation | ForEach-Object { "<p>$_</p>" }) -join "`n")
    $body += "<p class='note'>Repair reserve = one capacity drive per node (up to 4). Thin volumes only consume pool space for data actually written; the sum of provisioned sizes should not exceed the total usable capacity.</p>"
    ConvertTo-Html -Head $css -Title "Storage capacity $($d.Cluster)" -Body $body | Out-File "$base.html" -Encoding UTF8

    Write-Host "`nHTML report: $base.html" -ForegroundColor Green
    Write-Host "CSV data:    $base.csv" -ForegroundColor Green
    try { Start-Process "$base.html" } catch { }
}
