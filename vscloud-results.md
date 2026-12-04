# 1. A build mudou com a atualização?
Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' | Select CurrentBuild, UBR

# 2. O nó já está registrado no Arc?
& "C:\Program Files\AzureConnectedMachineAgent\azcmagent.exe" show | Select-String 'Agent Status|Agent Version|Resource Name'
