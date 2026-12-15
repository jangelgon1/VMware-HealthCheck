function Get-ModuleMetadata {
    return [PSCustomObject]@{
        Title       = "Auditoría Datastores"
        Description = "Verifica el espacio libre, capacidad total y estado de todos los Datastores"
    }
}

function Invoke-ModuleAction {
    param (
        [Parameter(Mandatory = $true)]
        $VIServer
    )

    $Results = [System.Collections.Generic.List[PSCustomObject]]::new()
    $Datastores = Get-Datastore -Server $VIServer

    if (-not $Datastores) {
        $Results.Add([PSCustomObject]@{
            Estado   = "ALERTA"
            Tipo     = "Datastore"
            Elemento = "Entorno vSphere"
            Detalle  = "No se encontraron datastores accesibles en este vCenter."
        })
        return $Results
    }

    # Calcular porcentaje libre para ordenar de más lleno (crítico) a más vacío
    $DatastoreList = foreach ($Ds in $Datastores) {
        $CapGB  = [math]::Round($Ds.CapacityGB, 2)
        $FreeGB = [math]::Round($Ds.FreeSpaceGB, 2)
        $UsedGB = [math]::Round($CapGB - $FreeGB, 2)
        $PctFree = if ($CapGB -gt 0) { [math]::Round(($FreeGB / $CapGB) * 100, 1) } else { 0 }

        [PSCustomObject]@{
            Obj     = $Ds
            CapGB   = $CapGB
            FreeGB  = $FreeGB
            UsedGB  = $UsedGB
            PctFree = $PctFree
        }
    }

    foreach ($Item in ($DatastoreList | Sort-Object PctFree)) {
        $Ds = $Item.Obj

        # Evaluación de estado: desconectado/inaccesible o umbrales < 10% y < 15%
        $Estado = if ($Ds.State -ne "Available" -or -not $Ds.Accessible) {
            "CRÍTICO"
        }
        elseif ($Item.PctFree -lt 10) {
            "CRÍTICO"
        }
        elseif ($Item.PctFree -lt 15) {
            "PRECAUCIÓN"
        }
        else {
            "OK"
        }

        $EstadoAcceso = if ($Ds.Accessible) { "Accesible" } else { "INACCESIBLE ($($Ds.State))" }

        $Results.Add([PSCustomObject]@{
            Estado   = $Estado
            Tipo     = "Datastore ($($Ds.Type))"
            Elemento = $Ds.Name
            Detalle  = "Libre: $($Item.FreeGB) GB ($($Item.PctFree)%) | Usado: $($Item.UsedGB) GB / Total: $($Item.CapGB) GB | Estado: $EstadoAcceso"
        })
    }

    return $Results
}

Export-ModuleMember -Function Get-ModuleMetadata, Invoke-ModuleAction
