function Get-ModuleMetadata {
    return [PSCustomObject]@{
        Title       = "CPU y Memoria VMs"
        Description = "Audita límites, reservas, VMs de gran tamaño (NUMA) y ratios de sobreasignación por clúster"
    }
}

function Invoke-ModuleAction {
    param (
        [Parameter(Mandatory = $true)]
        $VIServer
    )

    $Results = [System.Collections.Generic.List[PSCustomObject]]::new()

    # 1. Obtener Hosts para calcular capacidad física total (pCores y RAM física)
    $HostViews = Get-View -Server $VIServer -ViewType HostSystem -Property Name, Parent, Hardware.CpuInfo, Hardware.MemorySize, Runtime.ConnectionState -ErrorAction SilentlyContinue
    $HostMap = @{}
    foreach ($H in $HostViews) {
        if ($H.Runtime.ConnectionState -eq "connected") {
            $HostMap[$H.MoRef.ToString()] = [PSCustomObject]@{
                Name   = $H.Name
                Parent = $H.Parent.ToString()
                Cores  = $H.Hardware.CpuInfo.NumCpuCores
                RamGB  = [math]::Round($H.Hardware.MemorySize / 1GB, 1)
            }
        }
    }

    # 2. Obtener Clusters para agrupar ratios de sobreasignación
    $ClusterViews = Get-View -Server $VIServer -ViewType ClusterComputeResource -Property Name, Host -ErrorAction SilentlyContinue
    $ClusterStats = @{}
    foreach ($C in $ClusterViews) {
        $TotalCores = 0
        $TotalRamGB = 0
        foreach ($HRef in $C.Host) {
            if ($HostMap.ContainsKey($HRef.ToString())) {
                $TotalCores += $HostMap[$HRef.ToString()].Cores
                $TotalRamGB += $HostMap[$HRef.ToString()].RamGB
            }
        }
        $ClusterStats[$C.MoRef.ToString()] = [PSCustomObject]@{
            Name       = $C.Name
            PhysCores  = $TotalCores
            PhysRamGB  = $TotalRamGB
            AllocVcpu  = 0
            AllocRamGB = 0
        }
    }

    # 3. Consultar todas las VMs (excluyendo plantillas) mediante Get-View
    $VmViews = Get-View -Server $VIServer -ViewType VirtualMachine -Property Name, Config.Template, Runtime.PowerState, Runtime.Host, Config.Hardware.NumCPU, Config.Hardware.NumCoresPerSocket, Config.Hardware.MemoryMB, Config.CpuAllocation, Config.MemoryAllocation -ErrorAction SilentlyContinue

    $VmsAuditadas = [System.Collections.Generic.List[PSCustomObject]]::new()

    foreach ($Vm in $VmViews) {
        if ($Vm.Config.Template) { continue }

        $PowerState = $Vm.Runtime.PowerState
        $NumCpu     = $Vm.Config.Hardware.NumCPU
        $CoresSock  = $Vm.Config.Hardware.NumCoresPerSocket
        $RamGB      = [math]::Round($Vm.Config.Hardware.MemoryMB / 1024, 1)

        # Sumar recursos asignados al clúster (solo VMs encendidas)
        if ($PowerState -eq "poweredOn" -and $Vm.Runtime.Host) {
            $HKey = $Vm.Runtime.Host.ToString()
            if ($HostMap.ContainsKey($HKey)) {
                $ParentKey = $HostMap[$HKey].Parent
                if ($ClusterStats.ContainsKey($ParentKey)) {
                    $ClusterStats[$ParentKey].AllocVcpu  += $NumCpu
                    $ClusterStats[$ParentKey].AllocRamGB += $RamGB
                }
            }
        }

        # Revisar Límites y Reservas (-1 en Limit significa "Ilimitado")
        $CpuLimit = $Vm.Config.CpuAllocation.Limit
        $RamLimit = $Vm.Config.MemoryAllocation.Limit
        $CpuRes   = $Vm.Config.CpuAllocation.Reservation
        $RamResMB = $Vm.Config.MemoryAllocation.Reservation

        $HasCpuLimit = ($null -ne $CpuLimit -and $CpuLimit -ne -1)
        $HasRamLimit = ($null -ne $RamLimit -and $RamLimit -ne -1)
        $HasCpuRes   = ($null -ne $CpuRes -and $CpuRes -gt 0)
        $HasRamRes   = ($null -ne $RamResMB -and $RamResMB -gt 0)

        # Detectar VMs con configuraciones críticas o notables (Límites, Reservas o Monster VMs >= 16 vCPU / >= 64 GB)
        if ($HasCpuLimit -or $HasRamLimit -or $HasCpuRes -or $HasRamRes -or $NumCpu -ge 16 -or $RamGB -ge 64) {
            $EstadoVm = if ($HasCpuLimit -or $HasRamLimit) {
                "CRÍTICO"
            } elseif ($HasCpuRes -or $HasRamRes -or $NumCpu -ge 16 -or $RamGB -ge 64) {
                "PRECAUCIÓN"
            } else {
                "OK"
            }

            $Tags = @()
            if ($HasCpuLimit) { $Tags += "Límite CPU: $CpuLimit MHz" }
            if ($HasRamLimit) { $Tags += "Límite RAM: $RamLimit MB" }
            if ($HasCpuRes)   { $Tags += "Reserva CPU: $CpuRes MHz" }
            if ($HasRamRes)   { $Tags += "Reserva RAM: $([math]::Round($RamResMB / 1024, 1)) GB" }
            if ($NumCpu -ge 16 -or $RamGB -ge 64) { $Tags += "VM Grande (Revisar vNUMA)" }

            $Sockets = if ($CoresSock -gt 0) { [math]::Round($NumCpu / $CoresSock, 0) } else { $NumCpu }
            $StEncendido = if ($PowerState -eq "poweredOn") { "Encendida" } else { "Apagada" }

            $VmsAuditadas.Add([PSCustomObject]@{
                Prioridad = if ($EstadoVm -eq "CRÍTICO") { 1 } else { 2 }
                Estado    = $EstadoVm
                Tipo      = "Configuración VM ($StEncendido)"
                Elemento  = "$($Vm.Name) (${NumCpu} vCPU / ${RamGB} GB)"
                Detalle   = "Topología: ${Sockets}x${CoresSock} cores | Hallazgos: $($Tags -join ' | ')"
            })
        }
    }

    # 4. Añadir resumen de Sobreasignación por Clúster arriba de la tabla
    foreach ($Clu in ($ClusterStats.Values | Sort-Object Name)) {
        if ($Clu.PhysCores -eq 0) { continue }

        $RatioCpu = [math]::Round($Clu.AllocVcpu / $Clu.PhysCores, 2)
        $PctRam   = [math]::Round(($Clu.AllocRamGB / $Clu.PhysRamGB) * 100, 1)

        # Umbrales habituales: > 4:1 vCPU:pCPU o > 100% RAM física asignada
        $EstadoClu = if ($RatioCpu -gt 6 -or $PctRam -gt 110) {
            "CRÍTICO"
        } elseif ($RatioCpu -gt 4 -or $PctRam -gt 95) {
            "PRECAUCIÓN"
        } else {
            "OK"
        }

        $Results.Add([PSCustomObject]@{
            Estado   = $EstadoClu
            Tipo     = "Sobreasignación Clúster"
            Elemento = $Clu.Name
            Detalle  = "Ratio CPU: ${RatioCpu}:1 ($($Clu.AllocVcpu) vCPUs activas / $($Clu.PhysCores) pCores) | RAM Asignada: $([math]::Round($Clu.AllocRamGB, 1)) GB / $($Clu.PhysRamGB) GB físicos (${PctRam}%)"
        })
    }

    # Añadir las VMs con hallazgos ordenadas por criticidad
    foreach ($Item in ($VmsAuditadas | Sort-Object Prioridad, Elemento)) {
        $Results.Add([PSCustomObject]@{
            Estado   = $Item.Estado
            Tipo     = $Item.Tipo
            Elemento = $Item.Elemento
            Detalle  = $Item.Detalle
        })
    }

    if ($Results.Count -eq 0) {
        $Results.Add([PSCustomObject]@{
            Estado   = "OK"
            Tipo     = "CPU y Memoria"
            Elemento = "Entorno vSphere"
            Detalle  = "No se detectaron límites, reservas ni sobreasignaciones fuera de rango."
        })
    }

    return $Results
}

Export-ModuleMember -Function Get-ModuleMetadata, Invoke-ModuleAction
