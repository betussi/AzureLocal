# Azure Local – Guia completo de implantação (pré-requisitos → deploy pelo portal)

Guia unificado que combina a **documentação oficial da Microsoft** (release 2611, dezembro/2026) com **lições de uma implantação real** de cluster de 2 nós Dell AX-650 com storage switchless.

> 📘 = orientação da documentação oficial · ⚠️ = lição aprendida na prática · 💡 = dica

**Ambiente de referência da implantação real**

| Item | Valor |
|---|---|
| Hardware | Dell AX-650 (15G), 2 nós |
| SO | Azure Stack HCI 24H2 (Dell Golden Image, build base 26100.33650) |
| SBE | Dell AX-15G 5.0.2609.1511 |
| Solução implantada | 12.2610.1004.57 (OS 26100.33822 após o bootstrap) |
| Identidade | Active Directory |
| Rede | Compute + Management: 2× Broadcom 25 Gb (OCP) · Storage switchless: 2× Mellanox ConnectX-5 25 Gb (RDMA) |
| Região | East US |

---

## Sumário

- [Fase 0 – Visão geral do processo](#fase-0--visão-geral-do-processo)
- [Fase 1 – Planejamento e pré-requisitos](#fase-1--planejamento-e-pré-requisitos)
- [Fase 2 – Preparar o Active Directory](#fase-2--preparar-o-active-directory)
- [Fase 3 – Preparar o Azure (permissões e providers)](#fase-3--preparar-o-azure-permissões-e-resource-providers)
- [Fase 4 – Instalar e configurar o SO](#fase-4--instalar-e-configurar-o-so)
- [Fase 5 – Preparação de hardware (Dell)](#fase-5--preparação-de-hardware-dell)
- [Fase 6 – Conferência de simetria entre os nós](#fase-6--conferência-de-simetria-entre-os-nós)
- [Fase 7 – Registrar os nós no Azure Arc (bootstrap)](#fase-7--registrar-os-nós-no-azure-arc-bootstrap)
- [Fase 8 – Validar no Azure antes do portal](#fase-8--validar-no-azure-antes-do-portal)
- [Fase 9 – Deploy pelo portal](#fase-9--deploy-pelo-portal)
- [Fase 10 – Pós-implantação](#fase-10--pós-implantação)
- [Troubleshooting – erros reais e correções](#troubleshooting--erros-reais-e-correções)
- [Comandos úteis](#comandos-úteis)
- [Referências](#referências)

---

## Regras de ouro

1. **Nós idênticos o tempo todo**: modelo, CPU, memória, discos, adaptadores (e seus **nomes**), build do SO, SBE, extensões e **versão da solução**.
2. **Não instale Windows Update antes do deploy.** 📘 A Microsoft orienta explicitamente a não instalar atualizações antes da implantação; elas são aplicadas durante o processo.
3. **Não mexa na build do SO manualmente** (instalar KB, remover LCU). Quem define a build é a versão da solução escolhida no registro no Arc.
4. **Use a mesma versão de solução em todos os nós** – de preferência fixando-a com o parâmetro `TargetSolutionVersion`.
5. **Valide o cabeamento físico do storage** antes de chegar na validação do portal.
6. **Limpe as portas de storage (VLAN/IP) antes de cada nova tentativa de validação.**

---

## Fase 0 – Visão geral do processo

📘 Sequência oficial (escolha um caminho em cada par A/B):

| Etapa | Descrição |
|---|---|
| Planejamento | Escolher a topologia de rede validada e cumprir os pré-requisitos |
| 1 | Preparar o Active Directory (OU + usuário LCM) |
| 2 | Baixar o SO (ou usar a imagem do fabricante) |
| 3A / 3B | Instalar o SO manualmente (ISO) **ou** via *Simplified machine provisioning* (preview) |
| 4 | Configurar permissões na assinatura / resource group |
| 5A / 5B | Registrar os nós no Arc **sem** Arc gateway **ou** **com** Arc gateway |
| 6A / 6B | Implantar pelo **portal** **ou** por **ARM template** |

**Limitações de topologia pelo portal** 📘

| Nº de nós | Storage switchless | Storage com switch |
|---|---|---|
| 1–2 | Portal ou ARM | Portal ou ARM |
| 3–4 | **Somente ARM template** | Portal ou ARM |
| 5–16 | Não suportado | Portal ou ARM |

> 📘 Storage switchless **não permite scale-out**: adicionar um nó exige reimplantar o cluster.

---

## Fase 1 – Planejamento e pré-requisitos

### 1.1 Requisitos de hardware 📘

| Componente | Requisito |
|---|---|
| Nós | Mesmo fabricante e modelo, mesmos processadores, adaptadores e discos. Somente hardware do **Azure Local Catalog** é suportado |
| CPU | 64 bits com SLAT (Intel Nehalem+ ou AMD EPYC+), atributos idênticos entre nós |
| Memória | Mínimo 32 GB com ECC por nó |
| Disco de boot | Mínimo 200 GB (400 GB+ recomendado para > 768 GB de RAM) |
| Discos de dados | Mínimo 2 por nó, ≥ 500 GB cada, idênticos entre nós, ligados diretamente (HBA em pass-through; **sem RAID**) |
| Rede | Pelo menos 2 adaptadores certificados; a intent de storage exige 2 adaptadores dedicados |
| BIOS | Intel VT / AMD-V habilitado |
| Segurança | **TPM 2.0** e **Secure Boot** habilitados |

### 1.2 Requisitos do Azure 📘

- Assinatura de qualquer tipo (EA, CSP, pay-as-you-go etc.).
- Região suportada: East US, South Central US, West Europe, Australia East, Southeast Asia, Central India, Canada Central, Japan East.
- **Key Vault** com acesso de rede pública habilitado (Key Vault com Private Endpoint não é suportado).
- **Storage account** para *cloud witness* (obrigatório em clusters de 2 nós).
- 📘 Depois de implantado, a única forma de trocar a assinatura do cluster é reimplantar.

### 1.3 Checklist de informações 📘

| Item | Requisito |
|---|---|
| Nomes dos nós | Únicos; **sem underscore (`_`)** |
| Senha do administrador local | **Igual em todos os nós**, ≥ 14 caracteres com maiúscula, minúscula, número e caractere especial |
| Domínio AD | FQDN somente com caracteres ASCII |
| OU | Nova OU dedicada; não pode ficar na raiz do domínio nem conter `& " ' < >` |
| Usuário LCM (deploy) | Novo, único por instância, ≠ `admin`, senha ≥ 14 caracteres complexa |
| Sub-rede de gerenciamento | **≥ 6 IPs contíguos livres** (fora dos IPs dos nós) para os serviços de infraestrutura (Arc Resource Bridge) |
| VLANs de storage | 2 IDs (padrão Network ATC: **711** e **712**) |
| DNS | Deve resolver o domínio AD; **não pode** estar em `10.96.0.0/12` nem `10.244.0.0/16`; **não pode ser alterado após o deploy** |
| NTP | Fonte de hora válida |
| Proxy (se houver) | Planejar a lista de bypass **antes** do registro no Arc |

### 1.4 Firewall 📘

- Saída **80/443** para os endpoints do Azure (lista por região no repositório `Azure/AzureStack-Tools` no GitHub) e endpoints adicionais do fabricante (Dell).
- **Sem inspeção HTTPS/SSL** no caminho de rede.
- **Arc Private Link Scopes não são suportados.**
- Entre nós: ICMP, SMB 445 (5445 para iWARP), WinRM 5985, TCP 30301, cluster 3343.
- Para o AD: 53, 88, 135, 389/636, 445, 464, 3268/3269, **9389 (AD Web Services)** e RPC dinâmico.
- NTP: UDP 123.

### 1.5 Environment Checker (opcional, antes do deploy) 📘

Pode ser executado em uma estação de gerenciamento para validar conectividade antes mesmo do hardware chegar:

```powershell
Install-Module PowerShellGet -AllowClobber -Force
# abrir nova sessão como administrador
Set-PSRepository -Name PSGallery -InstallationPolicy Trusted
Install-Module -Name AzStackHci.EnvironmentChecker

Invoke-AzStackHciConnectivityValidation
```

> 📘 Se instalar o módulo **em um nó**, remova-o antes do deploy (o Azure Local já traz o seu próprio). Logs em `$HOME\.AzStackHci\`.

### 1.6 Escolha da topologia de rede

Para 2 nós com storage switchless (topologia usada aqui):

| Rede | Portas por nó | Ligação |
|---|---|---|
| Management + Compute | 2 portas em team | Uma em cada switch ToR |
| Storage | 2 portas RDMA independentes | **Direto nó-a-nó** (Port 1 ↔ Port 1, Port 2 ↔ Port 2) |
| BMC (iDRAC) | 1 porta | Rede OOB |

📘 Padrões da Network ATC para storage: rede 1 = VLAN **711** / `10.71.1.0/24`; rede 2 = VLAN **712** / `10.71.2.0/24`.

> ⚠️ A documentação não fixa o mapeamento porta-a-porta. Na prática, a Network ATC atribui a VLAN 711 à "Port 1" e a 712 à "Port 2" **pelo nome do adaptador** – se os cabos estiverem cruzados, nada funciona (ver [Fase 5.3](#53-validar-o-cabeamento-do-storage-switchless)).

---

## Fase 2 – Preparar o Active Directory

📘 Em uma máquina ingressada no domínio, como administrador:

```powershell
# Remova versões anteriores do módulo, se houver
Install-Module AsHciADArtifactsPreCreationTool -Repository PSGallery -Force

New-HciAdObjectsPreCreation `
  -AzureStackLCMUserCredential (Get-Credential) `
  -AsHciOUName "OU=<NomeDaOU>,DC=<dominio>,DC=<com>"
```

- Informe **só o nome do usuário** (sem `DOMINIO\`).
- A ferramenta cria a OU, **bloqueia a herança de GPO** nela e cria o usuário LCM.

**Requisitos do usuário LCM** 📘

- Permissão de logon interativo e **"Log on as a batch job"** (verifique se a Default Domain Policy não nega).
- Nome de 1 a 20 caracteres (letras, números, hífen, underscore), sem começar com número ou hífen.
- Permissão para criar objetos de computador na OU.

> 📘 GPOs com **Enforced** continuam se aplicando mesmo com herança bloqueada – use filtro WMI para excluir os nós, se necessário.
> 📘 Não mova os objetos de computador para outra OU após o deploy, e não apague a OU (perde as chaves de recuperação do BitLocker).

---

## Fase 3 – Preparar o Azure (permissões e resource providers)

### 3.1 Registrar os resource providers 📘

Requer **Owner** ou **Contributor** na assinatura:

```powershell
$providers = @(
  "Microsoft.HybridCompute","Microsoft.GuestConfiguration","Microsoft.HybridConnectivity",
  "Microsoft.AzureStackHCI","Microsoft.Kubernetes","Microsoft.KubernetesConfiguration",
  "Microsoft.ExtendedLocation","Microsoft.ResourceConnector","Microsoft.HybridContainerService",
  "Microsoft.Attestation","Microsoft.Storage","Microsoft.Insights","Microsoft.KeyVault"
)
$providers | ForEach-Object { Register-AzResourceProvider -ProviderNamespace $_ }
```

> 📘 Sem `Microsoft.Insights`, a validação falha na conta de diagnóstico e na auditoria do Key Vault.

### 3.2 Criar o resource group e atribuir funções 📘

**Para registrar os nós no Arc** (no resource group): **Owner**, ou
- `Azure Connected Machine Onboarding`
- `Azure Connected Machine Resource Administrator`

**Para o usuário que fará o deploy** (no resource group):
- `Azure Stack HCI Administrator`
- `Reader`
- `Key Vault Data Access Administrator`
- `Key Vault Secrets Officer`
- `Key Vault Contributor`
- `Storage Account Contributor`

> 📘 A checklist de pré-requisitos também cita **User Access Administrator** + **Contributor** na assinatura para o usuário de deploy.

### 3.3 Outras verificações 📘

- Anote o **Tenant ID** (Microsoft Entra ID → Properties).
- Confirme que nenhuma **Azure Policy** bloqueia extensões, tipos de recurso ou a região no resource group.

---

## Fase 4 – Instalar e configurar o SO

### 4.1 Instalação 📘

- Use a imagem do fabricante (Dell Golden Image) ou a ISO baixada do portal.
- Opção **Custom: Install the newer version of Azure Stack HCI only (advanced)** – upgrade in-place não é suportado.
- Se o hardware já foi usado, limpe o disco do SO com `diskpart`.
- Defina a senha do Administrator **igual em todos os nós** (≥ 14 caracteres, complexa).

### 4.2 Bloquear o Windows Update (imediatamente)

📘 A Microsoft orienta **não instalar atualizações** pelo SConfig ou Azure Update Manager antes do deploy – isso causa falha na implantação.

```powershell
New-Item -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU' -Force | Out-Null
Set-ItemProperty -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU' -Name NoAutoUpdate -Value 1

Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU' | Select NoAutoUpdate   # deve ser 1
```

> ⚠️ **Lição aprendida:** o Windows Update automático instalou LCUs (`InstalledBy: NT AUTHORITY\SYSTEM`) antes do deploy. Tentar "voltar" removendo pacotes piorou a situação: o pacote da imagem base é **permanente** e a validação de imagem do bootstrap passou a reprovar. Os nós precisaram ser reinstalados.

### 4.3 Configuração pós-instalação (SConfig) 📘

| Item | Orientação |
|---|---|
| Rede de gerenciamento | IP estático (ou DHCP com reserva), VLAN se necessário |
| Gateway e DNS | DNS apontando para o domínio – **não pode mudar após o deploy** |
| Nome do computador | Sem `_` |
| Hora | Configurar NTP (abaixo) |
| RDP | Opcional, facilita a administração |
| Discos que não são do SO | Limpos; remover mídias virtuais usadas na instalação |
| Domínio | **Opcional a partir da 2604** – se ingressar antes, adicione o usuário de deploy ao grupo Administrators local; senão, o deploy faz o ingresso |

```cmd
w32tm /config /manualpeerlist:"<servidor-ntp>,0x8" /syncfromflags:manual /update
w32tm /query /status
```

```powershell
# Somente se ingressar no domínio antes do deploy
Add-LocalGroupMember -Group "Administrators" -Member "<DOMINIO>\<usuario-lcm>"
```

### 4.4 Drivers, firmware e SBE 📘

- Instale os drivers/firmware suportados pelo fabricante e reinicie.
- Copie o pacote **SBE** do fabricante para **`C:\SBE`** em cada nó (as imagens Dell já trazem).
- 📘 A versão da SBE deve ser compatível com o nó e com a versão da solução Azure Local – consulte a **Support Matrix da Dell**.

---

## Fase 5 – Preparação de hardware (Dell)

### 5.1 iDRAC – OS to iDRAC Pass-through

A SBE da Dell usa a interface USB interna (*Remote NDIS Compatible Device*) para falar com o iDRAC.

> ⚠️ Sem isso, a validação falha em **SBE AX iDRAC USB NIC Health Check**.

iDRAC → **iDRAC Settings → Connectivity → OS to iDRAC Pass-through**
- **State:** Enabled
- **Pass-through Mode:** USB NIC

```
racadm set iDRAC.OS-BMC.AdminState Enabled
racadm set iDRAC.OS-BMC.PTMode usb-p2p
```

**IP único por nó** – por padrão todos os nós recebem `169.254.1.2`, e o Test-Cluster falha com *Found duplicate IP address*:

| Nó | USB NIC IP (lado iDRAC) | IP no Windows |
|---|---|---|
| Nó 1 | 169.254.1.1 (padrão) | 169.254.1.2 |
| Nó 2 | **169.254.1.3** | 169.254.1.4 |
| Nó 3 | **169.254.1.5** | 169.254.1.6 |

```powershell
Get-NetAdapter | Where-Object InterfaceDescription -like '*Remote NDIS*' | ForEach-Object {
  Get-NetIPAddress -InterfaceIndex $_.ifIndex -AddressFamily IPv4 | Select InterfaceAlias, IPAddress }
```

> Não desabilite esse adaptador e **nunca** o inclua em uma intent de rede.

### 5.2 RDMA nas portas de Compute/Management

> ⚠️ As Broadcom OCP reportavam RDMA *Enabled* no driver, mas *OperationalState = False* (RDMA não habilitado no firmware). Como compute/management não precisa de RDMA, desabilite no SO (e na intent – ver [Fase 9](#93-networking)):

```powershell
Disable-NetAdapterRdma -Name 'Integrated NIC 1*'
Get-NetAdapterRdma | Sort Name | Select Name, Enabled   # SLOT 2 (storage) deve continuar True
```

### 5.3 Validar o cabeamento do storage switchless

> ⚠️ **Lição aprendida:** os cabos de storage estavam **cruzados** (Port 1 de um nó ligada na Port 2 do outro). Com a VLAN 711 na Port 1 e 712 na Port 2, nenhum pacote passava, e a validação falhou em *Storage Adapters … can reach their connected adapters*.

**Teste de matriz (remoto, sem acesso físico)** – IPs temporários na mesma sub-rede, **sem VLAN**:

```powershell
# Todos os nós: garantir VLAN zerada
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
| `.11→.22` e `.12→.21` OK | **Cabos cruzados** |
| Tudo OK | Há um switch no meio (topologia *switched*) |
| Tudo falha | Verifique VLAN residual, IPs e link |

**Corrigir cabos cruzados sem acesso físico** – trocar os nomes em **um** nó:

```powershell
Rename-NetAdapter -Name 'SLOT 2 Port 1' -NewName 'TMP'
Rename-NetAdapter -Name 'SLOT 2 Port 2' -NewName 'SLOT 2 Port 1'
Rename-NetAdapter -Name 'TMP' -NewName 'SLOT 2 Port 2'
Get-NetAdapter -Name 'SLOT 2*' | Sort Name | Select Name, MacAddress, Status   # confira pelo MAC
```

**Limpeza (obrigatória):**

```powershell
Get-NetIPAddress -IPAddress 10.99.* -ErrorAction SilentlyContinue | Remove-NetIPAddress -Confirm:$false
```

> 💡 Registre a troca e, quando houver acesso ao datacenter, etiquete/corrija o cabeamento.
> ⚠️ `Disable-NetAdapter` **não** serve como "teste de cabo": o link físico pode continuar ativo no outro nó.

---

## Fase 6 – Conferência de simetria entre os nós

Execute em todos os nós e compare:

```powershell
# SO
Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' | Select CurrentBuild, UBR
Get-WindowsPackage -Online | Where-Object PackageName -like '*RollupFix*' | Select PackageName

# SBE
Get-ChildItem C:\SBE

# Rede
Get-NetAdapter | Sort Name | Select Name, InterfaceDescription, Status, LinkSpeed, MacAddress
Get-NetAdapterRdma | Sort Name | Select Name, Enabled

# Discos
Get-PhysicalDisk | Sort DeviceId |
  Select DeviceId, FriendlyName, BusType, MediaType,
         @{n='SizeGB';e={[math]::Round($_.Size/1GB)}}, CanPool, CannotPoolReason, HealthStatus |
  Format-Table -AutoSize
```

- [ ] `CurrentBuild`/`UBR` e pacotes `RollupFix` idênticos
- [ ] Mesma SBE em `C:\SBE`
- [ ] Mesmos **nomes** de adaptadores; portas das intents **Up** e na mesma velocidade
- [ ] Disco de boot com `CanPool = False` (esperado); discos de dados com `CanPool = True` e `Healthy`
- [ ] Nenhum disco de dados particionado ou em pool
- [ ] Windows Update bloqueado (`NoAutoUpdate = 1`)

> 💡 O sufixo `#2` no *InterfaceDescription* varia conforme a ordem de enumeração – o que importa é o **nome** e a porta física (MAC).

---

## Fase 7 – Registrar os nós no Azure Arc (bootstrap)

📘 Requer release **2505 ou superior**. Execute como administrador local, **um nó por vez**.

### 7.1 Comando (sem Arc gateway, sem proxy)

```powershell
$Tenant                = "<tenant-id>"
$Subscription          = "<subscription-id>"
$RG                    = "<resource-group>"
$Region                = "eastus"                 # minúsculo, sem espaços
$TargetSolutionVersion = "<versao-da-solucao>"    # ex.: 12.2610.1004.57

$params = @{
  TenantId              = $Tenant
  SubscriptionID        = $Subscription
  ResourceGroup         = $RG
  Region                = $Region
  Cloud                 = "AzureCloud"
  TargetSolutionVersion = $TargetSolutionVersion
}

Invoke-AzStackHciArcInitialization @params
```

📘 Com proxy, acrescente `-Proxy` e `-ProxyBypass` (inclua IPs/nomes NetBIOS dos nós e do cluster e a faixa de infraestrutura; use `localhost` em vez de `<local>`; não inclua `.svc`). Com Arc gateway, siga o artigo *Register with Arc gateway*.

### 7.2 Versão da solução ⚠️ ponto crítico

📘 Se `TargetSolutionVersion` for omitido, o script exibe a lista **Available solution updates** para escolha manual.

> 💡 **Use `TargetSolutionVersion`** com o mesmo valor em todos os nós – elimina o risco de escolher versões diferentes.
>
> ⚠️ **Lição aprendida 1:** escolher versões diferentes entre os nós (2610 × 2611) gerou o erro *Solution version is not same across all machines or is null* no portal.
>
> ⚠️ **Lição aprendida 2:** com a Dell Golden Image (26100.33650) + SBE 5.0.2609.1511, as versões **2611** reprovaram em *ImageRecipeValidation*. A **`12.2610.1004.57`** passou e levou o SO para **26100.33822**. Se a validação de imagem falhar, **tente outra versão** – não altere o SO.

### 7.3 Atualização do SO e reboot 📘

- Se a versão exigir atualização do SO, ela é aplicada automaticamente (≈ 40–45 min) e o nó **reinicia**.
- **Após o reboot, rode `Invoke-AzStackHciArcInitialization` de novo** (redefina as variáveis) até ver `Bootstrap succeeded`.

```powershell
# Status do bootstrap
(Get-ArcBootstrapStatus).Response.Status

# Coleta de logs em caso de falha
Collect-ArcBootstrapSupportLogs
```

> 💡 `ArcExtensionInstall : NotApplicable` é normal – as extensões AzureEdge são instaladas depois pelo Azure.

### 7.4 Se a validação de imagem falhar

```powershell
$f = "C:\Windows\System32\Bootstrap\DiagnosticsHistory\<DiagnosticsResult-xxxx>.json"
Select-String -Path $f -Pattern 'Failed|ErrorMessage' -Context 2,2
```

### 7.5 Verificação 📘

No resource group devem aparecer, por nó: **Machine - Azure Arc** e **Provisioned Machine**.

> ⚠️ Não instale/atualize o agente do Arc manualmente: em SO Azure Stack HCI o instalador bloqueia (`This server is running Azure Stack HCI`). O bootstrap gerencia o agente.

---

## Fase 8 – Validar no Azure antes do portal

No Cloud Shell (PowerShell):

```powershell
$rg = "<resource-group>"

# Versão da solução e do SO reportadas por cada nó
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

- [ ] `assemblyVersion` idêntico (é a "Solution version" comparada pelo portal)
- [ ] `osVersion` idêntico
- [ ] 4 extensões em **Succeeded** e na mesma versão: `AzureEdgeLifecycleManager`, `AzureEdgeDeviceManagement`, `AzureEdgeRemoteSupport`, `AzureEdgeTelemetryAndDiagnostics`

> 💡 Se o `az` retornar `NoRegisteredProviderFound` para a versão de API, use uma das versões listadas na própria mensagem de erro.

---

## Fase 9 – Deploy pelo portal

📘 Abas do assistente: **Basics → Model → Configuration → Networking → Security → Advanced → Tags → Validation → Review + create**.

### 9.1 Basics 📘

1. Subscription, Resource group, **Instance name**, **Region**.
2. **Cluster options:** Standard (ou Rack aware).
3. **Storage options:** Storage Spaces Direct.
4. **Identity provider:** Active Directory (ou Local identity com Azure Key Vault).
5. **Add machines** → aguarde a instalação das extensões (Refresh).
6. **Validate selected machines** – verifica mesma versão de SO, extensões corretas e simetria de adaptadores. Se falhar por versão de extensão, use **Install extensions**.
7. **Key Vault:** existente ou novo (retenção de soft-delete de 7 a 90 dias, não alterável).

> 💡 Sempre comece uma implantação **nova** – não reaproveite rascunhos de tentativas anteriores.

### 9.2 Model e Configuration 📘

- **Model:** *New configuration* (ou *Template spec*).
- **Configuration:** Domínio (FQDN), **OU** criada na Fase 2, **usuário de deploy (LCM)** e **administrador local** (igual em todos os nós).

### 9.3 Networking

📘 Campos principais:

| Campo | Configuração usada |
|---|---|
| Storage connectivity | **No switch for storage** (switchless) |
| Traffic pattern | Group management and compute traffic |
| Intent Compute_Management | `Integrated NIC 1 Port 1-1` + `Integrated NIC 1 Port 2-1` |
| Intent Storage | `SLOT 2 Port 1` (VLAN **711**) + `SLOT 2 Port 2` (VLAN **712**) |
| IP allocation | **Manual**: bloco de ≥ 6 IPs contíguos, máscara, gateway e DNS → **Validate subnet** |

📘 **Customize network settings** (por intent): prioridade de tráfego de storage/sistema, reserva de banda, jumbo frames (1514/4088/9014) e **RDMA** (iWARP, RoCE, RoCEv2 ou Disabled).

> ⚠️ Na intent **Compute_Management**, defina **RDMA Protocol = Disabled** (as Broadcom não tinham RDMA operacional). Não altere a intent Storage.

📘 Os IPs de storage seguem os padrões da Network ATC (`10.71.x.x`) – o portal não permite defini-los (use ARM template para isso).

**Sobre as VLANs 711/712:** em storage **switchless**, a tag só precisa bater entre os nós. Em storage **com switch**, as VLANs devem estar liberadas como *tagged* nas portas do switch, com **DCB/PFC** para RDMA (RoCE).

### 9.4 Security 📘

- **Recommended security settings** (padrão) ou personalizado.
- **Backup key vault** (preview): backup automático de segredos como chaves de recuperação do BitLocker.

### 9.5 Advanced 📘

- **Custom location name**.
- **Cloud witness storage account** (obrigatório para 2 nós).
- **Volumes:** *Create workload volumes and required infrastructure volumes* (recomendado) ou só infraestrutura. Com 2 nós a resiliência é **espelhamento duplo**.

### 9.6 Validation

📘 Clique em **Start validation** (≈ 15 min para 1–2 nós). Não clique em **Try again** enquanto houver tarefas em execução.

⚠️ **Antes de cada nova tentativa**, limpe as portas de storage em todos os nós – o teste de conectividade de storage deixa VLAN 711/712 configuradas, e a próxima validação reprova em *Storage Adapters are ready for deployment*:

```powershell
Set-NetAdapterAdvancedProperty -Name 'SLOT 2 Port 1','SLOT 2 Port 2' -RegistryKeyword VlanID -RegistryValue 0
Get-NetIPAddress -InterfaceAlias 'SLOT 2*' -AddressFamily IPv4 -ErrorAction SilentlyContinue |
  Where-Object IPAddress -notlike '169.254.*' | Remove-NetIPAddress -Confirm:$false
```

**Avisos que podem ser ignorados** (não bloqueiam): *DHCP status … differs from network* nas portas de storage (são configuradas no deploy).

### 9.7 Review + create 📘

- Clique em **Create** e acompanhe em **Deployments**.
- *Begin cloud deployment* leva 45–60 min; o total para 2 nós fica em torno de **2,5 horas**.
- Em caso de falha: **Deployments → Resume deployment**.

---

## Fase 10 – Pós-implantação

### 10.1 Verificar os recursos criados 📘

No resource group:

- Machine - Azure Arc e Provisioned Machine (1 de cada por nó)
- Azure Local, Arc Resource Bridge, Custom location, Key Vault
- Rede lógica de infraestrutura `<cluster>-InfraLNET`
- 2 storage accounts (cloud witness e auditoria do Key Vault)
- Storage paths (1 por volume de workload)

### 10.2 Ações recomendadas 📘

- **Alertas de saúde** no Azure Monitor (ex.: pool de storage em 70%).
- **RDP é desabilitado** e o administrador local é renomeado após o deploy. Para habilitar temporariamente:

  ```powershell
  Enter-PSSession -ComputerName <ip-do-no> -Credential (Get-Credential)
  Enable-ASRemoteDesktop
  # ...ao terminar:
  Disable-ASRemoteDesktop
  ```

- Criar volumes e storage paths, se optou por só infraestrutura.
- **Atualizações** passam a ser feitas pela página **Updates** do Azure Local / Azure Update Manager (atualiza SO, agentes, extensões e SBE juntos). 📘 A Microsoft não suporta atualizações fora de banda de componentes individuais.
- Se o bloqueio de Windows Update (`NoAutoUpdate`) foi aplicado manualmente, avalie com sua política se ele deve permanecer – o ciclo de atualização oficial é o da solução.

### 10.3 Volumes de workload (se o deploy criou só a infraestrutura)

📘 Use `New-Volume`; com 2 nós o S2D aplica espelhamento duplo automaticamente e o sistema de arquivos recomendado é `CSVFS_ReFS`. Não use nomes no padrão `UserStorage_<#>` (reservado ao deploy).

```powershell
$pool = (Get-StoragePool -IsPrimordial $false).FriendlyName   # no Azure Local costuma ser SU1_Pool
New-Volume -FriendlyName "CSV01" -StoragePoolFriendlyName $pool -FileSystem CSVFS_ReFS -Size <tamanho> -ProvisioningType Thin
```

- 💡 Deixe livre o equivalente a **1 disco de capacidade por nó** (reserva para reparo).
- 💡 Para saber o tamanho máximo disponível, use o script **`Get-AzureLocalStorageCapacity.ps1`** (roda numa máquina de gerenciamento). Ele detecta a resiliência de cada volume (mirror, nested, parity, mirror-accelerated parity), calcula o espaço físico livre, mostra quanto cada volume pode crescer e o tamanho máximo de um volume novo por resiliência, e termina com uma recomendação:

  ```powershell
  .\Get-AzureLocalStorageCapacity.ps1 -Node '<NO-01>' -Report -OutputFolder 'C:\Reports'
  ```
- Registre o volume como **storage path** para criar VMs pelo portal:

  ```powershell
  az stack-hci-vm storagepath create --resource-group <rg> --custom-location <id-da-custom-location> `
    --name <nome> --path "C:\ClusterStorage\CSV01"
  ```

  📘 O nome do storage path **não pode ser alterado** depois de criado; não crie storage path no `Infrastructure_1`.

> ⚠️ **Lição aprendida:** volumes criados **depois** do deploy **não recebem BitLocker** automaticamente – isso reprova a política de dados em repouso (ver [10.4](#104-segurança-pós-deploy-e-relatório-de-conformidade)).

### 10.4 Segurança pós-deploy e relatório de conformidade

#### Por que a página *Security defaults* mostra "Unknown"

📘 A página **Azure Local → Security defaults** só exibe dados depois que:

1. O plano **Foundational CSPM** (gratuito) do Defender for Cloud está ativo na assinatura do cluster;
2. A iniciativa **Microsoft Cloud Security Benchmark (MCSB)** está **On** (Defender for Cloud → Environment settings → assinatura → Security policies);
3. O Azure Policy avaliou o recurso do cluster (mínimo de 1 hora; na prática pode levar bem mais).

> ⚠️ **Lição aprendida:** confirme que o MCSB está ligado na **mesma assinatura do cluster** – no nosso caso ele estava em outra.

```powershell
# Atribuição do MCSB ("ASC Default") na assinatura do cluster
az policy assignment list --scope /subscriptions/<subscription-id> --query "[].{nome:displayName, enforcement:enforcementMode}" -o table

# Forçar a avaliação
az policy state trigger-scan --resource-group <rg>

# Estado das 4 políticas do Azure Local no recurso do cluster
$cls = az resource list -g <rg> --resource-type "Microsoft.AzureStackHCI/clusters" --query "[0].id" -o tsv
az policy state list --resource $cls --query "[].{ref:policyDefinitionReferenceId, estado:complianceState, avaliado:timestamp}" -o table
```

| Política (referência) | O que verifica |
|---|---|
| `hcisecuredcorecompliancemonitoringatcluster` | Secured-core: VBS, HVCI, System Guard, Secure Boot, TPM 2.0, Boot DMA |
| `hciwdaccompliancemonitoringatcluster` | Application Control (WDAC) aplicado |
| `hcidataatrestencryptedcompliancemonitoringatcluster` | BitLocker em todos os volumes |
| `hcidataintransitcompliancemonitoringatcluster` | SMB signing + criptografia SMB entre nós |

#### Correções que podem ser necessárias

| Item | Verificar | Corrigir | Impacto |
|---|---|---|---|
| Criptografia SMB entre nós | `Get-AzsSecurity -FeatureName SMBClusterEncryption` | `Enable-AzsSecurity -FeatureName SMBClusterEncryption -Cluster` | Sem janela; vale para conexões novas |
| BitLocker em CSV novo | `Get-ASBitLocker -VolumeType ClusterSharedVolume -Local` (no nó dono) | `Enable-ASBitLocker -VolumeType ClusterSharedVolume -Local -MountPoint "C:\ClusterStorage\CSV01"` (no nó dono) | **Com janela** |
| Application Control | `Get-ASAppControlPolicyMode` (via RDP) ou `Get-ASLocalAppControlPolicyInfo` | `Enable-ASAppControlPolicy -Mode Enforced` | Verificar softwares de terceiros antes |

> ⚠️ **Lição aprendida – BitLocker em CSV:** durante o `Enable-ASBitLocker` o CSV é suspenso e as VMs nele foram **desligadas (Offline)** – e **não voltaram sozinhas**. Inclua no roteiro da janela:
>
> ```powershell
> Get-ClusterGroup | Where-Object GroupType -eq VirtualMachine | Select Name, State, OwnerNode
> Start-ClusterGroup -Name "<VM-DC>"      # DC primeiro
> Start-ClusterGroup -Name "<demais VMs>"
> ```
>
> Depois, exporte as chaves de recuperação para um local seguro fora do cluster:
>
> ```powershell
> Get-AsRecoveryKeyInfo | ft ComputerName, PasswordID, RecoveryKey
> ```

> ⚠️ **Lição aprendida – scripts nos nós:** os nós só executam scripts `.ps1` **assinados**. Não altere a execution policy (faz parte do baseline). Cole os comandos na sessão ou rode os scripts a partir de uma máquina de gerenciamento via `Invoke-Command`.

#### Relatório de conformidade (`Get-AzureLocalSecurityReport.ps1`)

Script que valida os nós e gera um relatório **HTML + CSV**. Roda numa **máquina de gerenciamento** (ex.: VM do Windows Admin Center), conecta nos nós por PowerShell Remoting e monta o relatório localmente – por isso não esbarra na restrição de scripts assinados dos nós.

```powershell
Unblock-File .\Get-AzureLocalSecurityReport.ps1
.\Get-AzureLocalSecurityReport.ps1 -Nodes '<NO-01>','<NO-02>' -ClusterName '<cluster>' `
  -ResourceGroup '<rg>' -SubscriptionId '<subscription-id>' -OutputFolder 'C:\Relatorios'
```

**O que verifica em cada nó:**

| Área | Itens |
|---|---|
| Secured-core | `Get-AzsSecurity` VBS/HVCI/DRTM, Secure Boot, TPM 2.0, VBS/HVCI/System Guard em execução, Boot DMA |
| Dados em trânsito | SMB signing, SMB cluster encryption |
| Dados em repouso | BitLocker no boot e nos CSVs que o nó controla |
| Application Control | Modo de linguagem do PowerShell e políticas aplicadas (base + suplementares) |
| Baseline | Credential Guard, Side channel mitigation, Drift control |
| Azure (opcional) | Estado das 4 políticas no recurso do cluster – requer Azure CLI logado na máquina |

**Resultado esperado** (cluster em conformidade): todos os itens **OK**, 0 **FAIL**; Application Control em **Enforced** com `AS_Base_Policy` e as suplementares (`AzCli_Supplemental_Policy`, `Azure_MSPKI_Supplemental_Policy`, SBE do fabricante).

**Como interpretar:**

| Relatório dos nós | Políticas no Azure | Conclusão |
|---|---|---|
| Algum item FAIL | NonCompliant | Problema real no nó – corrigir o item |
| Tudo OK | Compliant | Portal deve atualizar em algumas horas |
| Tudo OK | NonCompliant com avaliação **posterior** às correções | Problema de reporte/avaliação no Azure – abrir chamado (Azure Local → Security) anexando o relatório HTML/CSV, a saída do `az policy state list` e o print da página |

> 💡 Gere o relatório após o deploy, após cada atualização da solução e após mudanças de segurança, e guarde-o junto da documentação do ambiente.

### 10.5 Documentação interna

- [ ] Registrar versão da solução, SBE e build do SO implantados
- [ ] Registrar mapeamento de portas/cabos (e trocas de nome feitas)
- [ ] Registrar IPs do USB NIC do iDRAC por nó
- [ ] Guardar as chaves de recuperação do BitLocker fora do cluster
- [ ] Guardar o relatório de conformidade de segurança (HTML/CSV)

---

## Troubleshooting – erros reais e correções

| # | Erro | Causa | Correção |
|---|---|---|---|
| 1 | `Solution version is not same across all machines or is null` | Nós registrados com **versões de solução diferentes** (extensões `AzureEdgeLifecycleManager`/`AzureEdgeDeviceManagement` divergentes) | Registrar todos os nós com a **mesma** versão (`TargetSolutionVersion`) |
| 2 | `Image recipe validation tests failed` / `Latest Cumulative Update matches recipe` | Versão de solução incompatível com a build da imagem, ou build alterada manualmente | Escolher outra versão de solução; não alterar o SO |
| 3 | `EC test Physical Disk failed` | Discos de dados com resíduos | Limpar os discos de dados (`CanPool = True`) |
| 4 | `SBE AX iDRAC USB NIC Health Check` | OS to iDRAC Pass-through desabilitado | Habilitar no iDRAC (USB NIC) |
| 5 | `Test NetAdapter RDMA requirement` (Compute_Management) | RDMA no driver, mas não operacional no firmware | RDMA Protocol = **Disabled** na intent |
| 6 | `Storage Adapters … can reach their connected adapters` | **Cabos de storage cruzados** | Matriz de ping + troca de nomes em um nó |
| 7 | `Storage Adapters are ready for deployment` (`VLANID configured`) | VLAN residual da validação anterior | Zerar `VlanID` e IPs antes de cada validação |
| 8 | Test-Cluster: `Found duplicate IP address 169.254.1.2` | USB NIC do iDRAC com o mesmo IP em todos os nós | Alterar o USB NIC IP do iDRAC em cada nó |
| 9 | `azcmagent upgrade`: `This server is running Azure Stack HCI` | Agente do Arc é gerenciado pela plataforma | Não atualizar manualmente |
| 10 | *Security defaults* com todos os itens em **Unknown** | MCSB ativo em **outra assinatura** / política ainda não avaliada | Ativar Foundational CSPM + MCSB na assinatura do cluster; `trigger-scan`; validar com o relatório ([10.4](#104-segurança-pós-deploy-e-relatório-de-conformidade)) |
| 11 | Política *data at rest* NonCompliant | CSV criado após o deploy sem BitLocker | `Enable-ASBitLocker` no nó dono (com janela; religar as VMs depois) |
| 12 | Política *data in transit* NonCompliant | Criptografia SMB entre nós desativada | `Enable-AzsSecurity -FeatureName SMBClusterEncryption -Cluster` |
| 13 | `.ps1` não executa nos nós (*not digitally signed*) | Execution policy do baseline exige scripts assinados | Colar os comandos na sessão ou rodar via `Invoke-Command` de uma máquina de gerenciamento |
| 14 | Extensão `joindomain` da VM falha com `HCRP400` | Agente da VM não conectou ao Azure (sem saída para a internet/DNS na rede lógica) | Corrigir gateway/DNS da logical network; instalar o agente; ingressar no domínio manualmente |

### O que **não** funcionou

| Tentativa | Resultado |
|---|---|
| Atualizar o agente do Arc manualmente | Bloqueado no SO Azure Stack HCI; não era a causa |
| `az connectedmachine upgrade-extension` | Atualizou só o registro no Azure; os binários em `C:\Packages\Plugins` continuaram antigos |
| Remover LCUs para alinhar a build | Pacote base é permanente; a validação de imagem passou a falhar |
| Reiniciar serviços/servidores para "atualizar" o `edgeMachines` | O recurso reflete o que está realmente instalado |
| `Disable-NetAdapter` como teste de cabo | O link físico pode continuar ativo no outro nó |

---

## Comandos úteis

```powershell
# Versão real das extensões instaladas no nó
Get-ChildItem C:\Packages\Plugins | Where-Object Name -match 'Lcm|DeviceManagement|Edge' |
  ForEach-Object { $_.Name; Get-ChildItem $_.FullName -Directory | Select -Expand Name }

# Agente do Arc
& "C:\Program Files\AzureConnectedMachineAgent\azcmagent.exe" show

# Status do bootstrap
(Get-ArcBootstrapStatus).Response.Status

# Atualizações instaladas
Get-HotFix | Sort-Object InstalledOn -Descending | Select HotFixID, InstalledOn, InstalledBy

# Log do gerenciador de extensões
Get-Content C:\ProgramData\GuestConfig\ext_mgr_logs\gc_ext.log -Tail 100

# Portas de storage (VLAN e IPs)
Get-NetAdapterAdvancedProperty -Name 'SLOT 2*' -RegistryKeyword VlanID | Select Name, DisplayValue
Get-NetIPAddress -InterfaceAlias 'SLOT 2*' -AddressFamily IPv4 | Select InterfaceAlias, IPAddress
```

```powershell
# Cloud Shell: localizar o resource group de uma máquina
az resource list --name <NO-01> --query "[].{type:type, rg:resourceGroup}" -o table
```

---

## Referências

Documentação oficial (Microsoft Learn – Azure Local):

- [Deployment introduction](https://learn.microsoft.com/azure/azure-local/deploy/deployment-introduction)
- [Deployment prerequisites](https://learn.microsoft.com/azure/azure-local/deploy/deployment-prerequisites)
- [System requirements](https://learn.microsoft.com/azure/azure-local/concepts/system-requirements-23h2)
- [Firewall requirements](https://learn.microsoft.com/azure/azure-local/concepts/firewall-requirements)
- [Prepare Active Directory](https://learn.microsoft.com/azure/azure-local/deploy/deployment-prep-active-directory)
- [Install the operating system](https://learn.microsoft.com/azure/azure-local/deploy/deployment-install-os)
- [Assign permissions for registration](https://learn.microsoft.com/azure/azure-local/deploy/deployment-arc-register-server-permissions)
- [Register with Arc without Arc gateway](https://learn.microsoft.com/azure/azure-local/deploy/deployment-without-azure-arc-gateway)
- [Deploy via Azure portal](https://learn.microsoft.com/azure/azure-local/deploy/deploy-via-portal)
- [Two-node storage switchless, two switches](https://learn.microsoft.com/azure/azure-local/plan/two-node-switchless-two-switches)
- [Environment Checker](https://learn.microsoft.com/azure/azure-local/manage/use-environment-checker)
- [Create volumes](https://learn.microsoft.com/azure/azure-local/manage/create-volumes)
- [Create storage path](https://learn.microsoft.com/azure/azure-local/manage/create-storage-path)
- [Manage security defaults](https://learn.microsoft.com/azure/azure-local/manage/manage-secure-baseline)
- [Manage security with Defender for Cloud](https://learn.microsoft.com/azure/azure-local/manage/manage-security-with-defender-for-cloud)
- [Manage BitLocker encryption](https://learn.microsoft.com/azure/azure-local/manage/manage-bitlocker)
- [Manage Application Control](https://learn.microsoft.com/azure/azure-local/manage/manage-wdac)
- [Manage Azure Local VMs (guest management)](https://learn.microsoft.com/azure/azure-local/manage/manage-arc-virtual-machines)

Dell:

- Dell AX System for Azure Local – Deployment and Operations Guide
- Dell Azure Local Support Matrix (dell.github.io/azurestack-docs)
- KB 000131020 – USB NIC e Test-Cluster (IP duplicado)

---

*Guia baseado na documentação da Microsoft disponível em dezembro/2026 (release 2611) e em uma implantação real. Versões, nomes de adaptadores e comportamentos podem variar conforme hardware, imagem e release – consulte sempre a documentação atual e a Support Matrix do fabricante.*
