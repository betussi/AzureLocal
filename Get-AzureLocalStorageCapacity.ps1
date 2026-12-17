<#
.SYNOPSIS
  Calculates the available storage capacity in an Azure Local cluster (Storage Spaces Direct),
  detecting the resiliency of every volume automatically.

.DESCRIPTION
  Run this script from a management machine (for example, the Windows Admin Center VM),
  NOT on the cluster nodes. It connects to one cluster node through PowerShell Remoting,
  collects pool, drive, volume and storage tier data, and reports:

    - Raw pool capacity, how much is already allocated, and the repair reserve
    - Every volume with its detected resiliency and storage efficiency:
        two-way mirror, three-way mirror, nested two-way mirror (4 copies),
        single parity, dual parity, and mirror-accelerated parity (tiered volumes)
    - Physical capacity committed by all volumes (what they would use when full)
    - Thin provisioning overcommit
    - How much each workload volume can still grow
    - Maximum size of a NEW volume for every resiliency supported by the cluster

  All capacity math is done in physical bytes on the pool, so volumes with different
  resiliency settings are handled correctly.

  Azure Local nodes only run signed scripts, so do not run this file on the nodes.
  The commands sent to the nodes are compatible with Constrained Language Mode.

.PARAMETER Node
  Name of any node in the cluster.

.PARAMETER NewVolumeResiliency
  Resiliency to highlight for a new volume. 'Auto' follows the Azure Local defaults:
  two-way mirror for 1-2 nodes, three-way mirror for 3+ nodes.

.PARAMETER MirrorTierPercent
  Percentage of a new mirror-accelerated parity volume placed on the mirror tier. Default: 20.

.PARAMETER ReserveDrives
  Number of capacity drives kept free as repair reserve. Default (-1): one per node, up to 4,
  as recommended for Storage Spaces Direct.

.PARAMETER Report
  Generates an HTML + CSV report in the folder set by -OutputFolder.

.PARAMETER OutputFolder
  Folder for the report files. Default: the current user's Desktop.

.EXAMPLE
  .\Get-AzureLocalStorageCapacity.ps1 -Node 'NODE-01'

.EXAMPLE
  .\Get-AzureLocalStorageCapacity.ps1 -Node 'NODE-01' -NewVolumeResiliency DualParity -Report -OutputFolder 'C:\Reports'

.NOTES
  - Dual parity efficiency follows the Microsoft fault tolerance tables (all-flash vs. hybrid).
  - Single parity efficiency is an estimate (RS 2+1 with 3 fault domains, RS 3+1 with 4 or more).
  - Fault domains = nodes. On single-node systems, fault domains = capacity drives.
  - If the file was downloaded, unblock it first: Unblock-File .\Get-AzureLocalStorageCapacity.ps1
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Node,
    [ValidateSet('Auto', 'TwoWayMirror', 'ThreeWayMirror', 'NestedTwoWayMirror', 'DualParity', 'MirrorAcceleratedParity')]
    [string]$NewVolumeResiliency = 'Auto',
    [ValidateRange(1, 99)][int]$MirrorTierPercent = 20,
    [int]$ReserveDrives = -1,
    [switch]$Report,
    [string]$OutputFolder = (Join-Path $env:USERPROFILE 'Desktop')
)

$ErrorActionPreference = 'Stop'
$cred = Get-Credential -Message "Administrator credentials for node $Node"

