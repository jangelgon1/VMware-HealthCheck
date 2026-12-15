function Get-ModuleMetadata {
    return [PSCustomObject]@{
        Title       = "Eventos y Failovers (48h)"
        Description = "Audita eventos de error, caídas de hosts, reinicios inesperados y failovers HA en las últimas 48 horas"
    }
}

function Invoke-ModuleAction {
    param (
        [Parameter(Mandatory = $true)]
        $VIServer
    )

    $Results = [System.Collections.Generic.List[PSCustomObject]]::new()

    # Acceder directamente a EventManager y hora actual mediante $VIServer.ExtensionData
    $ServiceInstance = $VIServer.ExtensionData
    if (-not $ServiceInstance -or -not $ServiceInstance.Content.EventManager) {
        $Results.Add([PSCustomObject]@{
            Estado   = "ERROR"
            Tipo     = "Eventos vCenter"
            Elemento = $VIServer.Name
            Detalle  = "No se pudo acceder a EventManager en vCenter."
        })
        return $Results
    }

    $EventMgr = Get-View -Server $VIServer -Id $ServiceInstance.Content.EventManager -ErrorAction SilentlyContinue
    $VcNow    = try { $ServiceInstance.CurrentTime() } catch { (Get-Date).ToUniversalTime() }
    $Start48h = $VcNow.AddHours(-48)

    # Configurar filtro en servidor para las últimas 48 horas (categorías error y warning)
    $FilterSpec = New-Object VMware.Vim.EventFilterSpec
    $FilterSpec.Time = New-Object VMware.Vim.EventFilterSpecByTime
    $FilterSpec.Time.BeginTime = $Start48h
    $FilterSpec.Time.EndTime   = $VcNow
    $FilterSpec.Category = @("error", "warning")

    $Collector = $null
    $CapturedEvents = [System.Collections.Generic.List[object]]::new()

    try {
        $CollectorMoRef = $EventMgr.CreateCollectorForEvents($FilterSpec)
        $Collector = Get-View -Server $VIServer -Id $CollectorMoRef -ErrorAction Stop
        $Collector.RewindCollector()

        while ($CapturedEvents.Count -lt 1000) {
            $Batch = $Collector.ReadNextEvents(200)
            if (-not $Batch -or $Batch.Count -eq 0) { break }
            foreach ($Ev in $Batch) {
                $CapturedEvents.Add($Ev)
            }
        }
    }
    catch {
        $Results.Add([PSCustomObject]@{
            Estado   = "ERROR"
            Tipo     = "Eventos vCenter"
            Elemento = $VIServer.Name
            Detalle  = "Error consultando el historial de eventos: $($_.Exception.Message)"
        })
        return $Results
    }
    finally {
        if ($Collector) {
            try { $Collector.DestroyCollector() } catch {}
        }
    }

    if ($CapturedEvents.Count -eq 0) {
        $Results.Add([PSCustomObject]@{
            Estado   = "OK"
            Tipo     = "Historial 48h"
            Elemento = $VIServer.Name
            Detalle  = "No se registraron eventos de error ni advertencias críticas en las últimas 48 horas."
        })
        return $Results
    }

    $CriticalPatterns = "Failover|RestartedOnAlternateHost|DasHostFailed|ConnectionLost|Disconnected|NotResponding|APD|PDL|LostAccess|PSOD|KernelPanic|Heartbeat"

    foreach ($Ev in ($CapturedEvents | Sort-Object CreatedTime -Descending)) {
        $EvTypeName  = $Ev.GetType().Name
        $Msg         = $Ev.FullFormattedMessage
        $IsError     = ($Ev.Severity -eq "error" -or $EvTypeName -match "Error|Failed|Lost")
        $IsHaOrCrash = ($EvTypeName -match $CriticalPatterns -or $Msg -match $CriticalPatterns)

        if (-not $IsError -and -not $IsHaOrCrash) {
            continue
        }

        $Estado = if ($EvTypeName -match "DasHostFailed|ConnectionLost|APD|PDL|Failover|RestartedOnAlternateHost" -or $IsError) {
            "CRÍTICO"
        } else {
            "PRECAUCIÓN"
        }

        $ObjetoAfectado = if ($Ev.Vm -and $Ev.Vm.Name) {
            "VM: $($Ev.Vm.Name)"
        } elseif ($Ev.Host -and $Ev.Host.Name) {
            "Host: $($Ev.Host.Name)"
        } elseif ($Ev.Ds -and $Ev.Ds.Name) {
            "Datastore: $($Ev.Ds.Name)"
        } elseif ($Ev.ComputeResource -and $Ev.ComputeResource.Name) {
            "Cluster: $($Ev.ComputeResource.Name)"
        } else {
            $VIServer.Name
        }

        $TipoEtiqueta = if ($EvTypeName -match "Failover|RestartedOnAlternateHost|DasHostFailed") {
            "HA Failover / Reinicio"
        } elseif ($EvTypeName -match "ConnectionLost|Disconnected|NotResponding") {
            "Caída / Desconexión Host"
        } elseif ($EvTypeName -match "APD|PDL|LostAccess|Storage") {
            "Error Almacenamiento"
        } else {
            "Error vSphere ($($EvTypeName -replace 'Event$',''))"
        }

        $FechaLocal = $Ev.CreatedTime.ToLocalTime().ToString("dd/MM/yyyy HH:mm:ss")
        $UserInfo   = if ([string]::IsNullOrWhiteSpace($Ev.UserName)) { "Sistema / HA" } else { $Ev.UserName }

        $Results.Add([PSCustomObject]@{
            Estado   = $Estado
            Tipo     = $TipoEtiqueta
            Elemento = $ObjetoAfectado
            Detalle  = "[$FechaLocal] $Msg (Usuario/Origen: $UserInfo)"
        })
    }

    if ($Results.Count -eq 0) {
        $Results.Add([PSCustomObject]@{
            Estado   = "OK"
            Tipo     = "Historial 48h"
            Elemento = $VIServer.Name
            Detalle  = "Se revisaron $($CapturedEvents.Count) eventos de advertencia; ninguno corresponde a errores críticos, caídas de host ni failovers HA."
        })
    }

    return $Results
}

Export-ModuleMember -Function Get-ModuleMetadata, Invoke-ModuleAction
