#### ASCENTY-AZ-01

PS C:\Users\Administrator> # Build do SO
PS C:\Users\Administrator> Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' | Select CurrentBuild, UBR

CurrentBuild   UBR
------------   ---
26100        33650


PS C:\Users\Administrator>
PS C:\Users\Administrator> # Pacotes cumulativos instalados
PS C:\Users\Administrator> Get-WindowsPackage -Online | Where-Object PackageName -like '*RollupFix*' | Select PackageName

PackageName
-----------
Package_for_RollupFix~31bf3856ad364e35~amd64~~26100.1742.1.10
Package_for_RollupFix~31bf3856ad364e35~amd64~~26100.33650.1.28


PS C:\Users\Administrator>
PS C:\Users\Administrator> # Pacote SBE do fabricante
PS C:\Users\Administrator> Get-ChildItem C:\SBE


    Directory: C:\SBE


Mode                 LastWriteTime         Length Name
----                 -------------         ------ ----
-a----        03/12/2026     22:34           6591 hwPluginCopyLog-20261203-173421Z.txt
-a----        03/12/2026     22:37           6591 hwPluginCopyLog-20261203-173739Z.txt
-a----        03/12/2026     22:33           1681 oemMetadata.xml
-a----        20/10/2026     18:31          72806 SBE_Dell_AX-15G_5.0.2609.1511.xml
-a----        19/10/2026     13:49     1205192605 SBE_Dell_AX-15G_5.0.2609.1511.zip
-a----        21/10/2026     21:35         144417 SBE_Discovery_Dell.xml


PS C:\Users\Administrator>
PS C:\Users\Administrator> # Adaptadores de rede
PS C:\Users\Administrator> Get-NetAdapter | Sort Name | Select Name, InterfaceDescription, Status, LinkSpeed

Name                      InterfaceDescription                                                                  Status
----                      --------------------                                                                  ------
Embedded NIC 1            Broadcom NetXtreme Gigabit Ethernet #2                                                Disc...
Embedded NIC 2            Broadcom NetXtreme Gigabit Ethernet                                                   Disc...
Integrated NIC 1 Port 1-1 Broadcom NetXtreme E-Series Advanced Dual-port 25Gb SFP28 Ethernet OCP 3.0 Adapter    Up
Integrated NIC 1 Port 2-1 Broadcom NetXtreme E-Series Advanced Dual-port 25Gb SFP28 Ethernet OCP 3.0 Adapter #2 Up
SLOT 2 Port 1             Mellanox ConnectX-5 Adapter                                                           Up
SLOT 2 Port 2             Mellanox ConnectX-5 Adapter #2                                                        Up




#### ASCENTY-AZ-02

PS C:\Users\Administrator> # Build do SO
PS C:\Users\Administrator> Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' | Select CurrentBuild, UBR

CurrentBuild   UBR
------------   ---
26100        33650


PS C:\Users\Administrator>
PS C:\Users\Administrator> # Pacotes cumulativos instalados
PS C:\Users\Administrator> Get-WindowsPackage -Online | Where-Object PackageName -like '*RollupFix*' | Select PackageName

PackageName
-----------
Package_for_RollupFix~31bf3856ad364e35~amd64~~26100.1742.1.10
Package_for_RollupFix~31bf3856ad364e35~amd64~~26100.33650.1.28


PS C:\Users\Administrator>
PS C:\Users\Administrator> # Pacote SBE do fabricante
PS C:\Users\Administrator> Get-ChildItem C:\SBE


    Directory: C:\SBE


Mode                 LastWriteTime         Length Name
----                 -------------         ------ ----
-a----        03/12/2026     23:56           6591 hwPluginCopyLog-20261203-185640Z.txt
-a----        03/12/2026     23:55           1681 oemMetadata.xml
-a----        20/10/2026     18:31          72806 SBE_Dell_AX-15G_5.0.2609.1511.xml
-a----        19/10/2026     13:49     1205192605 SBE_Dell_AX-15G_5.0.2609.1511.zip
-a----        21/10/2026     21:35         144417 SBE_Discovery_Dell.xml


PS C:\Users\Administrator>
PS C:\Users\Administrator> # Adaptadores de rede
PS C:\Users\Administrator> Get-NetAdapter | Sort Name | Select Name, InterfaceDescription, Status, LinkSpeed

Name                      InterfaceDescription                                                                  Status
----                      --------------------                                                                  ------
Embedded NIC 1            Broadcom NetXtreme Gigabit Ethernet #2                                                Disc...
Embedded NIC 2            Broadcom NetXtreme Gigabit Ethernet                                                   Disc...
Integrated NIC 1 Port 1-1 Broadcom NetXtreme E-Series Advanced Dual-port 25Gb SFP28 Ethernet OCP 3.0 Adapter    Up
Integrated NIC 1 Port 2-1 Broadcom NetXtreme E-Series Advanced Dual-port 25Gb SFP28 Ethernet OCP 3.0 Adapter #2 Up
SLOT 2 Port 1             Mellanox ConnectX-5 Adapter #2                                                        Up
SLOT 2 Port 2             Mellanox ConnectX-5 Adapter
