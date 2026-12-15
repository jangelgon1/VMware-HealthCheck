function Get-ModuleMetadata {
    return [PSCustomObject]@{
        Title       = "NTP y Servicios ESXi"
        Description = "Audita servidores NTP, desfase horario (Drift) y estado de servicios (NTPd, SSH, Shell)"
    }
}

function Invoke-ModuleAction {
    param (
        [Parameter(Mandatory = $true)]
        $VIServer
    )

    $Results = [System.Collections.Generic.List[PSCustomObject]]::new()

    # Obtener hora de referencia del vCenter directamente desde ExtensionData (sin -ViewType ServiceInstance)
    $VcTime = try {
        $VIServer.ExtensionData.CurrentTime()
    } catch {
        (Get-Date).ToUniversalTime()
    }

    # Incluir ConfigManager en -Property para leer DateTimeSystem sin errores
    $HostViews = Get-View -Server $VIServer -ViewType HostSystem -Property Name, Runtime.ConnectionState, Config.DateTimeInfo, Config.Service, ConfigManager -ErrorAction SilentlyContinue

    if (-not $HostViews) {
        $Results.Add([PSCustomObject]@{
            Estado   = "ALERTA"
            Tipo     = "NTP / Servicios"
            Elemento = "Entorno vSphere"
            Detalle  = "No se encontraron hosts ESXi accesibles."
        })
        return $Results
    }

    foreach ($Esx in ($HostViews | Sort-Object Name)) {
        if ($Esx.Runtime.ConnectionState -ne "connected") {
            $Results.Add([PSCustomObject]@{
                Estado   = "CRÍTICO"
                Tipo     = "Host Desconectado"
                Elemento = $Esx.Name
                Detalle  = "No se puede auditar NTP ni servicios porque el host está en estado: $($Esx.Runtime.ConnectionState)"
            })
            continue
        }

        # --- 1. AUDITORÍA DE SINCRONIZACIÓN NTP Y DESFASE HORARIO (DRIFT) ---
        $EsxUtcNow = $null
        if ($Esx.ConfigManager -and $Esx.ConfigManager.DateTimeSystem) {
            $DateTimeMgr = Get-View -Server $VIServer -Id $Esx.ConfigManager.DateTimeSystem -ErrorAction SilentlyContinue
            if ($DateTimeMgr) {
                $EsxUtcNow = $DateTimeMgr.QueryDateTime()
            }
        }
        
        $NtpServers = $Esx.Config.DateTimeInfo.NtpConfig.Server
        $NtpStr     = if ($NtpServers -and $NtpServers.Count -gt 0) { $NtpServers -join ", " } else { "NINGUNO" }

        $NtpService = $Esx.Config.Service.Service | Where-Object { $_.Key -eq "ntpd" }
        $NtpRunning = if ($NtpService) { $NtpService.Running } else { $false }
        $NtpPolicy  = if ($NtpService) { $NtpService.Policy } else { "Desconocida" }

        $DriftSec = if ($EsxUtcNow) {
            [math]::Round([math]::Abs(($EsxUtcNow - $VcTime).TotalSeconds), 2)
        } else {
            -1
        }

        $EstadoNtp = if (-not $NtpRunning -or $NtpStr -eq "NINGUNO" -or $DriftSec -gt 5) {
            "CRÍTICO"
        }
        elseif ($NtpPolicy -ne "on" -or $DriftSec -gt 1) {
            "PRECAUCIÓN"
        }
        else {
            "OK"
        }

        $DriftTxt = if ($DriftSec -ge 0) { "${DriftSec}s respecto a vCenter" } else { "No medido" }
        $NtpStTxt = if ($NtpRunning) { "Ejecutándose" } else { "DETENIDO" }

        $Results.Add([PSCustomObject]@{
            Estado   = $EstadoNtp
            Tipo     = "Sincronización NTP"
            Elemento = $Esx.Name
            Detalle  = "Servicio NTPd: $NtpStTxt (Política: $NtpPolicy) | Desfase: $DriftTxt | Servidores: [$NtpStr]"
        })

        # --- 2. AUDITORÍA DE SERVICIOS DE ACCESO Y GESTIÓN (SSH, ESXi Shell, DCUI) ---
        $ServiciosClave = @{
            "TSM-SSH" = "SSH"
            "TSM"     = "ESXi Shell"
            "DCUI"    = "DCUI"
        }

        $ServiciosActivos = @()
        $DetalleServicios = @()

        foreach ($Key in @("TSM-SSH", "TSM", "DCUI")) {
            $Svc = $Esx.Config.Service.Service | Where-Object { $_.Key -eq $Key }
            if ($Svc) {
                $NombreCorto = $ServiciosClave[$Key]
                $Est = if ($Svc.Running) { "ACTIVO" } else { "Detenido" }
                $DetalleServicios += "${NombreCorto}: $Est (Inicio: $($Svc.Policy))"

                if ($Svc.Running -and $Key -in @("TSM-SSH", "TSM")) {
                    $ServiciosActivos += $NombreCorto
                }
            }
        }

        $EstadoSvc = if ($ServiciosActivos.Count -gt 0) { "PRECAUCIÓN" } else { "OK" }
        $AvisoHardening = if ($ServiciosActivos.Count -gt 0) {
            " [ALERTA SEGURIDAD: $($ServiciosActivos -join ' y ') habilitado(s)]"
        } else {
            ""
        }

        $Results.Add([PSCustomObject]@{
            Estado   = $EstadoSvc
            Tipo     = "Servicios Críticos"
            Elemento = $Esx.Name
            Detalle  = "$($DetalleServicios -join ' | ')$AvisoHardening"
        })
    }

    return $Results
}

Export-ModuleMember -Function Get-ModuleMetadata, Invoke-ModuleAction
