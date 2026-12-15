function Get-ModuleMetadata {
    return [PSCustomObject]@{
        Title       = "Redes y PortGroups"
        Description = "Audita uplinks físicos (vmnic), vSwitches, Distributed Switches y VLANs por host ESXi"
    }
}

function Invoke-ModuleAction {
    param (
        [Parameter(Mandatory = $true)]
        $VIServer
    )

    $Results = [System.Collections.Generic.List[PSCustomObject]]::new()

    # 1. Mapear Distributed PortGroups (vDS) para resolver rápidamente sus nombres y VLANs
    $DvsPgMap = @{}
    $DvsViews = Get-View -Server $VIServer -ViewType DistributedVirtualPortgroup -Property Name, Key, Config.DefaultPortConfig, Config.DistributedVirtualSwitch -ErrorAction SilentlyContinue
    $DvsNameMap = @{}
    $DvsSwitches = Get-View -Server $VIServer -ViewType DistributedVirtualSwitch -Property Name -ErrorAction SilentlyContinue
    foreach ($Sw in $DvsSwitches) {
        $DvsNameMap[$Sw.MoRef.ToString()] = $Sw.Name
    }

    foreach ($Pg in $DvsViews) {
        $VlanSpec = $Pg.Config.DefaultPortConfig.Vlan
        $VlanStr = if ($VlanSpec -is [VMware.Vim.VmwareDistributedVirtualSwitchTrunkVlanSpec]) {
            "Trunk (" + (($VlanSpec.VlanId | ForEach-Object { "$($_.Start)-$($_.End)" }) -join ",") + ")"
        } elseif ($VlanSpec -is [VMware.Vim.VmwareDistributedVirtualSwitchPvlanSpec]) {
            "PVLAN $($VlanSpec.PvlanId)"
        } elseif ($null -ne $VlanSpec.VlanId) {
            "VLAN $($VlanSpec.VlanId)"
        } else {
            "VLAN 0"
        }

        $SwName = $DvsNameMap[$Pg.Config.DistributedVirtualSwitch.ToString()]
        $DvsPgMap[$Pg.Key] = [PSCustomObject]@{
            Name   = $Pg.Name
            Vlan   = $VlanStr
            Switch = $SwName
        }
    }

    # 2. Consultar configuración de red de todos los hosts ESXi
    $HostViews = Get-View -Server $VIServer -ViewType HostSystem -Property Name, Runtime.ConnectionState, Config.Network -ErrorAction SilentlyContinue

    if (-not $HostViews) {
        $Results.Add([PSCustomObject]@{
            Estado   = "ALERTA"
            Tipo     = "Red ESXi"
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
                Detalle  = "No se puede auditar la red porque el host está en estado: $($Esx.Runtime.ConnectionState)"
            })
            continue
        }

        $NetCfg = $Esx.Config.Network

        # --- A. AUDITORÍA DE UPLINKS FÍSICOS (vmnic) ---
        $PnicMap = @{}
        $DownNics = @()
        $UpNicsSummary = @()

        foreach ($Pnic in ($NetCfg.Pnic | Sort-Object Device)) {
            $PnicMap[$Pnic.Key] = $Pnic
            if ($null -eq $Pnic.LinkSpeed) {
                $DownNics += $Pnic.Device
            } else {
                $SpeedGbps = [math]::Round($Pnic.LinkSpeed.SpeedMb / 1000, 1)
                $UpNicsSummary += "$($Pnic.Device) (${SpeedGbps}Gb $($Pnic.LinkSpeed.Duplex))"
            }
        }

        $EstadoUplinks = if ($UpNicsSummary.Count -eq 0) {
            "CRÍTICO"
        } elseif ($DownNics.Count -gt 0) {
            "PRECAUCIÓN"
        } else {
            "OK"
        }

        $DetalleUplinks = "Activos ($($UpNicsSummary.Count)): $($UpNicsSummary -join ', ')"
        if ($DownNics.Count -gt 0) {
            $DetalleUplinks += " | CAÍDOS ($($DownNics.Count)): $($DownNics -join ', ')"
        }

        $Results.Add([PSCustomObject]@{
            Estado   = $EstadoUplinks
            Tipo     = "Uplinks Físicos"
            Elemento = $Esx.Name
            Detalle  = $DetalleUplinks
        })

        # --- B. AUDITORÍA DE vSWITCHES ESTÁNDAR Y SUS PORTGROUPS ---
        foreach ($Vss in ($NetCfg.Vswitch | Sort-Object Name)) {
            $VssNics = @()
            foreach ($NicKey in $Vss.Pnic) {
                if ($PnicMap.ContainsKey($NicKey)) {
                    $Dev = $PnicMap[$NicKey].Device
                    $St  = if ($null -ne $PnicMap[$NicKey].LinkSpeed) { "UP" } else { "DOWN" }
                    $VssNics += "$Dev($St)"
                }
            }

            $PgsEnVss = $NetCfg.Portgroup | Where-Object { $_.Vswitch -eq $Vss.Key } | ForEach-Object {
                "$($_.Spec.Name) [VLAN $($_.Spec.VlanId)]"
            }

            $EstadoVss = if ($VssNics -match "DOWN" -or $VssNics.Count -eq 0) { "PRECAUCIÓN" } else { "OK" }
            $UplinksTxt = if ($VssNics.Count -gt 0) { $VssNics -join ", " } else { "Sin uplinks físicos (Interno)" }
            $PgsTxt = if ($PgsEnVss) { $PgsEnVss -join " | " } else { "Sin PortGroups" }

            $Results.Add([PSCustomObject]@{
                Estado   = $EstadoVss
                Tipo     = "vSwitch ($($Vss.Name))"
                Elemento = $Esx.Name
                Detalle  = "Uplinks: $UplinksTxt || PortGroups: $PgsTxt"
            })
        }

        # --- C. AUDITORÍA DE DISTRIBUTED SWITCHES (vDS) CONECTADOS AL HOST ---
        if ($NetCfg.ProxySwitch) {
            foreach ($Proxy in $NetCfg.ProxySwitch) {
                $VdsNics = @()
                foreach ($NicKey in $Proxy.Pnic) {
                    if ($PnicMap.ContainsKey($NicKey)) {
                        $Dev = $PnicMap[$NicKey].Device
                        $St  = if ($null -ne $PnicMap[$NicKey].LinkSpeed) { "UP" } else { "DOWN" }
                        $VdsNics += "$Dev($St)"
                    }
                }

                # Filtrar los PortGroups de este vDS específico
                $PgsEnVds = $DvsPgMap.Values | Where-Object { $_.Switch -eq $Proxy.DvsName } | Sort-Object Name | ForEach-Object {
                    "$($_.Name) [$($_.Vlan)]"
                }

                $EstadoVds = if ($VdsNics -match "DOWN" -or $VdsNics.Count -eq 0) { "PRECAUCIÓN" } else { "OK" }
                $UplinksTxt = if ($VdsNics.Count -gt 0) { $VdsNics -join ", " } else { "Sin uplinks" }
                $PgsTxt = if ($PgsEnVds) { $PgsEnVds -join " | " } else { "Sin PortGroups" }

                $Results.Add([PSCustomObject]@{
                    Estado   = $EstadoVds
                    Tipo     = "vDS ($($Proxy.DvsName))"
                    Elemento = $Esx.Name
                    Detalle  = "Uplinks: $UplinksTxt || PortGroups: $PgsTxt"
                })
            }
        }
    }

    return $Results
}

Export-ModuleMember -Function Get-ModuleMetadata, Invoke-ModuleAction
