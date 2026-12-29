<#
.SYNOPSIS
    Tests, from each Azure Local node, outbound access to the endpoints in the
    official Microsoft list for East US (AzureStack-Tools/HCI/EastUSendpoints)
    plus the Dell SBE endpoint.

.DESCRIPTION
    Run from a management machine (not on the nodes). The test on each node uses
    only curl.exe and w32tm.exe, so it works under WDAC / Constrained Language Mode.

    Result per endpoint:
      OK    - any HTTP answer (200, 302, 400, 401, 403, 404... all mean "reachable")
      FAIL  - no HTTP answer. The Error column says why:
                "Could not resolve host"  -> DNS
                "Timed out" / "Failed to connect" -> blocked by firewall
                "SSL" / "schannel"        -> HTTPS inspection or TLS problem

    Wildcard entries (*.servicebus.windows.net, *.waconazure.com, ...) cannot be
    tested with one fixed name and are listed at the end for the firewall team to
    confirm. *.blob.core.windows.net and *.do.dsp.mp.microsoft.com are tested with a
    representative host.

.EXAMPLE
    .\Test-AzureLocalEndpoints.ps1 -Nodes ASCENTY-AZ-01,ASCENTY-AZ-02

.EXAMPLE
    .\Test-AzureLocalEndpoints.ps1 -Nodes ASCENTY-AZ-01,ASCENTY-AZ-02 -KeyVaultName kv-ascenty-01
#>
param(
    [Parameter(Mandatory = $true)]
    [string[]]$Nodes,

    [string]$KeyVaultName,

    [string]$OutputFolder = (Get-Location).Path
)

# Id | test type | target
$endpoints = @(
    '1|https|mcr.microsoft.com'
    '2|https|westus.data.mcr.microsoft.com'
    '3|https|northeurope.data.mcr.microsoft.com'
    '4|https|westeurope.data.mcr.microsoft.com'
    '5|https|azurearcfork8s.azurecr.io'
    '6|https|linuxgeneva-microsoft.azurecr.io'
    '7|https|azurearcfork8sdev.azurecr.io'
    '8|https|hybridaks.azurecr.io'
    '9|https|aszk8snetworking.azurecr.io'
    '10-11|https|geo.prod.do.dsp.mp.microsoft.com'
    '12|https|eastus.dp.kubernetesconfiguration.azure.com'
    '13|https|sts.windows.net'
    '14|https|ecpacr.azurecr.io'
    '16|https|msk8s.api.cdp.microsoft.com'
    '17|https|msk8s.sb.tlu.dl.delivery.mp.microsoft.com'
    '18|ntp|time.windows.com'
    '19|https|k8connecthelm.azureedge.net'
    '20|https|kvamanagementoperator.azurecr.io'
    '21|https|packages.microsoft.com'
    '22|https|k8sconnectcsp.azureedge.net'
    '24|https|prod5.prod.hot.ingestion.msftcloudes.com'
    '25|https|eastus.dp.prod.appliances.azure.com'
    '26|https|download.microsoft.com'
    '27|https|pas.windows.net'
    '28|https|guestnotificationservice.azure.com'
    '29|https|gbl.his.arc.azure.com'
    '30|https|eus.his.arc.azure.com'
    '31|https|eastus-gas.guestconfiguration.azure.com'
    '32|https|agentserviceapi.guestconfiguration.azure.com'
    '37|https|login.microsoftonline.com'
    '38|https|graph.windows.net'
    '39|https|graph.microsoft.com'
    '40|https|login.windows.net'
    '41|https|eastus.login.microsoft.com'
    '42|http|crl3.digicert.com'
    '43|http|crl4.digicert.com'
    '44|https|www.powershellgallery.com'
    '45|https|portal.azure.com'
    '46|https|azurecliprod.blob.core.windows.net'
    '47|https|hciarcvmscontainerregistry.azurecr.io'
    '48|https|azurestackreleases.download.prss.microsoft.com'
    '50|https|settings-win.data.microsoft.com'
    '51|https|dp.stackhci.azure.com'
    '52|https|licensing.platform.edge.azure.com'
    '53|https|billing.platform.edge.azure.com'
    '54|https|azurestackhci.azurefd.net'
    '55|https|management.azure.com'
    '56|https|global.prod.microsoftmetrics.com'
    '57|https|prod5.prod.microsoftmetrics.com'
    '58|https|dc.services.visualstudio.com'
    '59|https|qos.prod.warm.ingest.monitor.core.windows.net'
    '60|https|eastus-shared.prod.warm.ingest.monitor.core.windows.net'
    '61|https|westus-shared.prod.warm.ingest.monitor.core.windows.net'
    '62|https|gcs.prod.monitoring.core.windows.net'
    '63|https|adhs.events.data.microsoft.com'
    '64|https|v20.events.data.microsoft.com'
    '65|https|aka.ms'
    '66|http|crl.microsoft.com/pkiinfra/'
    '67|http|www.microsoft.com/pkiops/'
    '68|http|ctldl.windowsupdate.com'
    '69|https|go.microsoft.com'
    '71|https|login.microsoft.com'
    '73|https|eastus.obo.arc.azure.com:8084'
    '74|http|oneocsp.microsoft.com'
    '75|http|ts-crl.ws.symantec.com'
    '76|http|ts-ocsp.ws.symantec.com'
    '77|http|s.symcd.com'
    '78|http|ocsp.digicert.com'
    '79|http|ocsp.globalsign.com'
    '80|http|ocsp2.globalsign.com'
    '81|https|hciarcvmsstorage.z13.web.core.windows.net'
    '82|http|www.msftconnecttest.com/connecttest.txt'
    '83|https|edgesupprd.trafficmanager.net'
    '84|https|azurewatsonanalysis-prod.core.windows.net'
    '85|https|arcplatformcliextprod.z13.web.core.windows.net'
    'D1|https|downloads.dell.com/folderdatastore/apex-cp-azure/prod01/SBE_Discovery_Dell.xml'
)
if ($KeyVaultName) { $endpoints += "49|https|$KeyVaultName.vault.azure.net" }

