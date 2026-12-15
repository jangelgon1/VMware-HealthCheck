function Get-ModuleMetadata {
    return [PSCustomObject]@{
        Title       = "Clusters HA y DRS"
        Description = "Audita vSphere HA (Admission Control), DRS (automatización/umbrales) y reglas de afinidad"
    }
}

function Invoke-ModuleAction {
    param (
        [Parameter(Mandatory = $true)]
        $VIServer
    )

    $Results = [System.Collections.Generic.List[PSCustomObject]]::new()

    $ClusterViews = Get-View -Server $VIServer -ViewType ClusterComputeResource -Property Name, Configuration, Host -ErrorAction SilentlyContinue

    if (-not $ClusterViews) {
        $Results.Add([PSCustomObject]@{
            Estado   = "ALERTA"
            Tipo     = "Cluster vSphere"
            Elemento = "Entorno vSphere"
            Detalle  = "No se encontraron clústeres configurados en este vCenter."
        })
        return $Results
    }

    foreach ($Clu in ($ClusterViews | Sort-Object Name)) {
        $NumHosts = $Clu.Host.Count
        $DasCfg   = $Clu.Configuration.DasConfig
        $DrsCfg   = $Clu.Configuration.DrsConfig
        $Rules    = $Clu.Configuration.Rule

        # --- 1. AUDITORÍA DE vSPHERE HA (High Availability) ---
        if ($DasCfg.Enabled) {
            $AdmCtrl = if ($DasCfg.AdmissionControlEnabled) {
                $Policy = $DasCfg.AdmissionControlPolicy
                if ($Policy -is [VMware.Vim.ClusterFailoverHostAdmissionControlPolicy]) {
                    $FHosts = ($Policy.FailoverHosts | ForEach-Object { (Get-View -Server $VIServer -Id $_ -Property Name -ErrorAction SilentlyContinue).Name }) -join ", "
                    "Habilitado (Hosts dedicados: $FHosts)"
                }
                elseif ($Policy -is [VMware.Vim.ClusterFailoverResourcesAdmissionControlPolicy]) {
                    "Habilitado (Reserva CPU: $($Policy.CpuFailoverResourcesPercent)% / RAM: $($Policy.MemoryFailoverResourcesPercent)%)"
                }
                elseif ($Policy -is [VMware.Vim.ClusterFailoverLevelAdmissionControlPolicy]) {
                    "Habilitado (Tolera $($Policy.FailoverLevel) host(s) caído(s))"
                }
                else {
                    "Habilitado"
                }
            } else {
                "DESHABILITADO (Riesgo de falta de recursos en failover)"
            }

            $HostMon = if ($DasCfg.HostMonitoring -eq "enabled") { "Activo" } else { "Deshabilitado" }
            $VmMon   = $DasCfg.VmMonitoring

            $EstadoHa = if (-not $DasCfg.AdmissionControlEnabled -or $DasCfg.HostMonitoring -ne "enabled") {
                "PRECAUCIÓN"
            } elseif ($NumHosts -lt 2) {
                "CRÍTICO"
            } else {
                "OK"
            }

            $Results.Add([PSCustomObject]@{
                Estado   = $EstadoHa
                Tipo     = "vSphere HA"
                Elemento = "$($Clu.Name) ($NumHosts hosts)"
                Detalle  = "HA: Habilitado | Host Monitoring: $HostMon | VM Monitoring: $VmMon | Admission Control: $AdmCtrl"
            })
        }
        else {
            $Results.Add([PSCustomObject]@{
                Estado   = "CRÍTICO"
                Tipo     = "vSphere HA"
                Elemento = "$($Clu.Name) ($NumHosts hosts)"
                Detalle  = "vSphere HA está DESHABILITADO en este clúster. Las VMs no se reiniciarán automáticamente ante caída de host."
            })
        }

        # --- 2. AUDITORÍA DE vSPHERE DRS ---
        if ($DrsCfg.Enabled) {
            $Behavior = switch ($DrsCfg.DefaultVmBehavior) {
                "fullyAutomated"     { "Totalmente Automatizado" }
                "partiallyAutomated" { "Parcialmente Automatizado" }
                "manual"             { "Manual" }
                default              { $DrsCfg.DefaultVmBehavior }
            }

            # VmotionRate: 1 (Más agresivo) a 5 (Más conservador)
            $Threshold = $DrsCfg.VmotionRate

            $EstadoDrs = if ($DrsCfg.DefaultVmBehavior -eq "manual") {
                "PRECAUCIÓN"
            } else {
                "OK"
            }

            $Results.Add([PSCustomObject]@{
                Estado   = $EstadoDrs
                Tipo     = "vSphere DRS"
                Elemento = $Clu.Name
                Detalle  = "DRS: Habilitado | Modo: $Behavior | Umbral Migración: Nivel $Threshold (1=Agresivo, 5=Conservador)"
            })
        }
        else {
            $Results.Add([PSCustomObject]@{
                Estado   = "PRECAUCIÓN"
                Tipo     = "vSphere DRS"
                Elemento = $Clu.Name
                Detalle  = "vSphere DRS está DESHABILITADO (sin balanceo automático de cargas ni soporte para modo mantenimiento automático)."
            })
        }

        # --- 3. REGLAS DE AFINIDAD / ANTIAFINIDAD (DRS Rules) ---
        if ($Rules -and $Rules.Count -gt 0) {
            $ReglasResumen = @()
            $ReglasDeshabilitadas = 0

            foreach ($R in ($Rules | Sort-Object Name)) {
                $TipoRegla = if ($R -is [VMware.Vim.ClusterAntiAffinityRuleSpec]) {
                    "Separar VMs (Anti-Afinidad)"
                } elseif ($R -is [VMware.Vim.ClusterAffinityRuleSpec]) {
                    "Juntar VMs (Afinidad)"
                } elseif ($R -is [VMware.Vim.ClusterVmHostRuleInfo]) {
                    if ($R.Mandatory) { "VM-Host Obligatoria" } else { "VM-Host Preferente" }
                } else {
                    $R.GetType().Name
                }

                $StRegla = if ($R.Enabled) { "Activa" } else { $ReglasDeshabilitadas++; "DESHABILITADA" }
                $ReglasResumen += "$($R.Name) [$TipoRegla - $StRegla]"
            }

            $EstadoReglas = if ($ReglasDeshabilitadas -gt 0) { "PRECAUCIÓN" } else { "OK" }

            $Results.Add([PSCustomObject]@{
                Estado   = $EstadoReglas
                Tipo     = "Reglas Afinidad DRS"
                Elemento = $Clu.Name
                Detalle  = "Total reglas ($($Rules.Count)): $($ReglasResumen -join ' | ')"
            })
        }
        else {
            $Results.Add([PSCustomObject]@{
                Estado   = "OK"
                Tipo     = "Reglas Afinidad DRS"
                Elemento = $Clu.Name
                Detalle  = "Sin reglas de afinidad o antiafinidad configuradas."
            })
        }
    }

    return $Results
}

Export-ModuleMember -Function Get-ModuleMetadata, Invoke-ModuleAction
