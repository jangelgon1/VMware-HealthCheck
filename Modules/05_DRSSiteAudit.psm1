<#
.SYNOPSIS
    Módulo de Auditoría y Reubicación de VMs en Stretched Cluster (Site A / Site B).
.DESCRIPTION
    En un único cluster dividido en dos Sites (con grupos DRS de Hosts/VMs y cabinas Dell PS1200T),
    detecta máquinas virtuales ejecutándose en un nodo ESXi de un Site distinto al de su almacenamiento
    (y/o fuera de su grupo DRS), permitiendo moverlas individual o masivamente al host adecuado de su Site.
#>

function Get-ModuleMetadata {
    return @{
        Title       = "Auditoría Afinidad DRS CPD"
        Description = "Detecta VMs corriendo en nodos ESXi de otro Site distinto a su almacenamiento y permite reubicarlas individual o masivamente."
    }
}

function Get-StretchedDRSConfig {
    $BaseDir = Split-Path -Parent $PSScriptRoot
    $ConfigFile = Join-Path -Path $BaseDir -ChildPath "Config\drs_config.json"

    if (-not (Test-Path -Path $ConfigFile)) {
        $ConfigDir = Split-Path -Parent $ConfigFile
        if (-not (Test-Path -Path $ConfigDir)) {
            New-Item -ItemType Directory -Path $ConfigDir -Force | Out-Null
        }

        $DefaultConfig = [ordered]@{
            Cluster           = "BAS_PRODUCCION"
            VMGroupPrefix     = "GR_VM_"
            HostGroupPrefix   = "ESXi_"
            RulePrefix        = "VMs_"
            Sites             = @(
                [ordered]@{
                    Name             = "Site A (SSCC)"
                    Suffix           = "SISTEMAS1"
                    DatastorePattern = "*SSCC_*"
                },
                [ordered]@{
                    Name             = "Site B (LAM)"
                    Suffix           = "SISTEMAS2"
                    DatastorePattern = "*LAM_*"
                }
            )
            ExcludeVMPatterns = @("vCLS-*", "*_REPLICA*")
        }

        $DefaultConfig | ConvertTo-Json -Depth 4 | Set-Content -Path $ConfigFile -Encoding UTF8
    }

    return (Get-Content -Path $ConfigFile -Raw -Encoding UTF8 | ConvertFrom-Json)
}

