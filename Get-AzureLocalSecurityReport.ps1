<#
.SYNOPSIS
  Generates an HTML + CSV report of the security configuration of Azure Local nodes.

.DESCRIPTION
  Run this script from a management machine (for example, the Windows Admin Center VM
  or a domain-joined workstation), NOT on the cluster nodes. It connects to each node
  through PowerShell Remoting (Invoke-Command), runs the checks, and builds the report
  locally.

  Checks per node:
    - Secured-core: VBS, HVCI, System Guard (DRTM), Secure Boot, TPM 2.0, Boot DMA protection
    - Baseline: Credential Guard, side channel mitigation, drift control
    - Data in transit: SMB signing, SMB cluster (intra-cluster) encryption
    - Data at rest: BitLocker on the boot volume and on the CSVs owned by the node
    - Application Control: applied policies and PowerShell language mode

  Optional: if the Azure CLI (az) is installed and signed in, and -ResourceGroup and
  -SubscriptionId are provided, the report also includes the compliance state of the
  Azure Local policies (Microsoft Cloud Security Benchmark) on the cluster resource.

  Azure Local nodes only run signed scripts, so do not run this file on the nodes.
  The commands sent to the nodes are compatible with Constrained Language Mode.

.PARAMETER Nodes
  Names of the cluster nodes.

.PARAMETER ClusterName
  Cluster name, used in the report title and file names.

.PARAMETER ResourceGroup
  Azure resource group of the Azure Local instance (optional, for the Azure policy section).

.PARAMETER SubscriptionId
  Azure subscription ID of the Azure Local instance (optional, for the Azure policy section).

.PARAMETER OutputFolder
  Folder for the report files. Default: the current user's Desktop.

.EXAMPLE
  .\Get-AzureLocalSecurityReport.ps1 -Nodes 'NODE-01','NODE-02' -ClusterName 'MY-CLUSTER'

