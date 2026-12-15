function Get-ModuleMetadata {
    return @{
        Title       = "Consolidación de Discos"
        Description = "Detecta VMs con discos delta pendientes de consolidar tras copias de seguridad"
    }
}

function Invoke-ModuleAction {
    param($VIServer)

    $Results = @()
    $VMs = Get-VM -Server $VIServer | Sort-Object Name

    foreach ($VM in $VMs) {
        $NeedsConsolidation = $VM.ExtensionData.Runtime.ConsolidationNeeded
        $SnapCount = @($VM | Get-Snapshot -ErrorAction SilentlyContinue).Count

        if ($NeedsConsolidation) {
            $Severity = if ($SnapCount -eq 0) { "CRÍTICO" } else { "PRECAUCIÓN" }
            $Note = if ($SnapCount -eq 0) {
                "Sin snapshots visibles en el árbol, pero conserva discos delta bloqueados (típico tras fallo de backup)."
            } else {
                "Requiere consolidación de discos con $SnapCount snapshot(s) presente(s)."
            }

            $Results += [PSCustomObject]@{
                Estado   = $Severity
                Tipo     = "Consolidación VMDK"
                Elemento = $VM.Name
                Detalle  = $Note
            }
        }
    }

    if ($Results.Count -eq 0) {
        $Results += [PSCustomObject]@{
            Estado   = "OK"
            Tipo     = "Consolidación VMDK"
            Elemento = "Todas las VMs"
            Detalle  = "Ninguna máquina virtual requiere consolidación de discos delta."
        }
    }

    return $Results
}

Export-ModuleMember -Function Get-ModuleMetadata, Invoke-ModuleAction
