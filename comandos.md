$pool  = Get-StoragePool -IsPrimordial $false
$disco = (Get-PhysicalDisk -StoragePool $pool | Sort Size -Desc | Select -First 1).Size
$reserva = $disco * 2                          # reserva de 1 disco por nó para reparo
$livre   = $pool.Size - $pool.AllocatedSize - $reserva
$util    = $livre / 2                          # two-way mirror = 2 cópias

"Pool: {0} | Total: {1:N2} TB | Já alocado: {2:N2} TB" -f $pool.FriendlyName, ($pool.Size/1TB), ($pool.AllocatedSize/1TB)
"Capacidade útil em mirror (após reserva): {0:N2} TB" -f ($util/1TB)
"Sugestão por volume (2 volumes): {0:N0} GB" -f [math]::Floor(($util/2)/1GB)

$tam = [math]::Floor(($util/2)/1GB) * 1GB

New-Volume -FriendlyName "CSV01" -StoragePoolFriendlyName $pool.FriendlyName -FileSystem CSVFS_ReFS -Size $tam -ProvisioningType Thin
New-Volume -FriendlyName "CSV02" -StoragePoolFriendlyName $pool.FriendlyName -FileSystem CSVFS_ReFS -Size $tam -ProvisioningType Thin

Get-ClusterSharedVolume | Select Name, OwnerNode, State, @{n='Path';e={$_.SharedVolumeInfo.FriendlyVolumeName}}





$rg = "RG-ASCENTY-AZ"
$customLoc = az customlocation list -g $rg --query "[0].id" -o tsv

az stack-hci-vm storagepath create --resource-group $rg --custom-location $customLoc --name "sp-vms01" --path "C:\ClusterStorage\CSV01"
az stack-hci-vm storagepath create --resource-group $rg --custom-location $customLoc --name "sp-vms02" --path "C:\ClusterStorage\CSV02"

# Secured-core
'VBS','HVCI','DRTM','CredentialGuard' | ForEach-Object { "{0}: {1}" -f $_, (Get-AzsSecurity -FeatureName $_) }
Confirm-SecureBootUEFI
Get-Tpm | Select TpmPresent, TpmReady
(Get-CimInstance -Namespace root\Microsoft\Windows\DeviceGuard -ClassName Win32_DeviceGuard).AvailableSecurityProperties   # contém 5 = Boot DMA

# Dados em trânsito
"SMBSigning: {0}" -f (Get-AzsSecurity -FeatureName SMBSigning)
"SMBClusterEncryption: {0}" -f (Get-AzsSecurity -FeatureName SMBClusterEncryption)

# Dados em repouso (BitLocker nos volumes)
Get-BitLockerVolume | Select MountPoint, VolumeStatus, ProtectionStatus, EncryptionPercentage

# Application Control
Get-AsWdacPolicyMode

Get-AzsSecurity -FeatureName VBS

Get-AzsSecurity -FeatureName HVCI

Get-AzsSecurity -FeatureName DRTM

Confirm-SecureBootUEFI

Get-Tpm | Select TpmPresent, TpmReady

(Get-CimInstance -Namespace root\Microsoft\Windows\DeviceGuard -ClassName Win32_DeviceGuard).AvailableSecurityProperties

Get-ASAppControlPolicyMode

Get-ClusterSharedVolume | Select Name, OwnerNode, @{n='Path';e={$_.SharedVolumeInfo.FriendlyVolumeName}}

Get-ASBitLocker -VolumeType ClusterSharedVolume -Local

Enable-ASBitLocker -VolumeType ClusterSharedVolume -Local -MountPoint "C:\ClusterStorage\CSV01"

Get-VM -ComputerName ASCENTY-AZ-01, ASCENTY-AZ-02 | Where-Object Path -like 'C:\ClusterStorage\CSV01*' | Select Name, ComputerName, State

Get-ASLocalAppControlPolicyInfo

Enable-AzsSecurity -FeatureName SMBClusterEncryption -Cluster

# Estado do volume
Get-ClusterSharedVolume -Name "Cluster Virtual Disk (CSV01)" | Select Name, State, OwnerNode

# Andamento da criptografia
Get-BitLockerVolume -MountPoint "C:\ClusterStorage\CSV01" | Select VolumeStatus, EncryptionPercentage, ProtectionStatus

# Estado das VMs
Get-VM -ComputerName ASCENTY-AZ-01, ASCENTY-AZ-02 | Select Name, ComputerName, State, Status
