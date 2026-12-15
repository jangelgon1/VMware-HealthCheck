function Get-ModuleMetadata {
    return [PSCustomObject]@{
        Title       = "Storage y Multipathing"
        Description = "Audita HBAs (FC/iSCSI), estado de rutas activas/muertas (Paths) y políticas PSP por host"
    }
}

function Invoke-ModuleAction {
    param (
        [Parameter(Mandatory = $true)]
        $VIServer
    )

    $Results = [System.Collections.Generic.List[PSCustomObject]]::new()

    # Mapear nombres legibles de Datastores VMFS por su Extent DiskName (naa.xxx / eui.xxx)
    $DiskToDsMap = @{}
    $DsViews = Get-View -Server $VIServer -ViewType Datastore -Property Name, Info -ErrorAction SilentlyContinue
    foreach ($Ds in $DsViews) {
        if ($Ds.Info -is [VMware.Vim.VmfsDatastoreInfo]) {
            foreach ($Ext in $Ds.Info.Vmfs.Extent) {
                $DiskToDsMap[$Ext.DiskName] = $Ds.Name
            }
        }
    }

    # Consultar topología de almacenamiento de todos los hosts ESXi
    $HostViews = Get-View -Server $VIServer -ViewType HostSystem -Property Name, Runtime.ConnectionState, Config.StorageDevice -ErrorAction SilentlyContinue

    if (-not $HostViews) {
        $Results.Add([PSCustomObject]@{
            Estado   = "ALERTA"
            Tipo     = "Storage ESXi"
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
                Detalle  = "No se puede auditar el almacenamiento porque el host está en estado: $($Esx.Runtime.ConnectionState)"
            })
            continue
        }

        $StorageCfg = $Esx.Config.StorageDevice
        if (-not $StorageCfg) { continue }

        # --- 1. AUDITORÍA DE ADAPTADORES HBA (Fibre Channel / iSCSI) ---
        $HbaSummary = @()
        $HbaError   = $false

        foreach ($Hba in ($StorageCfg.HostBusAdapter | Sort-Object Device)) {
            if ($Hba -is [VMware.Vim.HostFibreChannelHba]) {
                $Wwpn = ("{0:X16}" -f $Hba.PortWorldWideName) -replace '(..)(?!$)', '$1:'
                $St   = $Hba.Status
                if ($St -ne "online") { $HbaError = $true }
                $HbaSummary += "$($Hba.Device) [FC | $St | WWPN: $Wwpn]"
            }
            elseif ($Hba -is [VMware.Vim.HostInternetScsiHba]) {
                $Iqn = $Hba.IScsiName
                $St  = $Hba.Status
                if ($St -ne "online") { $HbaError = $true }
                $HbaSummary += "$($Hba.Device) [iSCSI | $St | IQN: $Iqn]"
            }
        }

        $EstadoHba = if ($HbaSummary.Count -eq 0) {
            "PRECAUCIÓN"
        } elseif ($HbaError) {
            "CRÍTICO"
        } else {
            "OK"
        }

        $DetalleHba = if ($HbaSummary.Count -gt 0) {
            $HbaSummary -join " || "
        } else {
            "Sin adaptadores Fibre Channel o iSCSI configurados (solo almacenamiento local/NFS)."
        }

        $Results.Add([PSCustomObject]@{
            Estado   = $EstadoHba
            Tipo     = "Adaptadores HBA"
            Elemento = $Esx.Name
            Detalle  = $DetalleHba
        })

        # --- 2. AUDITORÍA DE RUTAS MULTIPATHING (NMP) POR LUN / DISPOSITIVO ---
        $MultipathInfo = $StorageCfg.MultipathInfo
        if (-not $MultipathInfo -or -not $MultipathInfo.Lun) { continue }

        # Mapear Key de ScsiLun -> CanonicalName (naa.xxx) y DisplayName
        $LunDetails = @{}
        foreach ($ScsiLun in $StorageCfg.ScsiLun) {
            $LunDetails[$ScsiLun.Key] = [PSCustomObject]@{
                CanonicalName = $ScsiLun.CanonicalName
                DisplayName   = $ScsiLun.DisplayName
                DeviceType    = $ScsiLun.DeviceType
            }
        }

        $TotalLuns        = 0
        $LunsConRutasMuertas = @()
        $LunsRutaUnica    = @()
        $PoliticasUsadas  = @{}

        foreach ($MpLun in $MultipathInfo.Lun) {
            $Info = $LunDetails[$MpLun.Lun]
            # Filtrar únicamente discos de bloque (ignorar CD-ROM o dispositivos internos sin NAA/EUI)
            if (-not $Info -or $Info.DeviceType -ne "disk") { continue }
            if ($Info.CanonicalName -notmatch "^(naa\.|eui\.)") { continue }

            $TotalLuns++
            $NombreLegible = if ($DiskToDsMap.ContainsKey($Info.CanonicalName)) {
                "$($DiskToDsMap[$Info.CanonicalName]) ($($Info.CanonicalName))"
            } else {
                "$($Info.DisplayName) ($($Info.CanonicalName))"
            }

            $Policy = $MpLun.Policy.Policy -replace "^VMW_PSP_", ""
            if (-not $PoliticasUsadas.ContainsKey($Policy)) { $PoliticasUsadas[$Policy] = 0 }
            $PoliticasUsadas[$Policy]++

            $TotalPaths  = $MpLun.Path.Count
            $ActivePaths = ($MpLun.Path | Where-Object { $_.State -eq "active" }).Count
            $StandbyPaths = ($MpLun.Path | Where-Object { $_.State -eq "standby" }).Count
            $DeadPaths   = ($MpLun.Path | Where-Object { $_.State -in @("dead", "off", "unknown") }).Count

            if ($DeadPaths -gt 0) {
                $LunsConRutasMuertas += "$NombreLegible [Activas:$ActivePaths, Standby:$StandbyPaths, MUERTAS:$DeadPaths, PSP:$Policy]"
            }
            elseif ($TotalPaths -lt 2) {
                $LunsRutaUnica += "$NombreLegible [Solo 1 ruta física, PSP:$Policy]"
            }
        }

        $ResumenPoliticas = ($PoliticasUsadas.GetEnumerator() | ForEach-Object { "$($_.Key): $($_.Value) LUNs" }) -join ", "

        if ($LunsConRutasMuertas.Count -gt 0) {
            $Results.Add([PSCustomObject]@{
                Estado   = "CRÍTICO"
                Tipo     = "Multipathing (Rutas Muertas)"
                Elemento = $Esx.Name
                Detalle  = "Total LUNs: $TotalLuns | LUNs con fallos de ruta ($($LunsConRutasMuertas.Count)): $($LunsConRutasMuertas -join ' ; ')"
            })
        }
        elseif ($LunsRutaUnica.Count -gt 0) {
            $Results.Add([PSCustomObject]@{
                Estado   = "PRECAUCIÓN"
                Tipo     = "Multipathing (Sin Redundancia)"
                Elemento = $Esx.Name
                Detalle  = "Total LUNs: $TotalLuns | Políticas: [$ResumenPoliticas] | LUNs con 1 sola ruta ($($LunsRutaUnica.Count)): $($LunsRutaUnica -join ' ; ')"
            })
        }
        elseif ($TotalLuns -gt 0) {
            $Results.Add([PSCustomObject]@{
                Estado   = "OK"
                Tipo     = "Multipathing SAN"
                Elemento = $Esx.Name
                Detalle  = "Todas las rutas saludables en $TotalLuns LUNs SAN/iSCSI | Políticas PSP: [$ResumenPoliticas]"
            })
        }
    }

    return $Results
}

Export-ModuleMember -Function Get-ModuleMetadata, Invoke-ModuleAction
