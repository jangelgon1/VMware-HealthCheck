function Get-ModuleMetadata {
    return [PSCustomObject]@{
        Order       = 4
        ButtonText  = "4. VMs con CD-ROM Conectado"
        Description = "Detecta máquinas virtuales con unidades CD/DVD o imágenes ISO conectadas."
    }
}

function Invoke-ModuleAction {
    param ([Parameter(Mandatory = $true)]$VIServer)

    $Results = @()
    $VMs = Get-VM -Server $VIServer | Where-Object { $_.Name -notlike "vCLS-*" } | Sort-Object Name

    foreach ($vm in $VMs) {
        $Drives = $vm | Get-CDDrive | Where-Object { $_.ConnectionState.Connected -eq $true -or $_.ConnectionState.StartConnected -eq $true }
        foreach ($cd in $Drives) {
            $Source = if ($cd.IsoPath) { "ISO: $($cd.IsoPath)" } else { "Dispositivo Host/Cliente" }
            $Results += [PSCustomObject]@{
                Estado   = "CONECTADO"
                Tipo     = "CD/DVD ($($vm.PowerState))"
                Elemento = $vm.Name
                Detalle  = "$($cd.Name) | Conectado: $($cd.ConnectionState.Connected) | Al arrancar: $($cd.ConnectionState.StartConnected) | $Source"
            }
        }
    }

    if ($Results.Count -eq 0) {
        $Results += [PSCustomObject]@{ Estado = "OK"; Tipo = "Auditoría CD-ROM"; Elemento = "$($VMs.Count) VMs analizadas"; Detalle = "Ninguna máquina virtual tiene unidades CD/DVD conectadas." }
    }

    return $Results
}

Export-ModuleMember -Function Get-ModuleMetadata, Invoke-ModuleAction