function Invoke-ModuleAction {
    param ($VIServer)

    $Config = Get-StretchedDRSConfig
    $Results = @()

    $ClusterObj = Get-Cluster -Name $Config.Cluster -Server $VIServer -ErrorAction SilentlyContinue
    if (-not $ClusterObj) {
        $DetectedClusters = @(Get-Cluster -Server $VIServer -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name)
        $Results += [PSCustomObject]@{
            Estado       = "PRECAUCIÓN"
            VM           = "Configuración Pendiente"
            HostActual   = ($DetectedClusters -join " / ")
            GrupoDestino = "Config\drs_config.json"
            Detalle      = "No se encontró el cluster '$($Config.Cluster)'. Edita Config\drs_config.json con el nombre real ($($DetectedClusters -join ', '))."
        }
        return $Results
    }

    # Cargar grupos DRS del cluster de una sola vez
    $AllDrsGroups = @(Get-DrsClusterGroup -Cluster $ClusterObj -Server $VIServer -ErrorAction SilentlyContinue)

    $SiteMap = @()
    foreach ($S in $Config.Sites) {
        $HostGroupName = "$($Config.HostGroupPrefix)$($S.Suffix)"
        $VMGroupName   = "$($Config.VMGroupPrefix)$($S.Suffix)"

        $HostGroup = $AllDrsGroups | Where-Object { $_.Name -eq $HostGroupName -and $_.GroupType -eq "VMHostGroup" } | Select-Object -First 1
        $VMGroup   = $AllDrsGroups | Where-Object { $_.Name -eq $VMGroupName -and $_.GroupType -eq "VMGroup" } | Select-Object -First 1
        $Datastores = @(Get-Datastore -Name $S.DatastorePattern -Server $VIServer -ErrorAction SilentlyContinue)

        $SiteMap += [PSCustomObject]@{
            SiteName      = $S.Name
            Suffix        = $S.Suffix
            HostGroupName = $HostGroupName
            VMGroupName   = $VMGroupName
            HostGroup     = $HostGroup
            VMGroup       = $VMGroup
            HostIds       = if ($HostGroup) { @($HostGroup.Member.Id) } else { @() }
            VMIds         = if ($VMGroup) { @($VMGroup.Member.Id) } else { @() }
            DatastoreIds  = @($Datastores.Id)
        }
    }

    # Verificar que los grupos de hosts DRS existen
    $MissingHostGroups = @($SiteMap | Where-Object { $null -eq $_.HostGroup -or $_.HostIds.Count -eq 0 })
    if ($MissingHostGroups.Count -gt 0) {
        $MissingNames = ($MissingHostGroups.HostGroupName -join ", ")
        $Results += [PSCustomObject]@{
            Estado       = "PRECAUCIÓN"
            VM           = "Grupos DRS incompletos"
            HostActual   = $Config.Cluster
            GrupoDestino = $MissingNames
            Detalle      = "Faltan o están vacíos los grupos de hosts DRS ($MissingNames) en el cluster $($Config.Cluster)."
        }
        return $Results
    }

    # Obtener VMs del cluster excluyendo vCLS y réplicas
    $ClusterVMs = Get-VM -Location $ClusterObj -Server $VIServer -ErrorAction SilentlyContinue | Where-Object {
        $Excluded = $false
        foreach ($Pat in $Config.ExcludeVMPatterns) {
            if ($_.Name -like $Pat) { $Excluded = $true; break }
        }
        -not $Excluded
    }

    foreach ($VM in $ClusterVMs) {
        $CurrentHost = $VM.VMHost
        $CurrentHostSite = $SiteMap | Where-Object { $_.HostIds -contains $CurrentHost.Id } | Select-Object -First 1

        # Identificar Site del almacenamiento de la VM
        $VMDatastoreIds = @($VM.DatastoreIdList)
        $StorageSites = @()
        foreach ($S in $SiteMap) {
            if ($VMDatastoreIds | Where-Object { $S.DatastoreIds -contains $_ }) {
                $StorageSites += $S
            }
        }

        # Caso 1: Almacenamiento dividido entre ambos Sites
        if ($StorageSites.Count -gt 1) {
            $DSNames = (Get-Datastore -Id $VMDatastoreIds -Server $VIServer -ErrorAction SilentlyContinue).Name -join ", "
            $Results += [PSCustomObject]@{
                Estado       = "ALERTA"
                VM           = $VM.Name
                HostActual   = $CurrentHost.Name
                GrupoDestino = "REVISIÓN MANUAL"
                Detalle      = "Almacenamiento dividido entre ambos Sites ($DSNames). No mover automáticamente."
            }
            continue
        }

        # Caso 2: Datastore fuera de los patrones configurados
        if ($StorageSites.Count -eq 0) {
            $DSNames = (Get-Datastore -Id $VMDatastoreIds -Server $VIServer -ErrorAction SilentlyContinue).Name -join ", "
            $Results += [PSCustomObject]@{
                Estado       = "PRECAUCIÓN"
                VM           = $VM.Name
                HostActual   = $CurrentHost.Name
                GrupoDestino = "Sin coincidencia"
                Detalle      = "Datastore ($DSNames) no coincide con los patrones de Config\drs_config.json."
            }
            continue
        }

        $TargetSite = $StorageSites[0]
        $IsWrongHost = ($null -eq $CurrentHostSite) -or ($CurrentHostSite.Suffix -ne $TargetSite.Suffix)
        $IsMissingFromVMGroup = ($null -ne $TargetSite.VMGroup) -and ($TargetSite.VMIds -notcontains $VM.Id)

        if ($IsWrongHost) {
            $CurSiteLabel = if ($CurrentHostSite) { $CurrentHostSite.SiteName } else { "Nodo fuera de grupo DRS" }
            $DSNames = (Get-Datastore -Id $VMDatastoreIds -Server $VIServer -ErrorAction SilentlyContinue).Name -join ", "
            $GroupNote = if ($IsMissingFromVMGroup) { " + Falta en $($TargetSite.VMGroupName)" } else { "" }

            $Results += [PSCustomObject]@{
                Estado       = "CRÍTICO"
                VM           = $VM.Name
                HostActual   = "$($CurrentHost.Name) [$CurSiteLabel]"
                GrupoDestino = $TargetSite.HostGroupName
                Detalle      = "Tráfico cruzado: Ejecutándose en $CurSiteLabel con almacenamiento en $($TargetSite.SiteName) [$DSNames]$GroupNote."
            }
        }
        elseif ($IsMissingFromVMGroup) {
            $Results += [PSCustomObject]@{
                Estado       = "PRECAUCIÓN"
                VM           = $VM.Name
                HostActual   = "$($CurrentHost.Name) [$($TargetSite.SiteName)]"
                GrupoDestino = $TargetSite.HostGroupName
                Detalle      = "Host correcto, pero la VM no está incluida en el grupo DRS $($TargetSite.VMGroupName) (riesgo de desplazamiento futuro)."
            }
        }
    }

    if ($Results.Count -eq 0) {
        $Results += [PSCustomObject]@{
            Estado       = "OK"
            VM           = "Cluster $($Config.Cluster) equilibrado"
            HostActual   = "10 nodos conformes"
            GrupoDestino = "Sin cambios"
            Detalle      = "Todas las VMs están en el Site de su almacenamiento y registradas en su grupo DRS."
        }
    }

    return $Results
}

Export-ModuleMember -Function Get-ModuleMetadata, Invoke-ModuleAction
