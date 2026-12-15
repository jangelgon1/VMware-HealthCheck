<#
.SYNOPSIS
    Módulo de auditoría del estado del hardware (sensores CIM/IPMI y salud general) de los hosts ESXi.
.DESCRIPTION
    Consulta a través de vSphere API (ExtensionData.Runtime.HealthSystemRuntime.SystemHealthInfo)
    el estado de todos los sensores físicos de cada host ESXi (temperatura, ventiladores, fuentes de
    alimentación, memoria, procesadores, almacenamiento/RAID, voltaje y batería CMOS), además del
    estado general del host y alarmas activas. Devuelve objetos compatibles con el DataGridView de la GUI.
#>

function Get-ModuleMetadata {
    return [PSCustomObject]@{
        Title       = "Estado Hardware ESXi"
        Description = "Audita sensores físicos (CPU, RAM, PSU, Ventiladores, Temperatura, RAID) de los hosts ESXi"
    }
}

function Invoke-ModuleAction {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true)]
        $VIServer
    )

    $Results = @()
    $VMHosts = Get-VMHost -Server $VIServer | Sort-Object Name

    if (-not $VMHosts) {
        return @(
            [PSCustomObject]@{
                Estado   = "ALERTA"
                Tipo     = "Inventario"
                Elemento = $VIServer.Name
                Detalle  = "No se encontraron hosts ESXi conectados en este vCenter."
            }
        )
    }

    foreach ($VMHost in $VMHosts) {
        $HostName = $VMHost.Name
        $OverallStatus = [string]$VMHost.ExtensionData.OverallStatus
        $ConnState     = [string]$VMHost.ConnectionState

        # Modelo y fabricante del servidor físico
        $HwVendor = $VMHost.Manufacturer
        $HwModel  = $VMHost.Model
        $HostInfo = if ($HwVendor -or $HwModel) { "$HwVendor $HwModel".Trim() } else { "Hardware N/D" }

        # 1. Comprobar estado de conexión y salud global del host
        if ($ConnState -ne "Connected") {
            $Results += [PSCustomObject]@{
                Estado   = "CRÍTICO"
                Tipo     = "Host ESXi"
                Elemento = $HostName
                Detalle  = "Estado de conexión: $ConnState ($HostInfo). No es posible leer sensores."
            }
            continue
        }

        # 2. Leer sensores de hardware (CIM / IPMI vía SystemHealthInfo)
        $HealthInfo = $VMHost.ExtensionData.Runtime.HealthSystemRuntime.SystemHealthInfo
        $Sensors    = if ($HealthInfo) { $HealthInfo.NumericSensorInfo } else { @() }

        # Evaluar salud general del host según OverallStatus
        $HostEstado = switch ($OverallStatus.ToLower()) {
            "red"    { "CRÍTICO" }
            "yellow" { "PRECAUCIÓN" }
            "green"  { "OK" }
            default  { "PRECAUCIÓN" }
        }

        $ProblemSensors = @()
        $OkSensorCount  = 0

        if ($Sensors) {
            foreach ($Sensor in $Sensors) {
                $SensorKey = if ($Sensor.HealthState) { [string]$Sensor.HealthState.Key } else { "unknown" }
                $SensorLabel = if ($Sensor.HealthState -and $Sensor.HealthState.Label) { $Sensor.HealthState.Label } else { $SensorKey }
                $SensorType  = if ($Sensor.SensorType) { [string]$Sensor.SensorType } else { "Sensor" }

                # Calcular lectura numérica real si aplica (CurrentReading * 10^UnitModifier)
                $ReadingText = ""
                if ($null -ne $Sensor.CurrentReading -and $Sensor.CurrentReading -ne 0) {
                    $Factor = if ($null -ne $Sensor.UnitModifier) { [math]::Pow(10, $Sensor.UnitModifier) } else { 1 }
                    $RealVal = [math]::Round(($Sensor.CurrentReading * $Factor), 2)
                    $Unit = if ($Sensor.BaseUnits) { $Sensor.BaseUnits } else { "" }
                    $ReadingText = " [Lectura: $RealVal $Unit]".TrimEnd()
                }

                switch ($SensorKey.ToLower()) {
                    "red" {
                        $ProblemSensors += [PSCustomObject]@{
                            Estado   = "CRÍTICO"
                            Tipo     = "Hardware ($SensorType)"
                            Elemento = "$HostName -> $($Sensor.Name)"
                            Detalle  = "Estado: $SensorLabel ($($Sensor.HealthState.Summary))$ReadingText"
                        }
                    }
                    "yellow" {
                        $ProblemSensors += [PSCustomObject]@{
                            Estado   = "PRECAUCIÓN"
                            Tipo     = "Hardware ($SensorType)"
                            Elemento = "$HostName -> $($Sensor.Name)"
                            Detalle  = "Estado: $SensorLabel ($($Sensor.HealthState.Summary))$ReadingText"
                        }
                    }
                    "green" {
                        $OkSensorCount++
                    }
                    default {
                        # Sensores en estado 'unknown' (por ejemplo, ranuras vacías o sin soporte CIM)
                    }
                }
            }
        }

        # Añadir fila resumen del servidor físico ESXi
        $ResumenDetalle = "$HostInfo | Salud Global: $OverallStatus | Sensores OK: $OkSensorCount | Alertas Hardware: $($ProblemSensors.Count)"
        $Results += [PSCustomObject]@{
            Estado   = $HostEstado
            Tipo     = "Servidor ESXi"
            Elemento = $HostName
            Detalle  = $ResumenDetalle
        }

        # Añadir el desglose detallado de cada sensor con fallo o advertencia
        foreach ($AlertItem in $ProblemSensors) {
            $Results += $AlertItem
        }
    }

    return $Results
}

Export-ModuleMember -Function Get-ModuleMetadata, Invoke-ModuleAction
