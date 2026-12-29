<#
.SYNOPSIS
    Tests the Azure Arc IMDS endpoint (localhost:40342) on Azure Local nodes and
    shows the current state of the Device Management extension.

.DESCRIPTION
    Run from a management machine (not on the nodes). Uses Invoke-Command and only
    built-in cmdlets / curl.exe on the nodes, so it works under WDAC / Constrained
    Language Mode.

    Expected healthy result: ImdsHttpCode = 401 in under 2 seconds
    (Arc IMDS answers the first request with a 401 challenge).

.EXAMPLE
    .\Test-AzureLocalImds.ps1 -Nodes ASCENTY-AZ-01,ASCENTY-AZ-02
#>
param(
    [Parameter(Mandatory = $true)]
    [string[]]$Nodes
)

$results = Invoke-Command -ComputerName $Nodes -ScriptBlock {
    $uri = 'http://localhost:40342/metadata/identity/oauth2/token?api-version=2020-06-01&resource=https%3A%2F%2Fmanagement.azure.com%2F'

    # IMDS test with curl.exe (independent of .NET proxy settings)
    $curlOut = curl.exe -s -o NUL -m 30 -w '%{http_code};%{time_total}' -H 'Metadata: true' $uri 2>&1
    $parts   = "$curlOut" -split ';'

    # Full token test: the 401 challenge is answered locally, but the token itself
    # requires himds to reach Azure. A timeout here points to blocked outbound traffic.
    $tokenCode = 'n/a'
    $tokenSec  = 'n/a'
    $hdrs      = curl.exe -s -D - -o NUL -m 30 -H 'Metadata: true' $uri 2>&1
    $realm     = $hdrs | Where-Object { "$_" -match '^www-authenticate' } | Select-Object -First 1
    if ($realm) {
        $keyPath = ("$realm" -replace '(?i)^.*realm=', '').Trim()
        if (Test-Path $keyPath) {
            $key   = (Get-Content $keyPath -Raw).Trim()
            $tOut  = curl.exe -s -o NUL -m 60 -w '%{http_code};%{time_total}' -H 'Metadata: true' -H "Authorization: Basic $key" $uri 2>&1
            $tp    = "$tOut" -split ';'
            $tokenCode = $tp[0]
            $tokenSec  = $tp[1]
        } else {
            $tokenCode = 'challenge key file not found'
        }
    }

    # Outbound HTTPS to Azure endpoints (any HTTP code = reachable, 000 = blocked)
    $endpoints = 'login.microsoftonline.com', 'management.azure.com', 'gbl.his.arc.azure.com',
                 'eus.his.arc.azure.com', 'agentserviceapi.guestconfiguration.azure.com'
    $net = foreach ($e in $endpoints) {
        $r = curl.exe -s -o NUL -m 15 -w '%{http_code};%{time_total}' "https://$e/" 2>&1
        $p = "$r" -split ';'
        "$e = HTTP $($p[0]) ($($p[1]) s)"
    }

    # Latest status file of the Device Management extension (any installed version)
    $pluginRoot = 'C:\Packages\Plugins\Microsoft.Edge.DeviceManagementExtension'
    $statusFile = Get-ChildItem $pluginRoot -Recurse -Filter '*.status' -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime | Select-Object -Last 1

    $extStatus = $null
    $extMsg    = $null
    if ($statusFile) {
        $json      = Get-Content $statusFile.FullName -Raw | ConvertFrom-Json
        $extStatus = $json.status.status
        $msg       = "$($json.status.formattedMessage.message)"
        if ($msg.Length -gt 120) { $msg = $msg.Substring(0, 120) + '...' }
        $extMsg    = $msg
    }

    $svc = Get-Service DeviceManagementService -ErrorAction SilentlyContinue

    [pscustomobject]@{
        Node          = $env:COMPUTERNAME
        ImdsHttpCode  = $parts[0]
        ImdsSeconds   = $parts[1]
        TokenHttpCode = $tokenCode
        TokenSeconds  = $tokenSec
        Outbound      = ($net -join "`n")
        DmService    = if ($svc) { "$($svc.Status)" } else { 'NotFound' }
        StatusFile    = if ($statusFile) { $statusFile.FullName.Replace($pluginRoot + '\', '') } else { 'NotFound' }
        StatusWritten = if ($statusFile) { $statusFile.LastWriteTime } else { $null }
        ExtStatus     = $extStatus
        ExtMessage    = $extMsg
    }
}

$results |
    Select-Object Node, ImdsHttpCode, ImdsSeconds, TokenHttpCode, TokenSeconds, Outbound, DmService, StatusFile, StatusWritten, ExtStatus, ExtMessage |
    Format-List

Write-Host ''
Write-Host 'Reading the result:' -ForegroundColor Cyan
Write-Host '  ImdsHttpCode 401, under 2 s  -> IMDS is healthy'
Write-Host '  ImdsHttpCode 000 or > 20 s   -> IMDS not answering (himds problem)'
Write-Host '  TokenHttpCode 200            -> himds gets tokens from Azure (outbound OK)'
Write-Host '  TokenHttpCode 000 / timeout  -> himds cannot reach Azure (outbound blocked?)'
Write-Host '  Outbound HTTP 000            -> endpoint blocked by firewall/DNS'
Write-Host '  ExtStatus success            -> extension recovered; Azure status should follow'