$wildcards = @(
    '23  *.prod.hot.ingest.monitor.core.windows.net'
    '34  *.servicebus.windows.net (covers 33 azgn*.servicebus.windows.net)'
    '35  *.waconazure.com'
    '72  *.blob.storage.azure.net'
)

Write-Host "Testing $($endpoints.Count) endpoints from: $($Nodes -join ', ') (about 1-3 min)..." -ForegroundColor Cyan

$results = Invoke-Command -ComputerName $Nodes -ArgumentList (, $endpoints) -ScriptBlock {
    param($list)
    foreach ($line in $list) {
        $f      = $line -split '\|'
        $id     = $f[0]
        $type   = $f[1]
        $target = $f[2]
        $code   = ''
        $secs   = ''
        $err    = ''

        if ($type -eq 'ntp') {
            $out = (w32tm /stripchart /computer:$target /dataonly /samples:1 2>&1) -join ' '
            if ($out -match 'error') { $status = 'FAIL'; $err = $out } else { $status = 'OK'; $code = 'NTP' }
        }
        else {
            $url = "${type}://$target"
            $out = curl.exe -s -o NUL --connect-timeout 8 -m 15 -w '%{http_code};%{time_total};%{errormsg}' $url 2>&1
            $p    = "$out" -split ';', 3
            $code = $p[0]
            $secs = $p[1]
            if ($p.Count -gt 2) { $err = $p[2] }
            if ($code -ne '000' -and $code -ne '') { $status = 'OK'; $err = '' } else { $status = 'FAIL' }
        }

        [pscustomobject]@{
            Node     = $env:COMPUTERNAME
            Id       = $id
            Endpoint = $target
            Status   = $status
            Http     = $code
            Seconds  = $secs
            Error    = $err
        }
    }
}

$results = $results | Select-Object Node, Id, Endpoint, Status, Http, Seconds, Error

foreach ($n in ($results | Select-Object -ExpandProperty Node -Unique)) {
    $r    = $results | Where-Object Node -eq $n
    $fail = $r | Where-Object Status -eq 'FAIL'
    Write-Host ''
    Write-Host "===== $n : $(($r | Where-Object Status -eq 'OK').Count) OK, $($fail.Count) FAIL =====" -ForegroundColor $(if ($fail) { 'Yellow' } else { 'Green' })
    if ($fail) { $fail | Format-Table Id, Endpoint, Http, Error -AutoSize -Wrap | Out-String -Width 220 | Write-Host }
}

$csv = Join-Path $OutputFolder ("AzureLocal-Endpoints-{0:yyyyMMdd-HHmm}.csv" -f (Get-Date))
$results | Export-Csv -Path $csv -NoTypeInformation -Encoding UTF8
Write-Host ''
Write-Host "Full result: $csv" -ForegroundColor Cyan

Write-Host ''
Write-Host 'Wildcard rules (not testable with a fixed name - confirm with the firewall team):' -ForegroundColor Cyan
$wildcards | ForEach-Object { Write-Host "  $_" }
if (-not $KeyVaultName) { Write-Host '  49  <key-vault-name>.vault.azure.net  (run again with -KeyVaultName to test it)' }
