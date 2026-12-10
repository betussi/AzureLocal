<#
.SYNOPSIS
  Gera um relatório (HTML + CSV) das configurações de segurança dos nós do Azure Local.

.DESCRIPTION
  Rode este script numa máquina de gerenciamento (ex.: a VM do Windows Admin Center
  ou uma estação do domínio), NÃO dentro dos nós. Ele se conecta aos nós por
  PowerShell Remoting (Invoke-Command), coleta as verificações e monta o relatório
  localmente.

  Verificações por nó:
    - Secured-core: VBS, HVCI, System Guard (DRTM), Secure Boot, TPM 2.0, Boot DMA
    - Baseline: Credential Guard, Side channel mitigation, Drift control
    - Dados em trânsito: SMB signing, SMB cluster encryption
    - Dados em repouso: BitLocker no volume de boot e nos CSVs que o nó controla
    - Application Control: políticas aplicadas e modo de linguagem do PowerShell

  Opcional: se o Azure CLI (az) estiver instalado e logado, inclui o estado das
  políticas do Azure Local (MCSB) no recurso do cluster.

.EXAMPLE
  .\Gerar-RelatorioSegurancaAzureLocal.ps1

.EXAMPLE
  .\Gerar-RelatorioSegurancaAzureLocal.ps1 -Nodes 'ASCENTY-AZ-01','ASCENTY-AZ-02' -OutputFolder 'C:\Relatorios'

.NOTES
  - Use os nomes dos nós (Kerberos). Para usar IPs, é preciso configurar TrustedHosts.
  - Se o arquivo foi baixado da internet, desbloqueie antes: Unblock-File .\Gerar-RelatorioSegurancaAzureLocal.ps1
#>

[CmdletBinding()]
param(
    [string[]]$Nodes = @('ASCENTY-AZ-01', 'ASCENTY-AZ-02'),
    [string]$OutputFolder = (Join-Path $env:USERPROFILE 'Desktop'),
    [string]$ClusterName = 'ASCENTY-AZ-CLS',
    [string]$ResourceGroup = 'RG-ASCENTY-AZ',
    [string]$SubscriptionId = 'd43fde42-c672-485a-8a82-9f1dd6921f49'
)

$ErrorActionPreference = 'Stop'
if (-not (Test-Path $OutputFolder)) { New-Item -ItemType Directory -Path $OutputFolder -Force | Out-Null }

$cred = Get-Credential -Message 'Credencial de administrador dos nós do Azure Local'

