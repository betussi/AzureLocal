# Azure Local – Guia de pré-implantação e troubleshooting (cluster de 2 nós)

Guia prático para preparar e implantar um Azure Local de 2 nós pelo portal do Azure, baseado em uma implantação real com os problemas encontrados e as correções aplicadas.

**Ambiente de referência**

| Item | Valor |
|---|---|
| Hardware | Dell AX-650 (15G) |
| SO | Azure Stack HCI 24H2 (Dell Golden Image, build base 26100.33650) |
| SBE | Dell AX-15G 5.0.2609.1511 |
| Solução implantada | 12.2610.1004.57 (OS 26100.33822 após o bootstrap) |
| Identidade | Active Directory |
| Rede | Compute + Management em 2× Broadcom 25 Gb (OCP) · Storage **switchless** em 2× Mellanox ConnectX-5 25 Gb (RDMA) |

---

## Sumário

1. [Regras de ouro](#regras-de-ouro)
2. [Preparação do SO](#1-preparação-do-so-todos-os-nós)
3. [iDRAC: OS to iDRAC Pass-through](#2-idrac-os-to-idrac-pass-through)
4. [Conferir se os nós estão iguais](#3-conferir-se-os-nós-estão-iguais)
5. [Discos](#4-discos-de-dados)
6. [Cabeamento do storage switchless](#5-validar-o-cabeamento-do-storage-switchless)
7. [Bootstrap / registro no Arc](#6-bootstrap--registro-no-arc)
8. [Validar no Azure antes do portal](#7-validar-no-azure-antes-do-portal)
9. [Deploy pelo portal](#8-deploy-pelo-portal)
10. [Troubleshooting: erros encontrados](#troubleshooting-erros-encontrados-e-correções)
11. [Comandos úteis](#comandos-úteis)

---

## Regras de ouro

1. **Os nós precisam estar idênticos o tempo todo**: build do SO, pacotes, SBE, nomes de adaptadores, discos, extensões e **versão da solução**.
2. **Não mexa na build do SO manualmente.** Nada de Windows Update, instalar KB ou remover LCU. Quem define a build é a versão da solução escolhida no bootstrap.
3. **No bootstrap, escolha a mesma versão de solução em todos os nós**, sempre pelo número da versão e nunca pela posição na lista.
4. **Escolha uma versão de solução compatível com a imagem.** Se a validação de imagem (*Image recipe validation*) falhar, tente outra versão em vez de alterar o SO.
5. **Não instale nada manualmente** (agente do Arc, módulos etc.). O bootstrap cuida disso.
6. **A cada nova tentativa de validação, limpe as portas de storage** (VLAN/IP), porque a validação anterior deixa configuração para trás.

---

## 1. Preparação do SO (todos os nós)

### 1.1 Bloquear o Windows Update

Faça isso logo após instalar o SO, antes de qualquer outra coisa:

```powershell
New-Item -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU' -Force | Out-Null
Set-ItemProperty -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU' -Name NoAutoUpdate -Value 1

# Conferir (deve retornar 1)
Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU' | Select NoAutoUpdate
```

> ⚠️ **Lição aprendida:** o Windows Update automático instalou um LCU em apenas parte do processo, e tentamos "voltar" a build removendo pacotes. Isso causou mais problemas: o pacote da imagem base é **permanente** (`Permanent package cannot be uninstalled`), e a validação de imagem do bootstrap passou a reprovar (`Latest Cumulative Update matches recipe`). A build correta é aplicada pelo próprio bootstrap.

### 1.2 Configurações básicas

- [ ] Nome do servidor, IP de gerenciamento, DNS e RDP configurados
- [ ] Hora e fuso horário corretos
- [ ] DNS resolvendo os endpoints do Azure
- [ ] Nós **fora do domínio** (o assistente de implantação faz o ingresso)
- [ ] Sem vSwitch ou NIC team criados manualmente

---

## 2. iDRAC: OS to iDRAC Pass-through

A SBE da Dell usa a interface USB interna (*Remote NDIS Compatible Device*) para falar com o iDRAC. Sem ela, a validação falha em **SBE AX iDRAC USB NIC Health Check**.

### 2.1 Habilitar (todos os nós)

iDRAC → **iDRAC Settings → Connectivity → OS to iDRAC Pass-through**

- **State:** Enabled
- **Pass-through Mode:** USB NIC

Ou via racadm:

```
racadm set iDRAC.OS-BMC.AdminState Enabled
racadm set iDRAC.OS-BMC.PTMode usb-p2p
```

### 2.2 IP único por nó (evita IP duplicado no Test-Cluster)

Por padrão, todos os nós recebem `169.254.1.2` no Windows, e o Test-Cluster falha com *Found duplicate IP address 169.254.1.2*. Altere o **USB NIC IP Address** do lado do iDRAC em cada nó:

| Nó | IP do iDRAC (USB NIC) | IP que o Windows recebe |
|---|---|---|
| Nó 1 | 169.254.1.1 (padrão) | 169.254.1.2 |
| Nó 2 | 169.254.1.3 | 169.254.1.4 |
| Nó 3 | 169.254.1.5 | 169.254.1.6 |

### 2.3 Conferir no Windows

```powershell
Get-NetAdapter | Where-Object InterfaceDescription -like '*Remote NDIS*' | ForEach-Object {
  Get-NetIPAddress -InterfaceIndex $_.ifIndex -AddressFamily IPv4 | Select InterfaceAlias, IPAddress }
```

> Não desabilite esse adaptador (a SBE precisa dele) e **nunca** o inclua em uma intent de rede.

---

## 3. Conferir se os nós estão iguais

Execute em todos os nós e compare:

```powershell
# Build do SO
Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' | Select CurrentBuild, UBR

# Pacotes cumulativos
Get-WindowsPackage -Online | Where-Object PackageName -like '*RollupFix*' | Select PackageName

# SBE
Get-ChildItem C:\SBE

# Adaptadores
Get-NetAdapter | Sort Name | Select Name, InterfaceDescription, Status, LinkSpeed, MacAddress

# RDMA
Get-NetAdapterRdma | Sort Name | Select Name, Enabled
```

- [ ] `CurrentBuild` e `UBR` idênticos
- [ ] Mesmos pacotes `RollupFix`
- [ ] Mesma SBE em `C:\SBE`
- [ ] Mesmos **nomes** de adaptadores
- [ ] Portas das intents com status **Up** e mesma velocidade

> O sufixo `#2` no *InterfaceDescription* varia entre nós conforme a ordem de enumeração. Isso não é problema, porque o que importa é o **nome** do adaptador e qual porta física ele representa (ver seção 5).

---

## 4. Discos de dados

```powershell
Get-PhysicalDisk | Sort DeviceId |
  Select DeviceId, FriendlyName, BusType, MediaType,
         @{n='SizeGB';e={[math]::Round($_.Size/1GB)}},
         CanPool, CannotPoolReason, HealthStatus |
  Format-Table -AutoSize
```

- [ ] Disco de boot (DELLBOSS) com `CanPool = False`, o que é esperado
- [ ] Todos os discos de dados com `CanPool = True` e `Healthy`
- [ ] Mesma configuração em todos os nós
- [ ] Nenhum disco de dados inicializado, particionado ou em pool

---

## 5. Validar o cabeamento do storage switchless

> ⚠️ **Lição aprendida:** os cabos de storage estavam **cruzados** (Port 1 de um nó ligada na Port 2 do outro). Como a Network ATC usa VLAN 711 na Port 1 e 712 na Port 2, nenhum tráfego passava, e a validação falhou em *Validate that the Storage Adapters on each node can reach their connected adapters on other nodes*.

### 5.1 Teste de matriz (sem acesso físico)

Coloque IPs temporários **na mesma sub-rede e sem VLAN**:

```powershell
# Garantir VLAN zerada (todos os nós)
Set-NetAdapterAdvancedProperty -Name 'SLOT 2 Port 1','SLOT 2 Port 2' -RegistryKeyword VlanID -RegistryValue 0

# Nó 1
New-NetIPAddress -InterfaceAlias 'SLOT 2 Port 1' -IPAddress 10.99.0.11 -PrefixLength 24
New-NetIPAddress -InterfaceAlias 'SLOT 2 Port 2' -IPAddress 10.99.0.12 -PrefixLength 24

# Nó 2
New-NetIPAddress -InterfaceAlias 'SLOT 2 Port 1' -IPAddress 10.99.0.21 -PrefixLength 24
New-NetIPAddress -InterfaceAlias 'SLOT 2 Port 2' -IPAddress 10.99.0.22 -PrefixLength 24
```

No nó 1:

```powershell
foreach ($src in '10.99.0.11','10.99.0.12') {
  foreach ($dst in '10.99.0.21','10.99.0.22') {
    $ok = (ping -n 2 -w 1000 -S $src $dst | Select-String 'TTL=') -ne $null
    "{0} -> {1} : {2}" -f $src, $dst, $(if ($ok) {'OK'} else {'FALHA'})
  }
}
Get-NetNeighbor -IPAddress 10.99.0.21, 10.99.0.22 -ErrorAction SilentlyContinue |
  Select IPAddress, LinkLayerAddress, State, InterfaceAlias
```

| Resultado | Significado |
|---|---|
| `.11→.21` e `.12→.22` OK | Ligação direta, cabos corretos ✅ |
| `.11→.22` e `.12→.21` OK | Ligação direta, **cabos cruzados** |
| Tudo OK | Há um switch no meio (topologia *switched*) |
| Tudo falha | Verifique VLAN residual, IPs e link |

### 5.2 Corrigir cabos cruzados sem acesso físico

Troque os nomes das portas em **um** dos nós:

```powershell
Rename-NetAdapter -Name 'SLOT 2 Port 1' -NewName 'TMP'
Rename-NetAdapter -Name 'SLOT 2 Port 2' -NewName 'SLOT 2 Port 1'
Rename-NetAdapter -Name 'TMP' -NewName 'SLOT 2 Port 2'
Get-NetAdapter -Name 'SLOT 2*' | Sort Name | Select Name, MacAddress, Status
```

Confira pelo **MAC** (os IPs acompanham a placa física, não o nome) e, depois, recarregue a aba Networking do portal.

> 💡 Registre a troca e, quando houver acesso ao datacenter, etiquete ou corrija o cabeamento.

### 5.3 Limpeza (obrigatória)

```powershell
Get-NetIPAddress -IPAddress 10.99.* -ErrorAction SilentlyContinue | Remove-NetIPAddress -Confirm:$false
```

> Desabilitar a porta no Windows (`Disable-NetAdapter`) **não** serve como "teste de cabo": o link físico pode continuar ativo do outro lado.

---

## 6. Bootstrap / registro no Arc

Execute **um nó por vez**:

```powershell
$Tenant       = "<tenant-id>"
$Subscription = "<subscription-id>"
$RG           = "<resource-group>"
$Region       = "<regiao>"   # ex.: eastus

$params = @{
  TenantId       = $Tenant
  SubscriptionID = $Subscription
  ResourceGroup  = $RG
  Region         = $Region
  Cloud          = "AzureCloud"
}

Invoke-AzStackHciArcInitialization @params
```

### 6.1 Escolha da versão da solução ⚠️ ponto crítico

O bootstrap exibe a lista **Available solution updates** e aplica uma *zero day solution update*, que pode atualizar o SO e reiniciar o servidor.

- **Escolha pela versão, não pelo número da opção**, porque a ordem pode mudar.
- **Use a mesma versão em todos os nós.**
- Se a validação de imagem falhar, **tente outra versão**. Não altere o SO.

> **Lição aprendida:** com a Dell Golden Image (build 26100.33650) e a SBE 5.0.2609.1511, as versões **2611** (`12.2611.1004.9` e `.10`) reprovaram em *ImageRecipeValidation*. A versão **`12.2610.1004.57`** passou e levou o SO para **26100.33822** nos dois nós.

### 6.2 Após o reboot

Depois que o servidor reiniciar pela atualização, rode o `Invoke-AzStackHciArcInitialization` de novo, redefinindo as variáveis. Se a lista aparecer novamente, escolha a **mesma** versão. Aguarde `Bootstrap succeeded`.

> `ArcExtensionInstall : NotApplicable` é normal. As extensões AzureEdge são instaladas depois, pelo Azure.

### 6.3 Se a validação de imagem falhar

```powershell
$f = "C:\Windows\System32\Bootstrap\DiagnosticsHistory\<DiagnosticsResult-xxxx>.json"
Select-String -Path $f -Pattern 'Failed|ErrorMessage' -Context 2,2
```

---

## 7. Validar no Azure antes do portal

No Cloud Shell (PowerShell):

```powershell
$rg = "<resource-group>"

# Versão da solução e do SO de cada nó
foreach ($id in (az resource list -g $rg --resource-type "Microsoft.AzureStackHCI/edgeMachines" --query "[].id" -o tsv)) {
  "===== $id ====="
  az resource show --ids $id --api-version 2026-10-01 -o json |
    Select-String -Pattern 'assemblyVersion|osVersion|typeHandlerVersion'
}

# Extensões de cada máquina Arc
foreach ($n in "<NO-01>","<NO-02>") {
  "===== $n ====="
  az connectedmachine extension list -g $rg --machine-name $n `
    --query "[].{name:name, installed:properties.instanceView.typeHandlerVersion, state:properties.provisioningState}" -o table
}
```

- [ ] `assemblyVersion` idêntico em todos os nós (é a "Solution version" que o portal compara)
- [ ] `osVersion` idêntico
- [ ] As 4 extensões (`AzureEdgeLifecycleManager`, `AzureEdgeDeviceManagement`, `AzureEdgeRemoteSupport`, `AzureEdgeTelemetryAndDiagnostics`) em **Succeeded** e na mesma versão

> Se o `az` retornar `NoRegisteredProviderFound` para a versão de API, use `--api-version` com uma das versões listadas na própria mensagem de erro.

---

## 8. Deploy pelo portal

### 8.1 Basics

- Abra uma implantação **nova** (não reaproveite rascunhos).
- Adicione os nós, clique em **Refresh** e depois em **Validate selected machines**.

### 8.2 Networking

| Intent | Adaptadores | Configuração |
|---|---|---|
| Compute_Management | Integrated NIC 1 Port 1-1 / Port 2-1 (Broadcom 25 Gb) | **Customize network settings → RDMA Protocol: Disabled** |
| Storage | SLOT 2 Port 1 / Port 2 (Mellanox ConnectX-5) | VLAN 711 / 712 (padrão), conectividade **switchless** |

> **Lição aprendida:** as Broadcom OCP reportam RDMA *Enabled* no driver, mas *OperationalState = False* (RDMA não habilitado no firmware/BIOS). Compute e gerenciamento não precisam de RDMA, então desabilite na intent. Para evitar o aviso no Test-Cluster, desabilite também no SO:
>
> ```powershell
> Disable-NetAdapterRdma -Name 'Integrated NIC 1*'
> ```

**Sobre as VLANs 711/712:** são os padrões da Network ATC para storage (redes `10.71.1.0/24` e `10.71.2.0/24`). Em storage **switchless**, a tag só precisa bater entre os hosts. Em storage **switched**, as VLANs precisam estar liberadas como *tagged* no switch, com **DCB/PFC** configurado para RDMA (RoCE).

### 8.3 Validação

**Antes de cada nova tentativa**, limpe as portas de storage em todos os nós:

```powershell
Set-NetAdapterAdvancedProperty -Name 'SLOT 2 Port 1','SLOT 2 Port 2' -RegistryKeyword VlanID -RegistryValue 0
Get-NetIPAddress -InterfaceAlias 'SLOT 2*' -AddressFamily IPv4 -ErrorAction SilentlyContinue |
  Where-Object IPAddress -notlike '169.254.*' | Remove-NetIPAddress -Confirm:$false
```

> **Lição aprendida:** o teste de conectividade de storage configura VLAN 711/712 nas placas e não remove. Na próxima validação, o teste *Validate that the Storage Adapters are ready for deployment* reprova com *Adapter has the following VLANID configured*.

---

## Troubleshooting: erros encontrados e correções

| # | Erro | Causa | Correção |
|---|---|---|---|
| 1 | `Solution version is not same across all machines or is null` | Nós registrados com **versões de solução diferentes** no bootstrap (2610 × 2611), com extensões `AzureEdgeLifecycleManager` e `AzureEdgeDeviceManagement` divergentes | Reinstalar os nós e rodar o bootstrap escolhendo **a mesma versão** em todos ([seção 6](#6-bootstrap--registro-no-arc)) |
| 2 | `Image recipe validation tests failed` (`Latest Cumulative Update matches recipe`) | Versão de solução incompatível com a build da imagem, ou build alterada manualmente | Escolher outra versão de solução no bootstrap. Não mexer no SO |
| 3 | `EC test Physical Disk failed` | Discos de dados com resíduos (partições/pool) | Reinstalar ou limpar os discos de dados (`CanPool = True`) |
| 4 | `SBE AX iDRAC USB NIC Health Check` | OS to iDRAC Pass-through desabilitado | Habilitar no iDRAC (modo USB NIC) ([seção 2](#2-idrac-os-to-idrac-pass-through)) |
| 5 | `Test NetAdapter RDMA requirement` (Compute_Management) | Broadcom com RDMA no driver, mas não operacional no firmware | RDMA Protocol = **Disabled** na intent Compute_Management |
| 6 | `Storage Adapters ... can reach their connected adapters` | **Cabos de storage cruzados** | Matriz de ping + trocar nomes das portas em um nó ([seção 5](#5-validar-o-cabeamento-do-storage-switchless)) |
| 7 | `Storage Adapters are ready for deployment` (`VLANID configured`) | VLAN residual da validação anterior | Zerar `VlanID` e remover IPs antes de cada validação |
| 8 | Test-Cluster: `Found duplicate IP address 169.254.1.2` | iDRAC USB NIC com o mesmo IP em todos os nós | Alterar o USB NIC IP do iDRAC em cada nó (`.1`, `.3`, `.5`...) |

### O que **não** funcionou (e por quê)

| Tentativa | Resultado |
|---|---|
| Atualizar o agente do Arc (`azcmagent upgrade` / MSI) | Bloqueado em SO Azure Stack HCI. A versão do agente não era a causa |
| `az connectedmachine upgrade-extension` | Atualizou só o registro no Azure. Os binários em `C:\Packages\Plugins` continuaram na versão antiga |
| Remover LCUs para alinhar a build | Pacote base é permanente, e a validação de imagem passou a reprovar |
| Reiniciar serviços ou servidores para "atualizar" o `edgeMachines` | O recurso reflete o que está realmente instalado no nó |
| `Disable-NetAdapter` como teste de cabo | O link físico pode continuar ativo no outro nó |

---

## Comandos úteis

```powershell
# Versão real das extensões instaladas no nó
Get-ChildItem C:\Packages\Plugins | Where-Object Name -match 'Lcm|DeviceManagement|Edge' |
  ForEach-Object { $_.Name; Get-ChildItem $_.FullName -Directory | Select -Expand Name }

# Estado do agente do Arc
& "C:\Program Files\AzureConnectedMachineAgent\azcmagent.exe" show

# Atualizações instaladas
Get-HotFix | Sort-Object InstalledOn -Descending | Select HotFixID, InstalledOn, InstalledBy

# Log do gerenciador de extensões
Get-Content C:\ProgramData\GuestConfig\ext_mgr_logs\gc_ext.log -Tail 100

# VLAN e IPs das portas de storage
Get-NetAdapterAdvancedProperty -Name 'SLOT 2*' -RegistryKeyword VlanID | Select Name, DisplayValue
Get-NetIPAddress -InterfaceAlias 'SLOT 2*' -AddressFamily IPv4 | Select InterfaceAlias, IPAddress
```

```powershell
# Cloud Shell: localizar o resource group de uma máquina
az resource list --name <NO-01> --query "[].{type:type, rg:resourceGroup}" -o table
```

---

*Guia elaborado a partir de uma implantação real. Versões, nomes de adaptadores e comportamentos podem variar conforme hardware, imagem e release do Azure Local. Sempre consulte a documentação da Microsoft e a Support Matrix da Dell para a sua versão.*
