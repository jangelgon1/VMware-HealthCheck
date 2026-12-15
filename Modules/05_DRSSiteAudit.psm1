function Get-ModuleMetadata {
    return @{
        Title       = "Auditoría Afinidad DRS CPD"
        Description = "Verifica grupos DRS por CPD (SSCC/LAM), hosts huérfanos y VMs con discos cruzados"
    }
}

function Invoke-ModuleAction {
    param($VIServer)

    $Results = @()
    $Clusters = Get-Cluster -Server $VIServer | Sort-Object Name

    foreach ($Cluster in $Clusters) {
        if (-not $Cluster.DrsEnabled) {
            $Results += [PSCustomObject]@{
                Estado   = "PRECAUCIÓN"
                Tipo     = "Cluster DRS"
                Elemento = $Cluster.Name
                Detalle  = "DRS está deshabilitado en este cluster; no se aplican reglas de afinidad por CPD."
            }
            continue
        }

        $ClusterHosts = $Cluster | Get-VMHost | Sort-Object Name
        $ClusterVMs   = $Cluster | Get-VM | Where-Object { $_.Name -notlike "vCLS-*" }
        $DrsGroups    = Get-DrsClusterGroup -Cluster $Cluster -Server $VIServer -ErrorAction SilentlyContinue

        $HostGroups = $DrsGroups | Where-Object { $_.GroupType -eq "VMHostGroup" }
        $VMGroups   = $DrsGroups | Where-Object { $_.GroupType -eq "VMGroup" }

        # 1. Verificar hosts ESXi sin grupo DRS asignado
        $GroupedHostIds = @($HostGroups | ForEach-Object { $_.Member.Id })
        foreach ($H in $ClusterHosts) {
            if ($GroupedHostIds -notcontains $H.Id) {
                $Results += [PSCustomObject]@{
                    Estado   = "CRÍTICO"
                    Tipo     = "Host ESXi"
                    Elemento = $H.Name
                    Detalle  = "Host en cluster '$($Cluster.Name)' sin grupo DRS de CPD asignado."
                }
            }
        }

        # 2. Verificar VMs con almacenamiento cruzado entre SSCC y LAM
        $Site1VMs = Get-Datastore -Name "*SSCC_*" -Server $VIServer -ErrorAction SilentlyContinue |
                    Get-VM | Where-Object { $ClusterVMs.Id -contains $_.Id } | Select-Object -Unique
        $Site2VMs = Get-Datastore -Name "*LAM_*" -Server $VIServer -ErrorAction SilentlyContinue |
                    Get-VM | Where-Object { $ClusterVMs.Id -contains $_.Id } | Select-Object -Unique

        $CrossVMs = $Site1VMs | Where-Object { $Site2VMs.Id -contains $_.Id }
        foreach ($CVM in $CrossVMs) {
            $Results += [PSCustomObject]@{
                Estado   = "CRÍTICO"
                Tipo     = "VM Storage Cruzado"
                Elemento = $CVM.Name
                Detalle  = "Tiene discos repartidos simultáneamente en datastores *SSCC_* y *LAM_* (conflicto DRS)."
            }
        }

        # 3. Verificar VMs fuera de su grupo DRS correspondiente (SISTEMAS1 / SISTEMAS2)
        $GrpS1 = $VMGroups | Where-Object { $_.Name -like "*SISTEMAS1*" } | Select-Object -First 1
        $GrpS2 = $VMGroups | Where-Object { $_.Name -like "*SISTEMAS2*" } | Select-Object -First 1

        if ($GrpS1) {
            foreach ($VM in $Site1VMs) {
                if ($CrossVMs.Id -contains $VM.Id) { continue }
                if ($GrpS1.Member.Id -notcontains $VM.Id) {
                    $Results += [PSCustomObject]@{
                        Estado   = "PRECAUCIÓN"
                        Tipo     = "VM Afinidad DRS"
                        Elemento = $VM.Name
                        Detalle  = "Ubicada en datastore *SSCC_* pero falta en el grupo DRS '$($GrpS1.Name)'."
                    }
                }
            }
        }

        if ($GrpS2) {
            foreach ($VM in $Site2VMs) {
                if ($CrossVMs.Id -contains $VM.Id) { continue }
                if ($GrpS2.Member.Id -notcontains $VM.Id) {
                    $Results += [PSCustomObject]@{
                        Estado   = "PRECAUCIÓN"
                        Tipo     = "VM Afinidad DRS"
                        Elemento = $VM.Name
                        Detalle  = "Ubicada en datastore *LAM_* pero falta en el grupo DRS '$($GrpS2.Name)'."
                    }
                }
            }
        }
    }

    if ($Results.Count -eq 0) {
        $Results += [PSCustomObject]@{
            Estado   = "OK"
            Tipo     = "Afinidad DRS CPD"
            Elemento = "Todos los Clusters"
            Detalle  = "Todos los hosts y VMs coinciden correctamente con sus grupos DRS por CPD."
        }
    }

    return $Results
}

Export-ModuleMember -Function Get-ModuleMetadata, Invoke-ModuleAction