# ---------------------------------------------------------------------------
# Bloco executado em cada nó (compatível com Constrained Language Mode)
# ---------------------------------------------------------------------------
$verificacoes = {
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

    # Configurações do Azure Local (módulo AzureStackOSConfigAgent)
    $features = @(
        @{ Nome = 'VBS';                   Area = 'Secured-core' },
        @{ Nome = 'HVCI';                  Area = 'Secured-core' },
        @{ Nome = 'DRTM';                  Area = 'Secured-core' },
        @{ Nome = 'CredentialGuard';       Area = 'Baseline' },
        @{ Nome = 'SideChannelMitigation'; Area = 'Baseline' },
        @{ Nome = 'DriftControl';          Area = 'Baseline' },
        @{ Nome = 'SMBSigning';            Area = 'Dados em trânsito' },
        @{ Nome = 'SMBClusterEncryption';  Area = 'Dados em trânsito' }
    )
    foreach ($f in $features) {
        try {
            $v = Get-AzsSecurity -FeatureName $f.Nome -ErrorAction Stop
            Add-Check $f.Area "Get-AzsSecurity $($f.Nome)" ($v -eq $true) $v
        } catch {
            Add-Check $f.Area "Get-AzsSecurity $($f.Nome)" $null "não consultado: $($_.Exception.Message)"
        }
    }

    # Secured-core: estado real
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
        Add-Check 'Secured-core' 'VBS em execução (status 2)'          ($dg.VirtualizationBasedSecurityStatus -eq 2) $dg.VirtualizationBasedSecurityStatus
        Add-Check 'Secured-core' 'HVCI em execução (serviço 2)'        ($dg.SecurityServicesRunning -contains 2) ($dg.SecurityServicesRunning -join ',')
        Add-Check 'Secured-core' 'System Guard em execução (serviço 3)' ($dg.SecurityServicesRunning -contains 3) ($dg.SecurityServicesRunning -join ',')
        Add-Check 'Secured-core' 'Boot DMA protection (propriedade 5)'  ($dg.AvailableSecurityProperties -contains 5) ($dg.AvailableSecurityProperties -join ',')
    } catch { Add-Check 'Secured-core' 'Device Guard' $false $_.Exception.Message }

    # Dados em repouso: BitLocker
    try {
        Get-ASBitLocker -VolumeType BootVolume -Local -ErrorAction Stop | ForEach-Object {
            Add-Check 'Dados em repouso' "BitLocker boot $($_.MountPoint)" ($_.VolumeStatus -eq 'FullyEncrypted') "$($_.VolumeStatus) / $($_.ProtectionStatus)"
        }
    } catch { Add-Check 'Dados em repouso' 'BitLocker boot' $null "não consultado: $($_.Exception.Message)" }

    try {
        $csvs = @(Get-ASBitLocker -VolumeType ClusterSharedVolume -Local -ErrorAction Stop)
        if ($csvs.Count -eq 0) {
            Add-Check 'Dados em repouso' 'BitLocker CSV' $null 'nenhum CSV pertence a este nó'
        }
        $csvs | ForEach-Object {
            Add-Check 'Dados em repouso' "BitLocker CSV $($_.MountPoint)" ($_.VolumeStatus -eq 'FullyEncrypted') "$($_.VolumeStatus) / $($_.ProtectionStatus) / $($_.EncryptionPercentage)%"
        }
    } catch { Add-Check 'Dados em repouso' 'BitLocker CSV' $null "não consultado: $($_.Exception.Message)" }

    # Application Control
    Add-Check 'Application Control' 'Modo de linguagem do PowerShell' $null $ExecutionContext.SessionState.LanguageMode
    try {
        $ac = Get-ASLocalAppControlPolicyInfo -ErrorAction Stop
        Add-Check 'Application Control' 'Políticas aplicadas no nó' $null (($ac | Out-String).Trim() -replace '\s+', ' ')
    } catch {
        Add-Check 'Application Control' 'Get-ASLocalAppControlPolicyInfo' $null "não consultado: $($_.Exception.Message)"
    }

    $script:resultado
}

# ---------------------------------------------------------------------------
# Coleta nos nós
# ---------------------------------------------------------------------------
Write-Host "Coletando dados de: $($Nodes -join ', ')..." -ForegroundColor Cyan
$dados = @()
$errosConexao = @()
foreach ($n in $Nodes) {
    try {
        $dados += Invoke-Command -ComputerName $n -Credential $cred -ScriptBlock $verificacoes -ErrorAction Stop |
            Select-Object No, Area, Item, Status, Valor
        Write-Host "  $n : OK" -ForegroundColor Green
    } catch {
        $errosConexao += [pscustomobject]@{ No = $n; Erro = $_.Exception.Message }
        Write-Host "  $n : ERRO - $($_.Exception.Message)" -ForegroundColor Red
    }
}

# ---------------------------------------------------------------------------
# Opcional: estado das políticas no Azure (precisa do Azure CLI logado)
# ---------------------------------------------------------------------------
$politicas = @()
if (Get-Command az -ErrorAction SilentlyContinue) {
    try {
        $ErrorActionPreference = 'Continue'   # avisos do az no stderr não devem interromper
        Write-Host 'Consultando políticas no Azure (az)...' -ForegroundColor Cyan
        az account set --subscription $SubscriptionId 2>$null
        $clsId = az resource list -g $ResourceGroup --resource-type 'Microsoft.AzureStackHCI/clusters' --query '[0].id' -o tsv 2>$null
        if ($clsId) {
            $politicas = az policy state list --resource $clsId `
                --query "[].{Politica:policyDefinitionReferenceId, Estado:complianceState, Atribuicao:policyAssignmentName, AvaliadoEm:timestamp}" `
                -o json 2>$null | ConvertFrom-Json
        }
    } catch {
        Write-Host "  Não foi possível consultar o Azure: $($_.Exception.Message)" -ForegroundColor Yellow
    }
} else {
    Write-Host 'Azure CLI não encontrado: a seção de políticas do Azure será omitida.' -ForegroundColor Yellow
}