# ---------------------------------------------------------------------------
# Data collection on the node (raw values only, Constrained Language Mode compatible)
# ---------------------------------------------------------------------------
$collect = {
    $pool   = Get-StoragePool -IsPrimordial $false | Select-Object -First 1
    $disks  = @(Get-PhysicalDisk -StoragePool $pool | Where-Object { $_.Usage -ne 'Journal' })
    $nodes  = @(Get-ClusterNode)
    $csvs   = @(Get-ClusterSharedVolume -ErrorAction SilentlyContinue)

    $volumes = @(Get-VirtualDisk | ForEach-Object {
        $vd  = $_
        $csv = $csvs | Where-Object { $_.Name -like "*($($vd.FriendlyName))*" } | Select-Object -First 1
        $tiers = @($vd | Get-StorageTier -ErrorAction SilentlyContinue | ForEach-Object {
            [pscustomobject]@{
                Name                   = $_.FriendlyName
                ResiliencySettingName  = "$($_.ResiliencySettingName)"
                NumberOfDataCopies     = $_.NumberOfDataCopies
                PhysicalDiskRedundancy = $_.PhysicalDiskRedundancy
                SizeBytes              = $_.Size
                FootprintBytes         = $_.FootprintOnPool
            }
        })
        [pscustomobject]@{
            Name                   = $vd.FriendlyName
            ResiliencySettingName  = "$($vd.ResiliencySettingName)"
            NumberOfDataCopies     = $vd.NumberOfDataCopies
            PhysicalDiskRedundancy = $vd.PhysicalDiskRedundancy
            Provisioning           = "$($vd.ProvisioningType)"
            SizeBytes              = $vd.Size
            AllocatedBytes         = $vd.AllocatedSize
            FootprintBytes         = $vd.FootprintOnPool
            Health                 = "$($vd.HealthStatus)"
            Tiers                  = $tiers
            Owner                  = if ($csv) { "$($csv.OwnerNode)" } else { '' }
            Path                   = if ($csv) { "$($csv.SharedVolumeInfo.FriendlyVolumeName)" } else { '' }
            UsedBytes              = if ($csv) { $csv.SharedVolumeInfo.Partition.UsedSpace } else { $null }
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
        HasHdd        = @($disks | Where-Object { "$($_.MediaType)" -eq 'HDD' }).Count -gt 0
        LargestDisk   = ($disks | Measure-Object -Property Size -Maximum).Maximum
        DiskSummary   = ($disks | Group-Object MediaType, Size | ForEach-Object { "$($_.Count)x $($_.Name)" }) -join '; '
        Volumes       = $volumes
    }
}

Write-Host "Collecting cluster data through $Node..." -ForegroundColor Cyan
$d = Invoke-Command -ComputerName $Node -Credential $cred -ScriptBlock $collect

# ---------------------------------------------------------------------------
# Efficiency helpers
# ---------------------------------------------------------------------------
function ConvertTo-TB([double]$Bytes) { [math]::Round($Bytes / 1TB, 2) }
function ConvertTo-Pct([double]$Value) { '{0:N1}%' -f ($Value * 100) }

$nodeCount    = [int]$d.NodeCount
$faultDomains = if ($nodeCount -le 1) { [int]$d.DiskCount } else { $nodeCount }
$allFlash     = -not $d.HasHdd

function Get-DualParityEfficiency([int]$FaultDomains, [bool]$AllFlash) {
    # Microsoft fault tolerance tables (Azure Local / Storage Spaces Direct)
    if ($FaultDomains -lt 4) { return $null }
    if ($FaultDomains -le 6) { return 0.5 }          # RS 2+2
    if ($FaultDomains -le 8) { return (4 / 6) }      # RS 4+2
    if ($AllFlash) {
        if ($FaultDomains -le 15) { return 0.75 }    # RS 6+2
        return 0.8                                    # LRC (12,2,1)
    }
    if ($FaultDomains -le 11) { return (4 / 6) }     # RS 4+2
    return (8 / 11)                                   # LRC (8,2,1)
}

function Get-SingleParityEfficiency([int]$FaultDomains) {
    # Estimate: RS 2+1 with 3 fault domains, RS 3+1 with 4 or more
    if ($FaultDomains -lt 3) { return $null }
    if ($FaultDomains -eq 3) { return (2 / 3) }
    return 0.75
}

function Get-LayoutEfficiency($Resiliency, $Copies, $Redundancy) {
    switch ($Resiliency) {
        'Mirror' { if ([int]$Copies -gt 0) { return (1 / [int]$Copies) } }
        'Parity' {
            if ([int]$Redundancy -ge 2) { return (Get-DualParityEfficiency $faultDomains $allFlash) }
            return (Get-SingleParityEfficiency $faultDomains)
        }
    }
    return $null
}

function Get-LayoutName($Resiliency, $Copies, $Redundancy) {
    switch ($Resiliency) {
        'Mirror' {
            switch ([int]$Copies) {
                2 { return 'Two-way mirror' }
                3 { return 'Three-way mirror' }
                4 { return 'Nested two-way mirror' }
                default { return "Mirror ($Copies copies)" }
            }
        }
        'Parity' { if ([int]$Redundancy -ge 2) { return 'Dual parity' } else { return 'Single parity' } }
    }
    return "$Resiliency"
}

# ---------------------------------------------------------------------------
# Per-volume analysis
# ---------------------------------------------------------------------------
$volumes = foreach ($v in $d.Volumes) {
    $size = [double]$v.SizeBytes
    $eff = $null
    $layout = ''

    $tiers = @($v.Tiers | Where-Object { [double]$_.SizeBytes -gt 0 })
    if ($tiers.Count -gt 0) {
        # Tiered volume (mirror-accelerated parity or single-tier volume created with tiers)
        $physical = 0.0; $parts = @(); $ok = $true
        foreach ($t in $tiers) {
            $te = Get-LayoutEfficiency $t.ResiliencySettingName $t.NumberOfDataCopies $t.PhysicalDiskRedundancy
            if (-not $te) { $ok = $false; break }
            $physical += [double]$t.SizeBytes / $te
            $parts += '{0} {1}' -f (Get-LayoutName $t.ResiliencySettingName $t.NumberOfDataCopies $t.PhysicalDiskRedundancy), ('{0:N0}%' -f (100 * [double]$t.SizeBytes / $size))
        }
        if ($ok -and $physical -gt 0) {
            $eff = $size / $physical
            $layout = if ($tiers.Count -gt 1) { 'Mirror-accelerated parity: ' + ($parts -join ' + ') } else { ($parts[0] -replace ' \d+%$', '') }
        }
    }
    if (-not $eff) {
        $eff = Get-LayoutEfficiency $v.ResiliencySettingName $v.NumberOfDataCopies $v.PhysicalDiskRedundancy
        $layout = Get-LayoutName $v.ResiliencySettingName $v.NumberOfDataCopies $v.PhysicalDiskRedundancy
    }

    # Measured efficiency (allocated logical / footprint), used as fallback and as a cross-check
    $measured = $null
    if ([double]$v.AllocatedBytes -gt 0 -and [double]$v.FootprintBytes -gt 0) {
        $measured = [double]$v.AllocatedBytes / [double]$v.FootprintBytes
    }
    if (-not $eff) {
        if ($measured) { $eff = $measured; $layout += ' (measured)' } else { $eff = 0.5; $layout += ' (assumed 50%)' }
    }

    [pscustomobject]@{
        Name           = $v.Name
        Layout         = $layout
        Efficiency     = $eff
        Measured       = $measured
        Provisioning   = $v.Provisioning
        SizeBytes      = $size
        CommittedBytes = $size / $eff          # physical bytes when the volume is full
        FootprintBytes = [double]$v.FootprintBytes
        UsedBytes      = $v.UsedBytes
        Owner          = $v.Owner
        Path           = $v.Path
        Health         = $v.Health
        IsWorkload     = ($v.Name -notlike 'Infrastructure*' -and $v.Name -notlike 'ClusterPerformanceHistory*')
    }
}

# ---------------------------------------------------------------------------
# Pool-level calculations (physical bytes)
# ---------------------------------------------------------------------------
$poolSize      = [double]$d.PoolSize
$poolAllocated = [double]$d.PoolAllocated
$reserveCount  = if ($ReserveDrives -ge 0) { $ReserveDrives } else { [math]::Min([math]::Max($nodeCount, 1), 4) }
$reserve       = [double]$d.LargestDisk * $reserveCount
$capacity      = [math]::Max([double]0, $poolSize - $reserve)                     # physical space usable by volumes
$committed     = [double](($volumes | Measure-Object -Property CommittedBytes -Sum).Sum)
$freeCommit    = [math]::Max([double]0, $capacity - $committed)                    # physical, no overcommit
$freeNow       = [math]::Max([double]0, $capacity - $poolAllocated)                # physical, ignoring thin promises
$overcommit    = $committed -gt $capacity

# ---------------------------------------------------------------------------
# New volume options
# ---------------------------------------------------------------------------
$dualEff   = Get-DualParityEfficiency $faultDomains $allFlash
$mapEff    = $null
if ($dualEff -and $faultDomains -ge 4) {
    $m = $MirrorTierPercent / 100
    $mapEff = 1 / ($m * 3 + (1 - $m) / $dualEff)
}

$autoChoice = if ($nodeCount -ge 3) { 'ThreeWayMirror' } else { 'TwoWayMirror' }
$highlight  = if ($NewVolumeResiliency -eq 'Auto') { $autoChoice } else { $NewVolumeResiliency }

$optionDefs = @(
    @{ Key = 'TwoWayMirror';            Name = 'Two-way mirror';            Eff = 0.5;      Supported = ($faultDomains -ge 2) }
    @{ Key = 'ThreeWayMirror';          Name = 'Three-way mirror';          Eff = (1 / 3);  Supported = ($faultDomains -ge 3) }
    @{ Key = 'NestedTwoWayMirror';      Name = 'Nested two-way mirror';     Eff = 0.25;     Supported = ($nodeCount -eq 2) }
    @{ Key = 'DualParity';              Name = 'Dual parity';               Eff = $dualEff; Supported = ($null -ne $dualEff) }
    @{ Key = 'MirrorAcceleratedParity'; Name = "Mirror-accelerated parity ($MirrorTierPercent% three-way mirror)"; Eff = $mapEff; Supported = ($null -ne $mapEff) }
)

$options = foreach ($o in $optionDefs) {
    [pscustomobject]@{
        'Resiliency'                    = $o.Name + $(if ($o.Key -eq $highlight) { '  <== selected' } else { '' })
        'Efficiency'                    = if ($o.Eff) { ConvertTo-Pct $o.Eff } else { '-' }
        'Supported'                     = if ($o.Supported) { 'Yes' } else { 'No' }
        'Max new volume, no overcommit (TB)' = if ($o.Supported) { ConvertTo-TB ($freeCommit * $o.Eff) } else { '-' }
        'Max new volume, thin overcommit (TB)' = if ($o.Supported) { ConvertTo-TB ($freeNow * $o.Eff) } else { '-' }
    }
}

# ---------------------------------------------------------------------------
# Tables
# ---------------------------------------------------------------------------
$volumeTable = $volumes | ForEach-Object {
    [pscustomobject]@{
        'Volume'               = $_.Name
        'Resiliency'           = $_.Layout
        'Efficiency'           = ConvertTo-Pct $_.Efficiency
        'Provisioning'         = $_.Provisioning
        'Size (TB)'            = ConvertTo-TB $_.SizeBytes
        'Used in FS (TB)'      = if ($_.UsedBytes -ne $null) { ConvertTo-TB $_.UsedBytes } else { '-' }
        'Pool footprint (TB)'  = ConvertTo-TB $_.FootprintBytes
        'Committed when full (TB)' = ConvertTo-TB $_.CommittedBytes
        'Can grow by (TB)'     = if ($_.IsWorkload) { ConvertTo-TB ($freeCommit * $_.Efficiency) } else { '-' }
        'Owner'                = $_.Owner
        'Path'                 = $_.Path
        'Health'               = $_.Health
    }
}

$summary = [ordered]@{
    'Cluster'                                   = $d.Cluster
    'Storage pool'                              = "$($d.Pool) ($($d.PoolHealth))"
    'Nodes / fault domains'                     = "$nodeCount / $faultDomains"
    'Capacity drives'                           = "$($d.DiskCount) ($($d.DiskSummary))"
    'Media'                                     = if ($allFlash) { 'All-flash' } else { 'Hybrid (HDD capacity)' }
    'Raw pool capacity (TB)'                    = ConvertTo-TB $poolSize
    "Repair reserve - $reserveCount drive(s) (TB)" = ConvertTo-TB $reserve
    'Physical capacity for volumes (TB)'        = ConvertTo-TB $capacity
    'Physical space allocated now (TB)'         = ConvertTo-TB $poolAllocated
    'Physical space committed by volumes (TB)'  = ConvertTo-TB $committed
    'Physical free, no overcommit (TB)'         = ConvertTo-TB $freeCommit
    'Physical free, ignoring thin promises (TB)' = ConvertTo-TB $freeNow
    'Thin overcommit'                           = if ($overcommit) { 'YES' } else { 'No' }
}

# ---------------------------------------------------------------------------
# Console output
# ---------------------------------------------------------------------------
Write-Host "`n===== Storage capacity - $($d.Cluster) =====" -ForegroundColor Green
$summary.GetEnumerator() | ForEach-Object { "{0,-46} {1}" -f $_.Key, $_.Value }

Write-Host "`n===== Volumes =====" -ForegroundColor Green
$volumeTable | Format-Table -AutoSize -Wrap

Write-Host '===== New volume options =====' -ForegroundColor Green
$options | Format-Table -AutoSize

$notes = @()
if ($overcommit) {
    $notes += "WARNING: volumes would need $(ConvertTo-TB $committed) TB of physical space when full, but only $(ConvertTo-TB $capacity) TB is available after the repair reserve. Thin volumes are overcommitted: monitor usage closely, because volumes go offline if the pool fills up."
}
$notes += "'No overcommit' sizes guarantee that every volume can be filled completely. 'Thin overcommit' sizes only count data written today and rely on thin provisioning."
$notes += "'Can grow by' is how much a workload volume can be extended without overcommit, using its own resiliency."
if ($nodeCount -ge 2) { $notes += 'Tip: to balance I/O, prefer one workload volume per node.' }
if ($highlight -eq 'NestedTwoWayMirror' -and $nodeCount -ne 2) { $notes += 'Nested resiliency is only supported on 2-node clusters.' }
Write-Host '===== Notes =====' -ForegroundColor Green
$notes | ForEach-Object { if ($_ -like 'WARNING*') { Write-Host $_ -ForegroundColor Yellow } else { $_ } }

# ---------------------------------------------------------------------------
# Recommendation
# ---------------------------------------------------------------------------
$recommendation = @()
$selected = $optionDefs | Where-Object { $_.Key -eq $highlight } | Select-Object -First 1
if (-not $selected.Supported) {
    $recommendation += "WARNING: '$($selected.Name)' is not supported on this cluster ($nodeCount node(s)). Using the default for this cluster instead."
    $selected = $optionDefs | Where-Object { $_.Key -eq $autoChoice } | Select-Object -First 1
}
$selEff     = [double]$selected.Eff
$maxNew     = $freeCommit * $selEff
$workload   = @($volumes | Where-Object { $_.IsWorkload })
$missingVol = if ($nodeCount -ge 2) { [math]::Max(0, $nodeCount - $workload.Count) } else { 0 }

switch ($selected.Key) {
    'TwoWayMirror'   { $newVolParams = '-ResiliencySettingName Mirror -NumberOfDataCopies 2' }
    'ThreeWayMirror' { $newVolParams = '-ResiliencySettingName Mirror -NumberOfDataCopies 3' }
    'DualParity'     { $newVolParams = '-ResiliencySettingName Parity -PhysicalDiskRedundancy 2' }
    default          { $newVolParams = $null }   # nested and mirror-accelerated parity use storage tiers
}

if ("$($d.PoolHealth)" -ne 'Healthy') {
    $recommendation += "WARNING: the storage pool health is '$($d.PoolHealth)'. Fix the pool before creating or expanding volumes."
}

if ($overcommit) {
    $recommendation += "Do NOT create or expand volumes. The existing volumes already commit $(ConvertTo-TB $committed) TB of physical space against $(ConvertTo-TB $capacity) TB available."
    $recommendation += 'Reduce the size of thin volumes, move data, or add capacity drives/nodes before growing storage.'
}
elseif ($maxNew -lt 100GB) {
    $recommendation += "Practically no capacity left for new volumes ($(ConvertTo-TB $maxNew) TB with $($selected.Name)). Plan a capacity expansion."
}
else {
    if ($missingVol -gt 0) {
        $perVolumeGB = [math]::Floor(($maxNew / $missingVol) / 1GB)
        $recommendation += "Create $missingVol new workload volume(s) so that each node owns one (better I/O balance): up to $perVolumeGB GB each, using $($selected.Name)."
        $nextIndex = $workload.Count + 1
        $example = "New-Volume -FriendlyName 'CSV{0:D2}' -StoragePoolFriendlyName '$($d.Pool)' -FileSystem CSVFS_ReFS -Size $($perVolumeGB)GB -ProvisioningType Thin" -f $nextIndex
        if ($newVolParams) { $example += " $newVolParams" }
        $recommendation += "Example: $example"
    }
    else {
        $recommendation += "There is already one workload volume per node. Options:"
        $recommendation += "  a) Create one more volume of up to $(ConvertTo-TB $maxNew) TB with $($selected.Name); or"
        if ($workload.Count -gt 0) {
            $share = $freeCommit / $workload.Count
            $growText = ($workload | ForEach-Object { "{0} +{1} TB" -f $_.Name, (ConvertTo-TB ($share * $_.Efficiency)) }) -join ', '
            $recommendation += "  b) Split the free space evenly and expand the existing volumes: $growText."
            $recommendation += '     Expand with Resize-VirtualDisk, then Resize-Partition to the maximum supported size.'
        }
    }
    if (-not $newVolParams) {
        $recommendation += "$($selected.Name) volumes are created with storage tiers; follow the Microsoft documentation for the exact New-Volume syntax."
    }
    $recommendation += 'After creating a volume: enable BitLocker (Enable-ASBitLocker -VolumeType ClusterSharedVolume -Local -MountPoint <path> on the owner node, in a maintenance window: VMs on the volume go offline and must be started again), then create the Azure storage path.'
    $recommendation += 'Keep the repair reserve free: do not allocate it to volumes.'
}

Write-Host "`n===== Recommendation =====" -ForegroundColor Green
$recommendation | ForEach-Object { if ($_ -like 'WARNING*' -or $_ -like 'Do NOT*') { Write-Host $_ -ForegroundColor Yellow } else { $_ } }

# ---------------------------------------------------------------------------
# Optional report
# ---------------------------------------------------------------------------
if ($Report) {
    if (-not (Test-Path $OutputFolder)) { New-Item -ItemType Directory -Path $OutputFolder -Force | Out-Null }
    $stamp = Get-Date -Format 'yyyyMMdd_HHmm'
    $base  = Join-Path $OutputFolder "StorageCapacity_$($d.Cluster)_$stamp"
    $volumeTable | Export-Csv "$base-volumes.csv" -NoTypeInformation -Encoding UTF8
    $options | Export-Csv "$base-newvolume.csv" -NoTypeInformation -Encoding UTF8

    $css = @'
<style>
 body { font-family: Segoe UI, Arial, sans-serif; margin: 24px; color: #1f2328; }
 h1 { font-size: 22px; } h2 { font-size: 17px; margin-top: 28px; border-bottom: 1px solid #d0d7de; }
 table { border-collapse: collapse; font-size: 13px; margin-top: 8px; }
 th { background: #f6f8fa; text-align: left; padding: 6px 8px; border: 1px solid #d0d7de; }
 td { padding: 6px 8px; border: 1px solid #d0d7de; }
 .meta, .note { color: #57606a; font-size: 12px; }
 .warn { color: #9a6700; font-weight: 600; }
</style>
'@
    $summaryTable = $summary.GetEnumerator() | ForEach-Object { [pscustomobject]@{ Item = $_.Key; Value = $_.Value } }
    $body  = "<h1>Storage capacity - $($d.Cluster)</h1>"
    $body += "<div class='meta'>Generated on $(Get-Date -Format 'yyyy-MM-dd HH:mm') from $env:COMPUTERNAME</div>"
    $body += '<h2>Summary</h2>' + ($summaryTable | ConvertTo-Html -Fragment | Out-String)
    $body += '<h2>Volumes</h2>' + ($volumeTable | ConvertTo-Html -Fragment | Out-String)
    $body += '<h2>New volume options</h2>' + ($options | ConvertTo-Html -Fragment | Out-String)
    $body += '<h2>Notes</h2>' + (($notes | ForEach-Object { if ($_ -like 'WARNING*') { "<p class='warn'>$_</p>" } else { "<p class='note'>$_</p>" } }) -join "`n")
    $body += '<h2>Recommendation</h2>' + (($recommendation | ForEach-Object {
        $line = $_ -replace '&', '&amp;' -replace '<', '&lt;' -replace '>', '&gt;'
        if ($_ -like 'WARNING*' -or $_ -like 'Do NOT*') { "<p class='warn'>$line</p>" }
        elseif ($_ -like 'Example:*') { "<p><code>$line</code></p>" }
        else { "<p>$line</p>" }
    }) -join "`n")
    ConvertTo-Html -Head $css -Title "Storage capacity $($d.Cluster)" -Body $body | Out-File "$base.html" -Encoding UTF8

    Write-Host "`nHTML report: $base.html" -ForegroundColor Green
    Write-Host "CSV data:    $base-volumes.csv / $base-newvolume.csv" -ForegroundColor Green
    try { Start-Process "$base.html" } catch { }
}
