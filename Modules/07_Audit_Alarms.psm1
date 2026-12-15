function Get-ModuleMetadata {
    return [PSCustomObject]@{
        Title       = "Alarmas Activas"
        Description = "Lista todas las alarmas disparadas (Rojo/Amarillo) en vCenter, Clusters, Hosts y VMs"
    }
}

function Invoke-ModuleAction {
    param (
        [Parameter(Mandatory = $true)]
        $VIServer
    )

    $Results = [System.Collections.Generic.List[PSCustomObject]]::new()

    # Consultar mediante Get-View los objetos raíz y de inventario que tienen alarmas disparadas
    $ViewTypes = @("Folder", "Datacenter", "ClusterComputeResource", "HostSystem", "VirtualMachine", "Datastore")
    $AllTriggered = [System.Collections.Generic.List[PSCustomObject]]::new()

    foreach ($Type in $ViewTypes) {
        $Views = Get-View -Server $VIServer -ViewType $Type -Property Name, TriggeredAlarmState -ErrorAction SilentlyContinue
        foreach ($V in $Views) {
            if ($V.TriggeredAlarmState) {
                foreach ($AlarmState in $V.TriggeredAlarmState) {
                    # Ignorar estados verdes o grises si quedaran residuales
                    if ($AlarmState.OverallStatus -in @("red", "yellow")) {
                        $AllTriggered.Add([PSCustomObject]@{
                            EntityName   = $V.Name
                            EntityType   = $Type
                            Status       = $AlarmState.OverallStatus
                            AlarmMoRef   = $AlarmState.Alarm
                            Time         = $AlarmState.Time
                            Acknowledged = $AlarmState.Acknowledged
                        })
                    }
                }
            }
        }
    }

    if ($AllTriggered.Count -eq 0) {
        $Results.Add([PSCustomObject]@{
            Estado   = "OK"
            Tipo     = "Alarmas vCenter"
            Elemento = $VIServer.Name
            Detalle  = "No hay alarmas activas (ni rojas ni amarillas) en todo el entorno."
        })
        return $Results
    }

    # Obtener la definición (nombre y descripción) de cada alarma disparada sin repetir consultas
    $AlarmCache = @{}
    foreach ($Item in ($AllTriggered | Sort-Object Status, Time -Descending)) {
        $AlarmKey = $Item.AlarmMoRef.ToString()
        if (-not $AlarmCache.ContainsKey($AlarmKey)) {
            $AlarmView = Get-View -Server $VIServer -Id $Item.AlarmMoRef -Property Info -ErrorAction SilentlyContinue
            $AlarmCache[$AlarmKey] = if ($AlarmView) {
                [PSCustomObject]@{
                    Name = $AlarmView.Info.Name
                    Desc = $AlarmView.Info.Description
                }
            } else {
                [PSCustomObject]@{ Name = "Alarma ($AlarmKey)"; Desc = "" }
            }
        }

        $AlarmInfo = $AlarmCache[$AlarmKey]

        $Estado = if ($Item.Status -eq "red") { "CRÍTICO" } else { "PRECAUCIÓN" }

        $TipoLegible = switch ($Item.EntityType) {
            "ClusterComputeResource" { "Cluster" }
            "HostSystem"             { "Host ESXi" }
            "VirtualMachine"         { "Máquina Virtual" }
            "Folder"                 { "vCenter / Carpeta" }
            default                  { $Item.EntityType }
        }

        $FechaStr = $Item.Time.ToLocalTime().ToString("dd/MM/yyyy HH:mm")
        $AckStr   = if ($Item.Acknowledged) { "Sí" } else { "No" }

        $Results.Add([PSCustomObject]@{
            Estado   = $Estado
            Tipo     = $TipoLegible
            Elemento = $Item.EntityName
            Detalle  = "Alarma: $($AlarmInfo.Name) | Disparada: $FechaStr | Reconocida (Ack): $AckStr | Info: $($AlarmInfo.Desc)"
        })
    }

    return $Results
}

Export-ModuleMember -Function Get-ModuleMetadata, Invoke-ModuleAction