.EXAMPLE
  .\Get-AzureLocalSecurityReport.ps1 -Nodes 'NODE-01','NODE-02' -ClusterName 'MY-CLUSTER' `
    -ResourceGroup 'rg-azurelocal' -SubscriptionId '<subscription-id>' -OutputFolder 'C:\Reports'

.NOTES
  - Use node names (Kerberos). To use IP addresses, configure WinRM TrustedHosts first.
  - If the file was downloaded, unblock it first: Unblock-File .\Get-AzureLocalSecurityReport.ps1
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory)][string[]]$Nodes,
    [Parameter(Mandatory)][string]$ClusterName,
    [string]$ResourceGroup,
    [string]$SubscriptionId,
    [string]$OutputFolder = (Join-Path $env:USERPROFILE 'Desktop')
)

$ErrorActionPreference = 'Stop'
if (-not (Test-Path $OutputFolder)) { New-Item -ItemType Directory -Path $OutputFolder -Force | Out-Null }

$cred = Get-Credential -Message 'Administrator credentials for the Azure Local nodes'

# ---------------------------------------------------------------------------
# Checks executed on each node (Constrained Language Mode compatible)
# ---------------------------------------------------------------------------
$checks = {
    $script:results = @()
    function Add-Check {
        param($Area, $Item, $Ok, $Value)
        $status = if ($Ok -eq $null) { 'INFO' } elseif ($Ok) { 'OK' } else { 'FAIL' }
        $script:results += [pscustomobject]@{
            Node   = $env:COMPUTERNAME
            Area   = $Area
            Item   = $Item
            Status = $status
            Value  = "$Value"
        }
    }

    # Azure Local security settings (AzureStackOSConfigAgent module)
    $features = @(
        @{ Name = 'VBS';                   Area = 'Secured-core' },
        @{ Name = 'HVCI';                  Area = 'Secured-core' },
        @{ Name = 'DRTM';                  Area = 'Secured-core' },
        @{ Name = 'CredentialGuard';       Area = 'Baseline' },
        @{ Name = 'SideChannelMitigation'; Area = 'Baseline' },
        @{ Name = 'DriftControl';          Area = 'Baseline' },
        @{ Name = 'SMBSigning';            Area = 'Data in transit' },
        @{ Name = 'SMBClusterEncryption';  Area = 'Data in transit' }
    )
    foreach ($f in $features) {
        try {
            $v = Get-AzsSecurity -FeatureName $f.Name -ErrorAction Stop
            Add-Check $f.Area "Get-AzsSecurity $($f.Name)" ($v -eq $true) $v
        } catch {
            Add-Check $f.Area "Get-AzsSecurity $($f.Name)" $null "not checked: $($_.Exception.Message)"
        }
    }

    # Secured-core: actual state
    try {
        $sb = Confirm-SecureBootUEFI -ErrorAction Stop
        Add-Check 'Secured-core' 'Secure Boot' ($sb -eq $true) $sb
    } catch { Add-Check 'Secured-core' 'Secure Boot' $false $_.Exception.Message }

    try {
        $tpm = Get-Tpm -ErrorAction Stop
        Add-Check 'Secured-core' 'TPM 2.0 present and ready' ($tpm.TpmPresent -and $tpm.TpmReady) "Present=$($tpm.TpmPresent) Ready=$($tpm.TpmReady)"
    } catch { Add-Check 'Secured-core' 'TPM 2.0' $false $_.Exception.Message }

    try {
        $dg = Get-CimInstance -Namespace root\Microsoft\Windows\DeviceGuard -ClassName Win32_DeviceGuard -ErrorAction Stop
        Add-Check 'Secured-core' 'VBS running (status 2)'                 ($dg.VirtualizationBasedSecurityStatus -eq 2) $dg.VirtualizationBasedSecurityStatus
        Add-Check 'Secured-core' 'HVCI running (service 2)'               ($dg.SecurityServicesRunning -contains 2) ($dg.SecurityServicesRunning -join ',')
        Add-Check 'Secured-core' 'System Guard running (service 3)'       ($dg.SecurityServicesRunning -contains 3) ($dg.SecurityServicesRunning -join ',')
        Add-Check 'Secured-core' 'Boot DMA protection (property 5)'       ($dg.AvailableSecurityProperties -contains 5) ($dg.AvailableSecurityProperties -join ',')
    } catch { Add-Check 'Secured-core' 'Device Guard' $false $_.Exception.Message }

    # Data at rest: BitLocker
    try {
        Get-ASBitLocker -VolumeType BootVolume -Local -ErrorAction Stop | ForEach-Object {
            Add-Check 'Data at rest' "BitLocker boot $($_.MountPoint)" ($_.VolumeStatus -eq 'FullyEncrypted') "$($_.VolumeStatus) / $($_.ProtectionStatus)"
        }
    } catch { Add-Check 'Data at rest' 'BitLocker boot' $null "not checked: $($_.Exception.Message)" }

    try {
        $csvs = @(Get-ASBitLocker -VolumeType ClusterSharedVolume -Local -ErrorAction Stop)
        if ($csvs.Count -eq 0) {
            Add-Check 'Data at rest' 'BitLocker CSV' $null 'no CSV owned by this node'
        }
        $csvs | ForEach-Object {
            Add-Check 'Data at rest' "BitLocker CSV $($_.MountPoint)" ($_.VolumeStatus -eq 'FullyEncrypted') "$($_.VolumeStatus) / $($_.ProtectionStatus) / $($_.EncryptionPercentage)%"
        }
    } catch { Add-Check 'Data at rest' 'BitLocker CSV' $null "not checked: $($_.Exception.Message)" }

    # Application Control
    Add-Check 'Application Control' 'PowerShell language mode' $null $ExecutionContext.SessionState.LanguageMode
    try {
        $ac = Get-ASLocalAppControlPolicyInfo -ErrorAction Stop
        Add-Check 'Application Control' 'Policies applied on the node' $null (($ac | Out-String).Trim() -replace '\s+', ' ')
    } catch {
        Add-Check 'Application Control' 'Get-ASLocalAppControlPolicyInfo' $null "not checked: $($_.Exception.Message)"
    }

    $script:results
}

# ---------------------------------------------------------------------------
# Collection
# ---------------------------------------------------------------------------
Write-Host "Collecting data from: $($Nodes -join ', ')..." -ForegroundColor Cyan
$data = @()
$connectionErrors = @()
foreach ($n in $Nodes) {
    try {
        $data += Invoke-Command -ComputerName $n -Credential $cred -ScriptBlock $checks -ErrorAction Stop |
            Select-Object Node, Area, Item, Status, Value
        Write-Host "  $n : OK" -ForegroundColor Green
    } catch {
        $connectionErrors += [pscustomobject]@{ Node = $n; Error = $_.Exception.Message }
        Write-Host "  $n : ERROR - $($_.Exception.Message)" -ForegroundColor Red
    }
}

# ---------------------------------------------------------------------------
# Optional: Azure policy compliance (requires a signed-in Azure CLI)
# ---------------------------------------------------------------------------
$policies = @()
if ($ResourceGroup -and $SubscriptionId -and (Get-Command az -ErrorAction SilentlyContinue)) {
    try {
        $ErrorActionPreference = 'Continue'   # az warnings on stderr must not stop the script
        Write-Host 'Querying Azure policy compliance (az)...' -ForegroundColor Cyan
        az account set --subscription $SubscriptionId 2>$null
        $clusterId = az resource list -g $ResourceGroup --resource-type 'Microsoft.AzureStackHCI/clusters' --query '[0].id' -o tsv 2>$null
        if ($clusterId) {
            $policies = az policy state list --resource $clusterId `
                --query "[].{Policy:policyDefinitionReferenceId, State:complianceState, Assignment:policyAssignmentName, EvaluatedOn:timestamp}" `
                -o json 2>$null | ConvertFrom-Json
        }
    } catch {
        Write-Host "  Could not query Azure: $($_.Exception.Message)" -ForegroundColor Yellow
    }
    $ErrorActionPreference = 'Stop'
} else {
    Write-Host 'Azure CLI not found, or -ResourceGroup/-SubscriptionId not provided: Azure section skipped.' -ForegroundColor Yellow
}

# ---------------------------------------------------------------------------
# Report
# ---------------------------------------------------------------------------
$stamp    = Get-Date -Format 'yyyyMMdd_HHmm'
$csvPath  = Join-Path $OutputFolder "SecurityReport_${ClusterName}_$stamp.csv"
$htmlPath = Join-Path $OutputFolder "SecurityReport_${ClusterName}_$stamp.html"

$data | Export-Csv -Path $csvPath -NoTypeInformation -Encoding UTF8

$summary = $data | Group-Object Node | ForEach-Object {
    [pscustomobject]@{
        'Node' = $_.Name
        'OK'   = @($_.Group | Where-Object Status -eq 'OK').Count
        'FAIL' = @($_.Group | Where-Object Status -eq 'FAIL').Count
        'INFO' = @($_.Group | Where-Object Status -eq 'INFO').Count
    }
}

$css = @'
<style>
 body { font-family: Segoe UI, Arial, sans-serif; margin: 24px; color: #1f2328; }
 h1 { font-size: 22px; margin-bottom: 4px; }
 h2 { font-size: 17px; margin-top: 28px; border-bottom: 1px solid #d0d7de; padding-bottom: 4px; }
 .meta { color: #57606a; font-size: 13px; }
 table { border-collapse: collapse; width: 100%; font-size: 13px; margin-top: 8px; }
 th { background: #f6f8fa; text-align: left; padding: 6px 8px; border: 1px solid #d0d7de; }
 td { padding: 6px 8px; border: 1px solid #d0d7de; vertical-align: top; word-break: break-word; }
 .ok   { background: #dafbe1; color: #116329; font-weight: 600; }
 .fail { background: #ffebe9; color: #a40e26; font-weight: 600; }
 .info { background: #ddf4ff; color: #0550ae; font-weight: 600; }
 .note { font-size: 12px; color: #57606a; }
</style>
'@

function Format-StatusCells([string]$Html) {
    $Html = $Html -replace '<td>OK</td>', '<td class="ok">OK</td>'
    $Html = $Html -replace '<td>FAIL</td>', '<td class="fail">FAIL</td>'
    $Html = $Html -replace '<td>INFO</td>', '<td class="info">INFO</td>'
    $Html = $Html -replace '<td>Compliant</td>', '<td class="ok">Compliant</td>'
    $Html = $Html -replace '<td>NonCompliant</td>', '<td class="fail">NonCompliant</td>'
    return $Html
}

$parts = @()
$parts += "<h1>Security report - $ClusterName</h1>"
$parts += "<div class='meta'>Generated on $(Get-Date -Format 'yyyy-MM-dd HH:mm') by $env:USERDOMAIN\$env:USERNAME on $env:COMPUTERNAME - Nodes: $($Nodes -join ', ')</div>"

$parts += '<h2>Summary per node</h2>'
$parts += Format-StatusCells ($summary | ConvertTo-Html -Fragment | Out-String)

if ($connectionErrors.Count -gt 0) {
    $parts += '<h2>Unreachable nodes</h2>'
    $parts += ($connectionErrors | ConvertTo-Html -Fragment | Out-String)
}

foreach ($area in 'Secured-core', 'Data in transit', 'Data at rest', 'Application Control', 'Baseline') {
    $rows = $data | Where-Object Area -eq $area | Sort-Object Item, Node
    if ($rows) {
        $parts += "<h2>$area</h2>"
        $parts += Format-StatusCells ($rows | Select-Object Node, Item, Status, Value | ConvertTo-Html -Fragment | Out-String)
    }
}

if ($policies) {
    $parts += '<h2>Azure Local policies in Azure (cluster resource)</h2>'
    $parts += Format-StatusCells ($policies | ConvertTo-Html -Fragment | Out-String)
    $parts += "<p class='note'>If all node checks are OK but the policies remain NonCompliant with an evaluation time after the changes, the issue is in the reporting/evaluation on the Azure side.</p>"
}

$parts += "<p class='note'>CSV data: $csvPath</p>"

ConvertTo-Html -Head $css -Title "Security $ClusterName" -Body ($parts -join "`n") |
    Out-File -FilePath $htmlPath -Encoding UTF8

Write-Host ''
Write-Host "HTML report: $htmlPath" -ForegroundColor Green
Write-Host "CSV data:    $csvPath" -ForegroundColor Green
$summary | Format-Table -AutoSize

try { Start-Process $htmlPath } catch { }
