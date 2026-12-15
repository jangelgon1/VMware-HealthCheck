function Get-ModuleMetadata {
    return @{
        Title       = "Sensores Hardware ESXi"
        Description = "Comprueba el estado físico (CIM) de fuentes, ventiladores, temperatura, RAID y memoria"
    }
}

function Invoke-ModuleAction {
    param($VIServer)

    $Results = @()
    $VMHosts = Get-VMHost -Server $VIServer | Sort-Object Name

    foreach ($VMHost in $VMHosts) {
        if ($VMHost.ConnectionState -ne "Connected") {
            $Results += [PSCustomObject]@{
                Estado   = "CRÍTICO"
                Tipo     = "Host ESXi"
                Elemento = $VMHost.Name
                Detalle  = "Host en estado '$($VMHost.ConnectionState)'; imposible leer sensores hardware."
            }
            continue
        }

        $HealthSys = $VMHost.ExtensionData.Runtime.HealthSystemRuntime
        $NumericSensors = $HealthSys.SystemHealthInfo.NumericSensorInfo
        $StorageStatus  = $HealthSys.HardwareStatusInfo.StorageStatusInfo
        $MemoryStatus   = $HealthSys.HardwareStatusInfo.MemoryStatusInfo

        $HostIssues = 0

        foreach ($Sensor in $NumericSensors) {
            $Key = $Sensor.HealthState.Key
            if ($Key -and $Key -notin @("green", "Green", "unknown", "Unknown")) {
                $HostIssues++
                $Severity = if ($Key -match "red") { "CRÍTICO" } else { "PRECAUCIÓN" }
                $Results += [PSCustomObject]@{
                    Estado   = $Severity
                    Tipo     = "Sensor Físico ($($Sensor.SensorType))"
                    Elemento = $VMHost.Name
                    Detalle  = "$($Sensor.Name) -> Estado: $($Sensor.HealthState.Label) ($($Sensor.HealthState.Summary))"
                }
            }
        }

        foreach ($Storage in $StorageStatus) {
            $Key = $Storage.Status.Key
            if ($Key -and $Key -notin @("green", "Green", "unknown", "Unknown")) {
                $HostIssues++
                $Severity = if ($Key -match "red") { "CRÍTICO" } else { "PRECAUCIÓN" }
                $Results += [PSCustomObject]@{
                    Estado   = $Severity
                    Tipo     = "Controladora / Disco"
                    Elemento = $VMHost.Name
                    Detalle  = "$($Storage.Name) -> Estado: $($Storage.Status.Label) ($($Storage.Status.Summary))"
                }
            }
        }

        foreach ($Mem in $MemoryStatus) {
            $Key = $Mem.Status.Key
            if ($Key -and $Key -notin @("green", "Green", "unknown", "Unknown")) {
                $HostIssues++
                $Severity = if ($Key -match "red") { "CRÍTICO" } else { "PRECAUCIÓN" }
                $Results += [PSCustomObject]@{
                    Estado   = $Severity
                    Tipo     = "Módulo Memoria"
                    Elemento = $VMHost.Name
                    Detalle  = "$($Mem.Name) -> Estado: $($Mem.Status.Label)"
                }
            }
        }

        if ($HostIssues -eq 0) {
            $Results += [PSCustomObject]@{
                Estado   = "OK"
                Tipo     = "Hardware ESXi"
                Elemento = $VMHost.Name
                Detalle  = "Todos los sensores físicos, almacenamiento y memoria reportan estado saludable."
            }
        }
    }

    return $Results
}

Export-ModuleMember -Function Get-ModuleMetadata, Invoke-ModuleAction
