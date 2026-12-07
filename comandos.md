$pool  = Get-StoragePool -IsPrimordial $false
$disco = (Get-PhysicalDisk -StoragePool $pool | Sort Size -Desc | Select -First 1).Size
$reserva = $disco * 2                          # reserva de 1 disco por nó para reparo
$livre   = $pool.Size - $pool.AllocatedSize - $reserva
$util    = $livre / 2                          # two-way mirror = 2 cópias

"Pool: {0} | Total: {1:N2} TB | Já alocado: {2:N2} TB" -f $pool.FriendlyName, ($pool.Size/1TB), ($pool.AllocatedSize/1TB)
"Capacidade útil em mirror (após reserva): {0:N2} TB" -f ($util/1TB)
"Sugestão por volume (2 volumes): {0:N0} GB" -f [math]::Floor(($util/2)/1GB)


