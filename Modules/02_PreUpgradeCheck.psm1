function Get-ModuleMetadata {
    return [PSCustomObject]@{
        Order       = 2
        ButtonText  = "2. Check Pre-Actualización"
        Description = "Evalúa vCenter y ESXi para determinar si es seguro iniciar una actualización."
    }
}

function Invoke-ModuleAction {
    param ([Parameter(Mandatory = $true)]$VIServer)

    $Results = @()
    $BlockingIssues = 0
    $Warnings = 0

    # 1. Validación de vCenter Server
    $vcVersion = "$($VIServer.Version) (Build $($VIServer.Build))"
    $vcAlarms = ($VIServer.ExtensionData.RootFolder.TriggeredAlarmState | Where-Object { $_.OverallStatus -eq "red" }).Count
    if ($vcAlarms -gt 0) {
        $BlockingIssues++
        $Results += [PSCustomObject]@{ Estado = "NO RECOMENDADO"; Tipo = "vCenter Server"; Elemento = $VIServer.Name; Detalle = "Versión $vcVersion - Tiene $vcAlarms alarma(s) roja(s) activa(s) en raíz." }
    } else {
        $Results += [PSCustomObject]@{ Estado = "APTO"; Tipo = "vCenter Server"; Elemento = $VIServer.Name; Detalle = "Versión $vcVersion - Sin alarmas críticas a nivel raíz." }
    }

    # 2. Validación de Clusters (HA / DRS)
    foreach ($cl in (Get-Cluster -Server $VIServer)) {
        if (-not $cl.DrsEnabled) {
            $Warnings++
            $Results += [PSCustomObject]@{ Estado = "PRECAUCIÓN"; Tipo = "Cluster"; Elemento = $cl.Name; Detalle = "DRS deshabilitado: deberás evacuar VMs manualmente antes de actualizar cada ESXi." }
        }
    }

    # 3. Validación de Hosts ESXi
    foreach ($h in (Get-VMHost -Server $VIServer | Sort-Object Name)) {
        $Issues = @()
        $HostState = "APTO"

        if ($h.ConnectionState -notin @("Connected", "Maintenance")) {
            $Issues += "Estado anómalo ($($h.ConnectionState))"
            $HostState = "NO RECOMENDADO"
            $BlockingIssues++
        }

        # Comprobar SSH/Shell activos (advertencia de seguridad/post-check)
        $ssh = Get-VMHostService -VMHost $h | Where-Object { $_.Key -eq "TSM-SSH" }
        if ($ssh.Running) { $Issues += "SSH activo" }

        # Comprobar VMs con ISO montada en este host (impide entrar en modo mantenimiento)
        $vmsWithISO = $h | Get-VM | Get-CDDrive | Where-Object { $_.ConnectionState.Connected -eq $true }
        if ($vmsWithISO.Count -gt 0) {
            $Issues += "$($vmsWithISO.Count) VM(s) con CD/ISO conectado (bloqueará Modo Mantenimiento)"
            if ($HostState -eq "APTO") { $HostState = "PRECAUCIÓN"; $Warnings++ }
        }

        # Comprobar alarmas rojas en el host
        $redHost = ($h.ExtensionData.TriggeredAlarmState | Where-Object { $_.OverallStatus -eq "red" }).Count
        if ($redHost -gt 0) {
            $Issues += "$redHost alarma(s) roja(s) de hardware/sistema"
            $HostState = "NO RECOMENDADO"
            $BlockingIssues++
        }

        $DetailMsg = if ($Issues.Count -gt 0) { "ESXi $($h.Version) (Build $($h.Build)) -> " + ($Issues -join " | ") }
                     else { "ESXi $($h.Version) (Build $($h.Build)) -> Listo para entrar en mantenimiento y actualizar." }

        $Results += [PSCustomObject]@{
            Estado   = $HostState
            Tipo     = "Host ESXi"
            Elemento = $h.Name
            Detalle  = $DetailMsg
        }
    }

    # 4. Dictamen Final
    $Dictamen = if ($BlockingIssues -gt 0) {
        [PSCustomObject]@{ Estado = "DICTAMEN: NO EJECUTAR"; Tipo = "RESUMEN FINAL"; Elemento = "Bloqueos: $BlockingIssues | Avisos: $Warnings"; Detalle = "Se desaconseja actualizar hasta resolver los elementos marcados como NO RECOMENDADO." }
    } elseif ($Warnings -gt 0) {
        [PSCustomObject]@{ Estado = "DICTAMEN: EJECUTAR CON PRECAUCIÓN"; Tipo = "RESUMEN FINAL"; Elemento = "Bloqueos: 0 | Avisos: $Warnings"; Detalle = "No hay bloqueos graves, pero revisa las advertencias (CD-ROMs/DRS) antes de iniciar." }
    } else {
        [PSCustomObject]@{ Estado = "DICTAMEN: RECOMENDADO"; Tipo = "RESUMEN FINAL"; Elemento = "Bloqueos: 0 | Avisos: 0"; Detalle = "Entorno saludable. Es seguro proceder con la actualización." }
    }

    return ,$Dictamen + $Results
}

Export-ModuleMember -Function Get-ModuleMetadata, Invoke-ModuleAction
