function Get-ModuleMetadata {
    return [PSCustomObject]@{
        Order       = 1
        ButtonText  = "1. Análisis de Estado y Logs"
        Description = "Verifica servicios ESXi, alarmas activas en rojo y errores recientes en vCenter/ESXi."
    }
}

function Invoke-ModuleAction {
    param ([Parameter(Mandatory = $true)]$VIServer)

    $Results = @()
    $StartTime = (Get-Date).AddHours(-24)

    # 1. Revisar Hosts ESXi y sus servicios críticos
    $VMHosts = Get-VMHost -Server $VIServer | Sort-Object Name
    foreach ($h in $VMHosts) {
        $SvcDown = @()
        if ($h.ConnectionState -eq "Connected") {
            $Services = Get-VMHostService -VMHost $h | Where-Object { $_.Key -in @("vpxa", "hostd", "ntpd") }
            foreach ($s in $Services) {
                if (-not $s.Running) { $SvcDown += $s.Key }
            }
        }

        $RedAlarms = ($h.ExtensionData.TriggeredAlarmState | Where-Object { $_.OverallStatus -eq "red" }).Count
        $Estado = if ($h.ConnectionState -ne "Connected") { "CRÍTICO (Desconectado)" }
                  elseif ($SvcDown.Count -gt 0 -or $RedAlarms -gt 0) { "ALERTA" }
                  else { "OK" }

        $Results += [PSCustomObject]@{
            Estado    = $Estado
            Tipo      = "Host ESXi"
            Elemento  = $h.Name
            Detalle   = "Conexión: $($h.ConnectionState) | Servicios Caídos: $(if($SvcDown){$SvcDown -join ','}else{'Ninguno'}) | Alarmas Rojas: $RedAlarms"
        }
    }

    # 2. Últimos errores críticos en logs/eventos de vCenter (últimas 24h)
    $Events = Get-VIEvent -Server $VIServer -Start $StartTime -Types Error -MaxSamples 30 -ErrorAction SilentlyContinue
    foreach ($ev in $Events) {
        $Results += [PSCustomObject]@{
            Estado    = "ERROR LOG"
            Tipo      = "Evento vCenter/ESXi"
            Elemento  = if ($ev.Host) { $ev.Host.Name } else { $VIServer.Name }
            Detalle   = "[$($ev.CreatedTime.ToString('dd/MM HH:mm'))] $($ev.FullFormattedMessage)"
        }
    }

    return $Results
}

Export-ModuleMember -Function Get-ModuleMetadata, Invoke-ModuleAction
