# Azure Local – Checklist de pré-implantação (cluster de 2 nós)

Guia para preparar nós do Azure Local (SO Azure Stack HCI 24H2) **antes** da implantação pelo portal do Azure, evitando o erro:

> **Solution version is not same across all machines or is null**

Testado em Dell AX-650 com SBE Dell 5.0.2609.1511 e solução 12.2611.x.

---

## Regra de ouro

Os nós precisam estar **idênticos** em tudo o tempo todo: build do SO, pacotes cumulativos, SBE, nomes de adaptadores, discos, versão do agente do Arc, extensões AzureEdge e **versão da solução escolhida no bootstrap**.

---

## 1. Bloquear o Windows Update (todos os nós)

Faça isso logo após instalar o SO. Não rode Windows Update nem instale KBs manualmente: quem atualiza o SO é o próprio bootstrap (*zero day solution update*) e, depois da implantação, as atualizações do Azure Local.

```powershell
New-Item -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU' -Force | Out-Null
Set-ItemProperty -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU' -Name NoAutoUpdate -Value 1
```

> ⚠️ Não remova pacotes cumulativos (LCU) para "voltar" a build. Isso pode reprovar a validação de imagem do bootstrap (`Latest Cumulative Update matches recipe`), e pacotes da imagem base são permanentes.

---

## 2. Conferir se os nós estão iguais

Execute em **todos** os nós e compare as saídas:

```powershell
# Build do SO
Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' | Select CurrentBuild, UBR

# Pacotes cumulativos instalados
Get-WindowsPackage -Online | Where-Object PackageName -like '*RollupFix*' | Select PackageName

# Pacote SBE do fabricante
Get-ChildItem C:\SBE

# Adaptadores de rede
Get-NetAdapter | Sort Name | Select Name, InterfaceDescription, Status, LinkSpeed
```

Checklist:

- [ ] `CurrentBuild` e `UBR` idênticos
- [ ] Mesmos pacotes `RollupFix`
- [ ] Mesma versão de SBE em `C:\SBE`
- [ ] Mesmos **nomes** de adaptadores em todos os nós
- [ ] Portas usadas nas intents de rede com status **Up**

---

## 3. Discos de dados limpos

```powershell
Get-PhysicalDisk | Sort DeviceId |
  Select DeviceId, FriendlyName, BusType, MediaType,
         @{n='SizeGB';e={[math]::Round($_.Size/1GB)}},
         CanPool, CannotPoolReason, HealthStatus |
  Format-Table -AutoSize
```

- [ ] Todos os discos de dados com `CanPool = True` e `HealthStatus = Healthy`
- [ ] Mesma configuração de discos em todos os nós
- [ ] Nenhum disco de dados inicializado, particionado ou em storage pool

---

## 4. Outros pré-requisitos

- [ ] Nós **fora do domínio** (o assistente de implantação faz o ingresso)
- [ ] Sem vSwitch ou NIC team criados manualmente
- [ ] Nada instalado manualmente (agente do Arc, módulos etc.)
- [ ] Hora e fuso horário corretos
- [ ] DNS resolvendo os endpoints do Azure
- [ ] Recursos antigos com o mesmo nome removidos do resource group (*Machine - Azure Arc* e *Provisioned Machine*), se for uma reinstalação

---

## 5. Bootstrap / registro no Arc

Execute **um nó por vez**. Só passe para o próximo quando o anterior terminar com `Bootstrap succeeded`.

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

> ⚠️ **Ponto crítico:** o bootstrap exibe a lista *Available solution updates*. **Escolha pela versão, não pelo número da opção** (a ordem da lista pode mudar entre execuções). Anote a versão exata (ex.: `12.2611.1004.10`) e escolha **a mesma** em todos os nós.

Se a validação de imagem falhar, **pare** e analise o arquivo indicado na mensagem antes de mexer nos outros nós:

```powershell
$f = "C:\Windows\System32\Bootstrap\DiagnosticsHistory\<DiagnosticsResult-xxxx>.json"
Select-String -Path $f -Pattern 'Failed|ErrorMessage' -Context 2,2
```

---

## 6. Validar no Azure antes de ir para o portal

No Cloud Shell (PowerShell):

```powershell
$rg = "<resource-group>"

# Versão da solução, SO e extensões reportadas por cada nó
foreach ($id in (az resource list -g $rg --resource-type "Microsoft.AzureStackHCI/edgeMachines" --query "[].id" -o tsv)) {
  "===== $id ====="
  az resource show --ids $id --api-version 2026-10-01 -o json |
    Select-String -Pattern 'assemblyVersion|osVersion|typeHandlerVersion'
}

# Extensões AzureEdge de cada máquina Arc
foreach ($n in "<NO-01>","<NO-02>") {
  "===== $n ====="
  az connectedmachine extension list -g $rg --machine-name $n `
    --query "[].{name:name, installed:properties.instanceView.typeHandlerVersion, state:properties.provisioningState}" -o table
}
```

> Se o `az` reclamar de `NoRegisteredProviderFound` para a versão de API, troque `--api-version` por uma das versões listadas na própria mensagem de erro.

Checklist:

- [ ] `assemblyVersion` idêntico em todos os nós (é a "Solution version" que o portal compara)
- [ ] `osVersion` idêntico
- [ ] As 4 extensões (`AzureEdgeLifecycleManager`, `AzureEdgeDeviceManagement`, `AzureEdgeRemoteSupport`, `AzureEdgeTelemetryAndDiagnostics`) em **Succeeded** e na mesma versão

---

## 7. Implantação pelo portal

1. Abra uma implantação **nova** (não reaproveite rascunhos antigos).
2. Adicione os nós e clique em **Refresh**.
3. Clique em **Validate selected machines**.

---

## Troubleshooting: "Solution version is not same across all machines or is null"

### Causa encontrada

Os nós foram registrados escolhendo **versões de solução diferentes** no bootstrap (ex.: um em `12.2610.1004.55` e outro em `12.2611.1004.9`). Com isso, as extensões `AzureEdgeLifecycleManager` e `AzureEdgeDeviceManagement` ficaram em versões diferentes, e o `assemblyVersion` no recurso `edgeMachines` divergiu.

### O que **não** resolve

| Tentativa | Por quê |
|---|---|
| Atualizar o agente do Arc manualmente | O instalador bloqueia em SO Azure Stack HCI; a versão do agente não é a causa |
| `az connectedmachine upgrade-extension` | Atualiza só o registro no Azure; os binários no nó (`C:\Packages\Plugins`) continuam na versão antiga |
| Remover LCUs para alinhar a build | Pode reprovar a validação de imagem do bootstrap |
| Reiniciar serviços ou os servidores | O `edgeMachines` reflete o que está realmente instalado no nó |

### Diagnóstico rápido

```powershell
# No Azure: compare o assemblyVersion dos nós (ver seção 6)

# Em cada nó: versões realmente instaladas das extensões
Get-ChildItem C:\Packages\Plugins | Where-Object Name -match 'Lcm|DeviceManagement|Edge' |
  ForEach-Object { $_.Name; Get-ChildItem $_.FullName -Directory | Select -Expand Name }
```

### Correção

Rodar o bootstrap novamente no nó divergente escolhendo **exatamente a mesma versão de solução** dos demais. Se a validação de imagem falhar, a forma mais limpa é reinstalar todos os nós com a mesma imagem e seguir este checklist do início.
