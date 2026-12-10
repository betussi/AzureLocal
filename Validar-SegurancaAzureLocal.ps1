<#
.SYNOPSIS
  Valida as configurações de segurança de um nó do Azure Local.
.DESCRIPTION
  Rode em CADA nó (por Enter-PSSession ou RDP), como administrador.
  Cobre: Secured-core, dados em trânsito (SMB), dados em repouso (BitLocker)
  e Application Control. Gera uma tabela com OK / FALHA / INFO.
#>

# Compatível com Constrained Language Mode (sem chamadas .NET)
$script:resultado = @()
function Add-Check {
    param($Area, $Item, $Ok, $Valor)
    $status = if ($Ok -eq $null) { 'INFO' } elseif ($Ok) { 'OK' } else { 'FALHA' }
    $script:resultado += [pscustomobject]@{
        No     = $env:COMPUTERNAME
        Area   = $Area
        Item   = $Item
        Status = $status
        Valor  = "$Valor"
    }
}

# ---------- Configurações de segurança do Azure Local (AzureStackOSConfigAgent) ----------
$features = @(
    @{ Nome = 'VBS';                   Area = 'Secured-core' },
    @{ Nome = 'HVCI';                  Area = 'Secured-core' },
    @{ Nome = 'DRTM';                  Area = 'Secured-core' },
    @{ Nome = 'CredentialGuard';       Area = 'Baseline' },
    @{ Nome = 'SideChannelMitigation'; Area = 'Baseline' },
    @{ Nome = 'SMBSigning';            Area = 'Dados em trânsito' },
    @{ Nome = 'SMBClusterEncryption';  Area = 'Dados em trânsito' },
    @{ Nome = 'DriftControl';          Area = 'Baseline' }
)
foreach ($f in $features) {
    try {
        $v = Get-AzsSecurity -FeatureName $f.Nome -ErrorAction Stop
        Add-Check $f.Area "Get-AzsSecurity $($f.Nome)" ($v -eq $true) $v
    } catch {
        Add-Check $f.Area "Get-AzsSecurity $($f.Nome)" $null "não consultado: $($_.Exception.Message)"
    }
}

# ---------- Secured-core (estado real do hardware/SO) ----------
try {
    $sb = Confirm-SecureBootUEFI -ErrorAction Stop
    Add-Check 'Secured-core' 'Secure Boot' ($sb -eq $true) $sb
} catch { Add-Check 'Secured-core' 'Secure Boot' $false $_.Exception.Message }

try {
    $tpm = Get-Tpm -ErrorAction Stop
    Add-Check 'Secured-core' 'TPM 2.0 presente e pronto' ($tpm.TpmPresent -and $tpm.TpmReady) "Present=$($tpm.TpmPresent) Ready=$($tpm.TpmReady)"
} catch { Add-Check 'Secured-core' 'TPM 2.0' $false $_.Exception.Message }

try {
    $dg = Get-CimInstance -Namespace root\Microsoft\Windows\DeviceGuard -ClassName Win32_DeviceGuard -ErrorAction Stop
    Add-Check 'Secured-core' 'VBS em execução (status 2)' ($dg.VirtualizationBasedSecurityStatus -eq 2) $dg.VirtualizationBasedSecurityStatus
    Add-Check 'Secured-core' 'HVCI em execução (serviço 2)' ($dg.SecurityServicesRunning -contains 2) ($dg.SecurityServicesRunning -join ',')
    Add-Check 'Secured-core' 'System Guard em execução (serviço 3)' ($dg.SecurityServicesRunning -contains 3) ($dg.SecurityServicesRunning -join ',')
    Add-Check 'Secured-core' 'Boot DMA protection (propriedade 5)' ($dg.AvailableSecurityProperties -contains 5) ($dg.AvailableSecurityProperties -join ',')
} catch { Add-Check 'Secured-core' 'Device Guard' $false $_.Exception.Message }

# ---------- Dados em repouso (BitLocker) ----------
try {
    Get-ASBitLocker -VolumeType BootVolume -Local -ErrorAction Stop | ForEach-Object {
        Add-Check 'Dados em repouso' "BitLocker boot $($_.MountPoint)" ($_.VolumeStatus -eq 'FullyEncrypted') "$($_.VolumeStatus) / $($_.ProtectionStatus)"
    }
} catch { Add-Check 'Dados em repouso' 'BitLocker boot' $null "não consultado: $($_.Exception.Message)" }

try {
    $csvs = Get-ASBitLocker -VolumeType ClusterSharedVolume -Local -ErrorAction Stop
    if (-not $csvs) {
        Add-Check 'Dados em repouso' 'BitLocker CSV' $null 'nenhum CSV pertence a este nó (rode no outro nó)'
    }
    $csvs | ForEach-Object {
        Add-Check 'Dados em repouso' "BitLocker CSV $($_.MountPoint)" ($_.VolumeStatus -eq 'FullyEncrypted') "$($_.VolumeStatus) / $($_.ProtectionStatus) / $($_.EncryptionPercentage)%"
    }
} catch { Add-Check 'Dados em repouso' 'BitLocker CSV' $null "não consultado: $($_.Exception.Message)" }

# ---------- Application Control (WDAC) ----------
try {
    $ac = Get-ASLocalAppControlPolicyInfo -ErrorAction Stop
    Add-Check 'Application Control' 'Políticas locais' $null (($ac | Out-String).Trim() -replace '\s+', ' ')
} catch {
    Add-Check 'Application Control' 'Get-ASLocalAppControlPolicyInfo' $null "não consultado: $($_.Exception.Message)"
}

# ---------- Resultado ----------
"Modo de linguagem do PowerShell: $($ExecutionContext.SessionState.LanguageMode)"
$script:resultado | Format-Table No, Area, Item, Status, Valor -AutoSize -Wrap

$falhas = @($script:resultado | Where-Object Status -eq 'FALHA')
if ($falhas.Count -eq 0) {
    Write-Host "`nNenhuma FALHA encontrada em $env:COMPUTERNAME." -ForegroundColor Green
} else {
    Write-Host "`n$($falhas.Count) item(ns) com FALHA em $env:COMPUTERNAME." -ForegroundColor Yellow
}
