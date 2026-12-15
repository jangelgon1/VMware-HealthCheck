function Get-ModuleMetadata {
    return [PSCustomObject]@{
        Title       = "Resumen Inventario"
        Description = "Instantánea ejecutiva global de vCenter, Clusters, Hosts, VMs y Almacenamiento"
    }
}

function Invoke-ModuleAction {
    param (
        [Parameter(Mandatory = $true)]
        $VIServer
    )

    $Results = [System.Collections.Generic.List[PSCustomObject]]::new()

    # 1. Información general de vCenter
    $SiView = Get-View -Server $VIServer -Id "ServiceInstance-ServiceInstance" -ErrorAction SilentlyContinue
    $About  = if ($SiView) { $SiView.Content.About } else { $null }
    $VcInfo = if ($About) { "$($About.FullName) (Build $($About.Build))" } else { $VIServer.Name }

    $Results.Add([PSCustomObject]@{
        Estado   = "OK"
        Tipo     = "1. Servidor vCenter"
        Elemento = $VIServer.Name
        Detalle  = "Versión: $VcInfo | API: $($About.ApiVersion)"
    })

    # 2. Clusters y Datacenters
    $DcViews  = Get-View -Server $VIServer -ViewType Datacenter -Property Name -ErrorAction SilentlyContinue
    $CluViews = Get-View -Server $VIServer -ViewType ClusterComputeResource -Property Name, Host -ErrorAction SilentlyContinue

    $Results.Add([PSCustomObject]@{
        Estado   = "OK"
        Tipo     = "2. Estructura Lógica"
        Elemento = "$($DcViews.Count) Datacenter(s) | $($CluViews.Count) Clúster(es)"
        Detalle  = "Clústeres activos: $(($CluViews.Name | Sort-Object) -join ', ')"
    })

    # 3. Hosts ESXi y Cómputo Físico
    $HostViews = Get-View -Server $VIServer -ViewType HostSystem -Property Name, Runtime.ConnectionState, Runtime.InMaintenanceMode, Hardware.CpuInfo, Hardware.MemorySize -ErrorAction SilentlyContinue
    
    $TotalHosts   = $HostViews.Count
    $ConnHosts    = 0
    $MaintHosts   = 0
    $DisconnHosts = 0
    $TotalSockets = 0
    $TotalCores   = 0
    $TotalGhz     = 0
    $TotalRamBytes = 0

    foreach ($H in $HostViews) {
        if ($H.Runtime.ConnectionState -ne "connected") {
            $DisconnHosts++
        }
        elseif ($H.Runtime.InMaintenanceMode) {
            $MaintHosts++
            $ConnHosts++
        }
        else {
            $ConnHosts++
        }

        if ($H.Hardware) {
            $TotalSockets  += $H.Hardware.CpuInfo.NumCpuPackages
            $TotalCores    += $H.Hardware.CpuInfo.NumCpuCores
            $TotalGhz      += [math]::Round(($H.Hardware.CpuInfo.Hz * $H.Hardware.CpuInfo.NumCpuCores) / 1e9, 1)
            $TotalRamBytes += $H.Hardware.MemorySize
        }
    }

    $TotalRamTB = [math]::Round($TotalRamBytes / 1TB, 2)
    $EstadoHosts = if ($DisconnHosts -gt 0) { "CRÍTICO" } elseif ($MaintHosts -gt 0) { "PRECAUCIÓN" } else { "OK" }

    $Results.Add([PSCustomObject]@{
        Estado   = $EstadoHosts
        Tipo     = "3. Hosts ESXi ($TotalHosts)"
        Elemento = "Conectados: $ConnHosts | Mantenimiento: $MaintHosts | Caídos: $DisconnHosts"
        Detalle  = "Capacidad Física Total: $TotalSockets Sockets, $TotalCores pCores ($TotalGhz GHz) | $TotalRamTB TB RAM"
    })

    # 4. Máquinas Virtuales y Plantillas
    $VmViews = Get-View -Server $VIServer -ViewType VirtualMachine -Property Name, Config.Template, Runtime.PowerState, Config.Hardware.NumCPU, Config.Hardware.MemoryMB -ErrorAction SilentlyContinue

    $VmsOn       = 0
    $VmsOff      = 0
    $VmsSusp     = 0
    $Templates   = 0
    $ActiveVcpus = 0
    $ActiveRamMB = 0

    foreach ($Vm in $VmViews) {
        if ($Vm.Config.Template) {
            $Templates++
            continue
        }

        switch ($Vm.Runtime.PowerState) {
            "poweredOn"  {
                $VmsOn++
                $ActiveVcpus += $Vm.Config.Hardware.NumCPU
                $ActiveRamMB += $Vm.Config.Hardware.MemoryMB
            }
            "poweredOff" { $VmsOff++ }
            "suspended"  { $VmsSusp++ }
        }
    }

    $TotalVms    = $VmsOn + $VmsOff + $VmsSusp
    $ActiveRamTB = [math]::Round(($ActiveRamMB * 1MB) / 1TB, 2)

    $Results.Add([PSCustomObject]@{
        Estado   = "OK"
        Tipo     = "4. Máquinas Virtuales ($TotalVms)"
        Elemento = "Encendidas: $VmsOn | Apagadas: $VmsOff | Suspendidas: $VmsSusp | Plantillas: $Templates"
        Detalle  = "Recursos en ejecución: $ActiveVcpus vCPUs asignadas | $ActiveRamTB TB vRAM activa"
    })

    # 5. Almacenamiento Global (Datastores)
    $DsViews = Get-View -Server $VIServer -ViewType Datastore -Property Name, Summary -ErrorAction SilentlyContinue

    $TotalDs       = $DsViews.Count
    $InaccessibleDs = 0
    $CapTotalBytes = 0
    $FreeTotalBytes = 0

    foreach ($Ds in $DsViews) {
        if (-not $Ds.Summary.Accessible) {
            $InaccessibleDs++
        }
        $CapTotalBytes  += $Ds.Summary.Capacity
        $FreeTotalBytes += $Ds.Summary.FreeSpace
    }

    $CapTotalTB  = [math]::Round($CapTotalBytes / 1TB, 2)
    $FreeTotalTB = [math]::Round($FreeTotalBytes / 1TB, 2)
    $UsedTotalTB = [math]::Round(($CapTotalBytes - $FreeTotalBytes) / 1TB, 2)
    $PctGlobalFree = if ($CapTotalBytes -gt 0) { [math]::Round(($FreeTotalBytes / $CapTotalBytes) * 100, 1) } else { 0 }

    $EstadoDs = if ($InaccessibleDs -gt 0 -or $PctGlobalFree -lt 10) {
        "CRÍTICO"
    } elseif ($PctGlobalFree -lt 15) {
        "PRECAUCIÓN"
    } else {
        "OK"
    }

    $AlertInacc = if ($InaccessibleDs -gt 0) { " | INACCESIBLES: $InaccessibleDs" } else { "" }

    $Results.Add([PSCustomObject]@{
        Estado   = $EstadoDs
        Tipo     = "5. Almacenamiento ($TotalDs DS)"
        Elemento = "Capacidad Total: $CapTotalTB TB | Libre Global: $FreeTotalTB TB ($PctGlobalFree%)"
        Detalle  = "Espacio Usado: $UsedTotalTB TB$AlertInacc"
    })

    # 6. Redes (vSwitches y Distributed Switches)
    $DvsViews = Get-View -Server $VIServer -ViewType DistributedVirtualSwitch -Property Name -ErrorAction SilentlyContinue
    $PgViews  = Get-View -Server $VIServer -ViewType DistributedVirtualPortgroup -Property Name -ErrorAction SilentlyContinue

    $Results.Add([PSCustomObject]@{
        Estado   = "OK"
        Tipo     = "6. Infraestructura de Red"
        Elemento = "$($DvsViews.Count) Distributed Switch(es) | $($PgViews.Count) dvPortGroup(s)"
        Detalle  = if ($DvsViews.Count -gt 0) { "vDS configurados: $(($DvsViews.Name | Sort-Object) -join ', ')" } else { "Entorno basado en vSwitches estándar" }
    })

    return $Results
}

Export-ModuleMember -Function Get-ModuleMetadata, Invoke-ModuleAction