# ---------------------------------------------------------------------------
# Relatório
# ---------------------------------------------------------------------------
$stamp    = Get-Date -Format 'yyyyMMdd_HHmm'
$csvPath  = Join-Path $OutputFolder "RelatorioSeguranca_${ClusterName}_$stamp.csv"
$htmlPath = Join-Path $OutputFolder "RelatorioSeguranca_${ClusterName}_$stamp.html"

$dados | Export-Csv -Path $csvPath -NoTypeInformation -Encoding UTF8

$resumo = $dados | Group-Object No | ForEach-Object {
    [pscustomobject]@{
        'Nó'    = $_.Name
        'OK'    = @($_.Group | Where-Object Status -eq 'OK').Count
        'FALHA' = @($_.Group | Where-Object Status -eq 'FALHA').Count
        'INFO'  = @($_.Group | Where-Object Status -eq 'INFO').Count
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
 .ok    { background: #dafbe1; color: #116329; font-weight: 600; }
 .falha { background: #ffebe9; color: #a40e26; font-weight: 600; }
 .info  { background: #ddf4ff; color: #0550ae; font-weight: 600; }
 .nota  { font-size: 12px; color: #57606a; }
</style>
'@

function Format-StatusCells([string]$html) {
    $html = $html -replace '<td>OK</td>', '<td class="ok">OK</td>'
    $html = $html -replace '<td>FALHA</td>', '<td class="falha">FALHA</td>'
    $html = $html -replace '<td>INFO</td>', '<td class="info">INFO</td>'
    $html = $html -replace '<td>Compliant</td>', '<td class="ok">Compliant</td>'
    $html = $html -replace '<td>NonCompliant</td>', '<td class="falha">NonCompliant</td>'
    return $html
}

$partes = @()
$partes += "<h1>Relatório de segurança – $ClusterName</h1>"
$partes += "<div class='meta'>Gerado em $(Get-Date -Format 'dd/MM/yyyy HH:mm') por $env:USERDOMAIN\$env:USERNAME em $env:COMPUTERNAME · Nós: $($Nodes -join ', ')</div>"

$partes += '<h2>Resumo por nó</h2>'
$partes += Format-StatusCells ($resumo | ConvertTo-Html -Fragment | Out-String)

if ($errosConexao.Count -gt 0) {
    $partes += '<h2>Nós sem conexão</h2>'
    $partes += ($errosConexao | ConvertTo-Html -Fragment | Out-String)
}

foreach ($area in 'Secured-core', 'Dados em trânsito', 'Dados em repouso', 'Application Control', 'Baseline') {
    $linhas = $dados | Where-Object Area -eq $area | Sort-Object Item, No
    if ($linhas) {
        $partes += "<h2>$area</h2>"
        $partes += Format-StatusCells ($linhas | Select-Object No, Item, Status, Valor | ConvertTo-Html -Fragment | Out-String)
    }
}

if ($politicas) {
    $partes += '<h2>Políticas do Azure Local no Azure (recurso do cluster)</h2>'
    $partes += Format-StatusCells ($politicas | ConvertTo-Html -Fragment | Out-String)
    $partes += "<p class='nota'>Se os nós estão OK, mas as políticas continuam NonCompliant com avaliação posterior às mudanças, o problema está no reporte/avaliação do lado do Azure.</p>"
}

$partes += "<p class='nota'>Dados em CSV: $csvPath</p>"

ConvertTo-Html -Head $css -Title "Segurança $ClusterName" -Body ($partes -join "`n") |
    Out-File -FilePath $htmlPath -Encoding UTF8

Write-Host ''
Write-Host "Relatório HTML: $htmlPath" -ForegroundColor Green
Write-Host "Dados CSV:      $csvPath" -ForegroundColor Green
$resumo | Format-Table -AutoSize

try { Start-Process $htmlPath } catch { }
