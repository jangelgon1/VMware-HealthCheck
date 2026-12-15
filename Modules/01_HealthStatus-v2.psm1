# ==============================================================================
# MÓDULO: 01_HealthStatus.psm1
# DESCRIPCIÓN: Auditoría de Salud Global de vCenter Server, Clusters y Hosts ESXi
# ==============================================================================

function Get-ModuleMetadata {
    return [PSCustomObject]@{
        Title       = "Estado de Salud Global"
        Description = "Verifica salud del servidor vCenter (alarmas, eventos, clusters) y hosts ESXi."
    }
}

function Invoke-ModuleAction {
    param (
        [Parameter(Mandatory = $true)]
        $VIServer
    )

    $Results = @()
    $StartTime = (Get-Date).AddHours(-24)

    # --------------------------------------------------------------------------
    # 1. AUDITORÍA DE SALUD DEL PROPIO VCENTER SERVER (RootFolder / ServiceInstance)
    # --------------------------------------------------------------------------
    try {
        $ServiceInstance = Get-View -Id "ServiceInstance" -Server $VIServer -ErrorAction Stop
        $AboutInfo       = $ServiceInstance.Content.About
        $VCVersion       = "$($AboutInfo.FullName) (Build $($AboutInfo.Build))"
        $RootFolder      = Get-View -Id $ServiceInstance.Content.RootFolder -Server $VIServer -ErrorAction Stop

        # Alarmas activas a nivel de vCenter / Datacenter / Cluster
        $VCTriggeredAlarms = @($RootFolder.TriggeredAlarmState)
        $VCRedAlarms       = @($VCTriggeredAlarms | Where-Object { $_.OverallStatus -eq "red" })
        $VCYellowAlarms    = @($VCTriggeredAlarms | Where-Object { $_.OverallStatus -eq "yellow" })

        $RedNames = @()
        foreach ($Al in $VCRedAlarms) {
            try {
                $AlView = Get-View -Id $Al.Alarm -Server $VIServer -ErrorAction SilentlyContinue
                if ($AlView) { $RedNames += $AlView.Info.Name }
            } catch {}
        }

        $YellowNames = @()
        foreach ($Al in $VCYellowAlarms) {
            try {
                $AlView = Get-View -Id $Al.Alarm -Server $VIServer -ErrorAction SilentlyContinue
                if ($AlView) { $YellowNames += $AlView.Info.Name }
            } catch {}
        }

        # Errores críticos recientes en vCenter (últimas 24h) usando EventManager directo
        $VCErrorsCount = 0
        try {
            $EventMgr = Get-View -Id $ServiceInstance.Content.EventManager -Server $VIServer -ErrorAction Stop
            $FilterSpec = New-Object VMware.Vim.EventFilterSpec
            $FilterSpec.Time = New-Object VMware.Vim.EventFilterSpecByTime
            $FilterSpec.Time.BeginTime = $StartTime.ToUniversalTime()
            $FilterSpec.Category = @("error")
            $RecentErrors = @($EventMgr.QueryEvents($FilterSpec))
            $VCErrorsCount = $RecentErrors.Count
        }
        catch {
            $VCErrorsCount = 0
        }

        $VCStatus = "OK"
        if ($VCRedAlarms.Count -gt 0) {
            $VCStatus = "CRÍTICO"
        }
        elseif ($VCYellowAlarms.Count -gt 0 -or $VCErrorsCount -gt 0) {
            $VCStatus = "PRECAUCIÓN"
        }

        $RedDetail    = if ($RedNames.Count -gt 0) { " ($($RedNames -join ', '))" } else { "" }
        $YellowDetail = if ($YellowNames.Count -gt 0) { " ($($YellowNames -join ', '))" } else { "" }

        $Results += [PSCustomObject]@{
            Estado   = $VCStatus
            Tipo     = "vCenter Server"
            Elemento = $VIServer.Name
            Detalle  = "Versión: $VCVersion | Alarmas Rojas: $($VCRedAlarms.Count)$RedDetail | Alarmas Amarillas: $($VCYellowAlarms.Count)$YellowDetail | Errores 24h: $VCErrorsCount"
        }
    }
    catch {
        $Results += [PSCustomObject]@{
            Estado   = "CRÍTICO"
            Tipo     = "vCenter Server"
            Elemento = $VIServer.Name
            Detalle  = "Error consultando estado de salud de vCenter: $_"
        }
    }

    # --------------------------------------------------------------------------
    # 2. AUDITORÍA DE CLUSTERS (HA / DRS / ESTADO GENERAL)
    # --------------------------------------------------------------------------
    $Clusters = Get-Cluster -Server $VIServer -ErrorAction SilentlyContinue
    foreach ($Cl in $Clusters) {
        $ClOverall = [string]$Cl.ExtensionData.OverallStatus
        $ClState = switch ($ClOverall) {
            "red"    { "CRÍTICO" }
            "yellow" { "PRECAUCIÓN" }
            default  { "OK" }
        }
        $HAInfo  = if ($Cl.HAEnabled) { "HA: Activo" } else { "HA: Desactivado" }
        $DRSInfo = if ($Cl.DrsEnabled) { "DRS: Activo ($($Cl.DrsAutomationLevel))" } else { "DRS: Desactivado" }

        if (-not $Cl.HAEnabled -and $ClState -eq "OK") {
            $ClState = "PRECAUCIÓN"
        }

        $Results += [PSCustomObject]@{
            Estado   = $ClState
            Tipo     = "Cluster"
            Elemento = $Cl.Name
            Detalle  = "Salud: $ClOverall | $HAInfo | $DRSInfo"
        }
    }

    # --------------------------------------------------------------------------
    # 3. AUDITORÍA DE HOSTS ESXI (CONEXIÓN, SERVICIOS CRÍTICOS Y ALARMAS)
    # --------------------------------------------------------------------------
    $VMHosts = Get-VMHost -Server $VIServer | Sort-Object Name
    foreach ($VMHost in $VMHosts) {
        $ConnState = [string]$VMHost.ConnectionState
        $Overall   = [string]$VMHost.ExtensionData.OverallStatus

        $CriticalSvcKeys = @("vpxa", "hostd", "ntpd")
        $Services = Get-VMHostService -VMHost $VMHost -ErrorAction SilentlyContinue | Where-Object { $CriticalSvcKeys -contains $_.Key }
        $StoppedSvcs = @($Services | Where-Object { -not $_.Running } | Select-Object -ExpandProperty Key)

        $HostRedAlarms    = @($VMHost.ExtensionData.TriggeredAlarmState | Where-Object { $_.OverallStatus -eq "red" })
        $HostYellowAlarms = @($VMHost.ExtensionData.TriggeredAlarmState | Where-Object { $_.OverallStatus -eq "yellow" })

        $HostStatus = "OK"
        if ($ConnState -ne "Connected" -or $Overall -eq "red" -or $HostRedAlarms.Count -gt 0 -or ($StoppedSvcs -contains "vpxa") -or ($StoppedSvcs -contains "hostd")) {
            $HostStatus = "CRÍTICO"
        }
        elseif ($Overall -eq "yellow" -or $HostYellowAlarms.Count -gt 0 -or $StoppedSvcs.Count -gt 0) {
            $HostStatus = "PRECAUCIÓN"
        }

        $SvcText = if ($StoppedSvcs.Count -gt 0) { $StoppedSvcs -join ", " } else { "Ninguno" }

        $Results += [PSCustomObject]@{
            Estado   = $HostStatus
            Tipo     = "Host ESXi"
            Elemento = $VMHost.Name
            Detalle  = "Conexión: $ConnState | Servicios Caídos: $SvcText | Alarmas Rojas: $($HostRedAlarms.Count) | Amarillas: $($HostYellowAlarms.Count)"
        }
    }

    return $Results
}

Export-ModuleMember -Function Get-ModuleMetadata, Invoke-ModuleAction
