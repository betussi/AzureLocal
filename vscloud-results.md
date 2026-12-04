# 1. A build mudou com a atualização?
Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' | Select CurrentBuild, UBR

# 2. O nó já está registrado no Arc?
& "C:\Program Files\AzureConnectedMachineAgent\azcmagent.exe" show | Select-String 'Agent Status|Agent Version|Resource Name'

New-NetIPAddress -InterfaceAlias 'SLOT 2 Port 1' -IPAddress 10.99.0.11 -PrefixLength 24
New-NetIPAddress -InterfaceAlias 'SLOT 2 Port 2' -IPAddress 10.99.0.12 -PrefixLength 24

New-NetIPAddress -InterfaceAlias 'SLOT 2 Port 1' -IPAddress 10.99.0.21 -PrefixLength 24
New-NetIPAddress -InterfaceAlias 'SLOT 2 Port 2' -IPAddress 10.99.0.22 -PrefixLength 24

foreach ($src in '10.99.0.11','10.99.0.12') {
  foreach ($dst in '10.99.0.21','10.99.0.22') {
    $ok = (ping -n 2 -w 1000 -S $src $dst | Select-String 'TTL=') -ne $null
    "{0} -> {1} : {2}" -f $src, $dst, $(if ($ok) {'OK'} else {'FALHA'})
  }
}
Get-NetNeighbor -IPAddress 10.99.0.21, 10.99.0.22 -ErrorAction SilentlyContinue | Select IPAddress, LinkLayerAddress, State, InterfaceAlias


Get-NetAdapterAdvancedProperty -Name 'SLOT 2*' -RegistryKeyword VlanID -ErrorAction SilentlyContinue | Select Name, DisplayValue
Get-NetIPAddress -InterfaceAlias 'SLOT 2*' -AddressFamily IPv4 | Select InterfaceAlias, IPAddress, PrefixLength
Get-NetAdapter -Name 'SLOT 2*' | Select Name, Status, LinkSpeed, MacAddress, MediaType
Get-VMSwitch -ErrorAction SilentlyContinue | Select Name, SwitchType


Set-NetAdapterAdvancedProperty -Name 'SLOT 2 Port 1','SLOT 2 Port 2' -RegistryKeyword VlanID -RegistryValue 0
Start-Sleep -Seconds 10
Get-NetAdapter -Name 'SLOT 2*' | Select Name, Status

Rename-NetAdapter -Name 'SLOT 2 Port 1' -NewName 'TMP'
Rename-NetAdapter -Name 'SLOT 2 Port 2' -NewName 'SLOT 2 Port 1'
Rename-NetAdapter -Name 'TMP' -NewName 'SLOT 2 Port 2'
Get-NetAdapter -Name 'SLOT 2*' | Sort Name | Select Name, MacAddress, Status

Get-NetIPAddress -IPAddress 10.99.* -ErrorAction SilentlyContinue | Remove-NetIPAddress -Confirm:$false
Get-NetAdapterAdvancedProperty -Name 'SLOT 2*' -RegistryKeyword VlanID | Select Name, DisplayValue


# Zera a VLAN nas portas de storage
Set-NetAdapterAdvancedProperty -Name 'SLOT 2 Port 1','SLOT 2 Port 2' -RegistryKeyword VlanID -RegistryValue 0

# Remove qualquer IP que não seja o automático (169.254.x.x)
Get-NetIPAddress -InterfaceAlias 'SLOT 2*' -AddressFamily IPv4 -ErrorAction SilentlyContinue |
  Where-Object IPAddress -notlike '169.254.*' | Remove-NetIPAddress -Confirm:$false

Start-Sleep -Seconds 10

# Conferência
Get-NetAdapterAdvancedProperty -Name 'SLOT 2*' -RegistryKeyword VlanID | Select Name, DisplayValue
Get-NetIPAddress -InterfaceAlias 'SLOT 2*' -AddressFamily IPv4 | Select InterfaceAlias, IPAddress
Get-NetAdapter -Name 'SLOT 2*' | Sort Name | Select Name, MacAddress, Status

Get-NetAdapter | Where-Object InterfaceDescription -like '*Remote NDIS*' | ForEach-Object {
  Get-NetIPAddress -InterfaceIndex $_.ifIndex -AddressFamily IPv4 | Select InterfaceAlias, IPAddress }
  
