function Get-ModuleMetadata {
    return @{
        Title       = "Seguridad ESXi y Firewall"
        Description = "Audita servicios SSH / ESXi Shell activos y reglas de Firewall abiertas a cualquier IP"
    }
}

function Invoke-ModuleAction {
    param($VIServer)

    $Results = @()
    $VMHosts = Get-VMHost -Server $VIServer | Sort-Object Name

    foreach ($VMHost in $VMHosts) {
        if ($VMHost.ConnectionState -ne "Connected") { continue }

        # 1. Comprobar SSH (TSM-SSH) y ESXi Shell (TSM)
        $Services = Get-VMHostService -VMHost $VMHost | Where-Object { $_.Key -in @("TSM", "TSM-SSH") }
        foreach ($Svc in $Services) {
            if ($Svc.Running) {
                $Results += [PSCustomObject]@{
                    Estado   = "PRECAUCIÓN"
                    Tipo     = "Servicio Seguridad"
                    Elemento = $VMHost.Name
                    Detalle  = "$($Svc.Label) ($($Svc.Key)) está ACTIVO (Política de arranque: $($Svc.Policy))."
                }
            }
        }

        # 2. Comprobar reglas de firewall habilitadas con acceso irrestricto (0.0.0.0/0)
        $FirewallEx = Get-VMHostFirewallException -VMHost $VMHost | Where-Object { $_.Enabled -eq $true }
        $OpenRules = @()
        foreach ($Rule in $FirewallEx) {
            if ($Rule.ExtensionData.AllowedHosts.AllIp) {
                $OpenRules += $Rule.Name
            }
        }

        if ($OpenRules.Count -gt 0) {
            $Sample = ($OpenRules | Select-Object -First 6) -join ", "
            $Extra  = if ($OpenRules.Count -gt 6) { " (+$($OpenRules.Count - 6) más)" } else { "" }
            $Results += [PSCustomObject]@{
                Estado   = "PRECAUCIÓN"
                Tipo     = "Firewall ESXi"
                Elemento = $VMHost.Name
                Detalle  = "$($OpenRules.Count) servicios permiten acceso desde cualquier IP (AllIP): $Sample$Extra"
            }
        }
    }

    if ($Results.Count -eq 0) {
        $Results += [PSCustomObject]@{
            Estado   = "OK"
            Tipo     = "Seguridad ESXi"
            Elemento = "Todos los Hosts"
            Detalle  = "SSH/ESXi Shell detenidos y reglas de firewall restringidas por IP."
        }
    }

    return $Results
}

Export-ModuleMember -Function Get-ModuleMetadata, Invoke-ModuleAction
