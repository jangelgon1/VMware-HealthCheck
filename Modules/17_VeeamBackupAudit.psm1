<#
.SYNOPSIS
    Auditoría de fecha, job y estado del último backup de Veeam desde vCenter Server.
.DESCRIPTION
    Consulta los eventos recientes de vCenter mediante Get-VIEvent buscando los eventos nativos
    de Veeam ("Veeam Backup") y las tareas de la cuenta de servicio de backup, extrayendo fecha,
    nombre del Job y estado por VM.
#>

function Get-ModuleMetadata {
    return @{
        Title       = "Auditoría Backups Veeam"
        Description = "Comprueba la fecha, job y estado del último backup de Veeam por VM desde eventos de vCenter."
    }
}

function Invoke-ModuleAction {
    param (
        [Parameter(Mandatory = $true)]
        $VIServer
    )

    $Results   = New-Object System.Collections.Generic.List[PSObject]
    $Now       = Get-Date
    $Cutoff    = $Now.AddDays(-5)
    $WarnHours = 26
    $CritHours = 74

    $AllVMs = Get-VM -Server $VIServer -ErrorAction Stop | Where-Object {
        $_.Name -notlike "vCLS-*" -and $_.Name -notlike "*_REPLICA*"
    } | Sort-Object Name

    if (-not $AllVMs) {
        return @([PSCustomObject]@{
            Estado       = "OK"
            VM           = "N/A"
            UltimoBackup = "N/A"
            JobVeeam     = "N/A"
            Detalle      = "No se encontraron máquinas virtuales auditables en el vCenter."
        })
    }

    $VeeamByName  = @{}
    $VeeamByMoVal = @{}

    # Usar Get-VIEvent (probado en este entorno) filtrando solo eventos asociados a una VM
    $RawEvents = Get-VIEvent -Server $VIServer -Start $Cutoff -MaxSamples 100000 -ErrorAction SilentlyContinue |
                 Where-Object {
                     $_.Vm -and (
                         $_.FullFormattedMessage -match "Veeam Backup" -or
                         $_.UserName -match "srvebasbckusr|veeam|bck"
                     )
                 }

    foreach ($Ev in $RawEvents) {
        $Msg     = [string]$Ev.FullFormattedMessage
        $UserStr = [string]$Ev.UserName
        $VmName  = [string]$Ev.Vm.Name
        $VmMoVal = if ($Ev.Vm.Vm) { [string]$Ev.Vm.Vm.Value } else { "" }
        $EvLocal = $Ev.CreatedTime.ToLocalTime()

        $JobName = ""
        $OpName  = ""
        $Status  = ""

        if ($Msg -match 'Job\s+"([^"]+)"')    { $JobName = $Matches[1] }
        if ($Msg -match 'Operation:\s*(\w+)') { $OpName  = $Matches[1] }
        if ($Msg -match 'Status:\s*(\w+)')    { $Status  = $Matches[1] }

        $SourceLabel = if ($Msg -match "Veeam Backup") { "Evento Veeam" } else { "Tarea ($UserStr)" }

        foreach ($Target in @(
            @{ Map = $VeeamByName;  Key = $VmName },
            @{ Map = $VeeamByMoVal; Key = $VmMoVal }
        )) {
            if ([string]::IsNullOrWhiteSpace($Target.Key)) { continue }

            if (-not $Target.Map.ContainsKey($Target.Key)) {
                $Target.Map[$Target.Key] = [PSCustomObject]@{
                    LastTime = $EvLocal
                    Job      = $JobName
                    Op       = $OpName
                    Status   = $Status
                    Source   = $SourceLabel
                }
            }
            else {
                $Cur = $Target.Map[$Target.Key]
                if ([string]::IsNullOrWhiteSpace($Cur.Job) -and $JobName) {
                    $Cur.Job    = $JobName
                    $Cur.Op     = $OpName
                    $Cur.Status = $Status
                    $Cur.Source = $SourceLabel
                }
                if ($EvLocal -gt $Cur.LastTime) {
                    $Cur.LastTime = $EvLocal
                    if ($JobName) { $Cur.Job    = $JobName }
                    if ($OpName)  { $Cur.Op     = $OpName }
                    if ($Status)  { $Cur.Status = $Status }
                }
            }
        }
    }

    foreach ($VM in $AllVMs) {
        $MoVal      = $VM.ExtensionData.MoRef.Value
        $PowerLabel = if ($VM.PowerState -eq "PoweredOn") { "Encendida" } else { "Apagada" }

        $Info = $null
        if ($VeeamByMoVal.ContainsKey($MoVal)) {
            $Info = $VeeamByMoVal[$MoVal]
        } elseif ($VeeamByName.ContainsKey($VM.Name)) {
            $Info = $VeeamByName[$VM.Name]
        }

        if ($null -eq $Info) {
            $StateLabel = if ($VM.PowerState -eq "PoweredOn") { "CRÍTICO" } else { "PRECAUCIÓN" }
            $Results.Add([PSCustomObject]@{
                Estado       = $StateLabel
                VM           = $VM.Name
                UltimoBackup = "Sin registro (>5d)"
                JobVeeam     = "-"
                Detalle      = "VM $PowerLabel sin eventos de Veeam Backup en los últimos 5 días."
            })
            continue
        }

        $AgeHours = [math]::Round(($Now - $Info.LastTime).TotalHours, 1)
        $DateStr  = $Info.LastTime.ToString("dd/MM/yyyy HH:mm")
        $JobLabel = if ($Info.Job) { $Info.Job } else { "Snapshot Backup" }
        $StText   = if ($Info.Status) { $Info.Status } else { "Detectado" }

        if ($Info.Status -match "Failed|Error") {
            $StateLabel = "CRÍTICO"
            $DetailMsg  = "Backup FALLIDO hace $AgeHours h ($DateStr). Op: $($Info.Op). Fuente: $($Info.Source)."
        }
        elseif ($AgeHours -gt $CritHours -and $VM.PowerState -eq "PoweredOn") {
            $StateLabel = "CRÍTICO"
            $DetailMsg  = "Backup desactualizado hace $AgeHours h (> $CritHours h). Estado: $StText. Fuente: $($Info.Source)."
        }
        elseif ($AgeHours -gt $WarnHours -or $Info.Status -match "Warning") {
            $StateLabel = "PRECAUCIÓN"
            $DetailMsg  = "Backup hace $AgeHours h ($DateStr). Estado: $StText ($($Info.Op)). Fuente: $($Info.Source)."
        }
        else {
            $StateLabel = "OK"
            $DetailMsg  = "Backup correcto hace $AgeHours h ($DateStr). Estado: $StText ($($Info.Op)). Fuente: $($Info.Source)."
        }

        $Results.Add([PSCustomObject]@{
            Estado       = $StateLabel
            VM           = $VM.Name
            UltimoBackup = $DateStr
            JobVeeam     = $JobLabel
            Detalle      = $DetailMsg
        })
    }

    $OrderMap = @{ "CRÍTICO" = 1; "PRECAUCIÓN" = 2; "OK" = 3 }
    return ($Results | Sort-Object @{ Expression = { $OrderMap[$_.Estado] } }, VM)
}

Export-ModuleMember -Function Get-ModuleMetadata, Invoke-ModuleAction
