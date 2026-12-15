function Get-ModuleMetadata {
    return [PSCustomObject]@{
        Title       = "Auditoría Snapshots"
        Description = "Lista todos los snapshots activos, su antigüedad y tamaño en disco"
    }
}

function Invoke-ModuleAction {
    param (
        [Parameter(Mandatory = $true)]
        $VIServer
    )

    $Results = [System.Collections.Generic.List[PSCustomObject]]::new()
    $Snapshots = Get-VM -Server $VIServer | Get-Snapshot

    if (-not $Snapshots) {
        $Results.Add([PSCustomObject]@{
            Estado   = "OK"
            Tipo     = "Snapshot VM"
            Elemento = "Entorno vSphere"
            Detalle  = "No se encontraron snapshots activos en ninguna máquina virtual."
        })
        return $Results
    }

    $Now = Get-Date

    foreach ($Snap in ($Snapshots | Sort-Object Created)) {
        $DaysOld = [math]::Round(($Now - $Snap.Created).TotalDays, 1)
        $SizeGB  = [math]::Round($Snap.SizeGB, 2)

        # Clasificación según mejores prácticas de VMware (alerta > 3 días, crítico > 7 días o > 50 GB)
        $Estado = if ($DaysOld -gt 7 -or $SizeGB -gt 50) {
            "CRÍTICO"
        }
        elseif ($DaysOld -gt 3 -or $SizeGB -gt 15) {
            "PRECAUCIÓN"
        }
        else {
            "OK"
        }

        $FechaStr = $Snap.Created.ToString("dd/MM/yyyy HH:mm")
        $DescStr  = if ([string]::IsNullOrWhiteSpace($Snap.Description)) { "Sin descripción" } else { $Snap.Description }

        $Results.Add([PSCustomObject]@{
            Estado   = $Estado
            Tipo     = "Snapshot ($DaysOld días)"
            Elemento = "$($Snap.VM.Name) -> $($Snap.Name)"
            Detalle  = "Tamaño: $SizeGB GB | Creado: $FechaStr | Quiesced: $($Snap.Quiesced) | Desc: $DescStr"
        })
    }

    return $Results
}

Export-ModuleMember -Function Get-ModuleMetadata, Invoke-ModuleAction
