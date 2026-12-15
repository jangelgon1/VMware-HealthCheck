function Get-ModuleMetadata {
    return [PSCustomObject]@{
        Order       = 3
        ButtonText  = "3. VMware Tools y vHardware"
        Description = "Lista las máquinas virtuales con VMware Tools o versión de vHardware desactualizadas."
    }
}

function Invoke-ModuleAction {
    param ([Parameter(Mandatory = $true)]$VIServer)

    $Results = @()
    $VMs = Get-VM -Server $VIServer | Where-Object { $_.Name -notlike "vCLS-*" } | Sort-Object Name

    foreach ($vm in $VMs) {
        $ToolsStatus = $vm.ExtensionData.Guest.ToolsStatus
        $ToolsVer    = $vm.ExtensionData.Guest.ToolsVersionStatus2
        $HwVersion   = $vm.HardwareVersion

        # Determinar versión máxima de vHardware soportada por el host donde corre la VM
        $HostVer = $vm.VMHost.Version
        $RecommendedHw = if ($HostVer -like "8.0*") { "vmx-20" }
                         elseif ($HostVer -like "7.0*") { "vmx-19" }
                         elseif ($HostVer -like "6.7*") { "vmx-15" }
                         else { "vmx-13" }

        $ToolsOutdated = $ToolsStatus -in @("toolsOld", "toolsNotInstalled") -or $ToolsVer -eq "guestToolsNeedUpgrade"
        $HwOutdated    = ([int]($HwVersion -replace 'vmx-','')) -lt ([int]($RecommendedHw -replace 'vmx-',''))

        if ($ToolsOutdated -or $HwOutdated) {
            $Estado = if ($ToolsStatus -eq "toolsNotInstalled") { "CRÍTICO" } else { "DESACTUALIZADO" }
            $Results += [PSCustomObject]@{
                Estado   = $Estado
                Tipo     = "Máquina Virtual ($($vm.PowerState))"
                Elemento = $vm.Name
                Detalle  = "Tools: $ToolsStatus ($ToolsVer) | vHardware actual: $HwVersion (Recomendado en ESXi $HostVer : $RecommendedHw)"
            }
        }
    }

    if ($Results.Count -eq 0) {
        $Results += [PSCustomObject]@{ Estado = "OK"; Tipo = "Auditoría Global"; Elemento = "$($VMs.Count) VMs analizadas"; Detalle = "Todas las máquinas tienen VMware Tools y vHardware al día." }
    }

    return $Results
}

Export-ModuleMember -Function Get-ModuleMetadata, Invoke-ModuleAction
