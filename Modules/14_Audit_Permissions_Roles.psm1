function Get-ModuleMetadata {
    return [PSCustomObject]@{
        Title       = "Roles y Permisos"
        Description = "Audita permisos asignados (Administradores), roles personalizados y sesiones activas en vCenter"
    }
}

function Invoke-ModuleAction {
    param (
        [Parameter(Mandatory = $true)]
        $VIServer
    )

    $Results = [System.Collections.Generic.List[PSCustomObject]]::new()

    # Acceder a ServiceInstance para obtener AuthorizationManager y SessionManager
    $SiView = Get-View -Server $VIServer -Id "ServiceInstance-ServiceInstance" -ErrorAction SilentlyContinue
    if (-not $SiView) {
        $Results.Add([PSCustomObject]@{
            Estado   = "ERROR"
            Tipo     = "Seguridad vCenter"
            Elemento = $VIServer.Name
            Detalle  = "No se pudo consultar ServiceInstance en vCenter."
        })
        return $Results
    }

    $AuthMgr = Get-View -Server $VIServer -Id $SiView.Content.AuthorizationManager -ErrorAction SilentlyContinue
    $SessMgr = Get-View -Server $VIServer -Id $SiView.Content.SessionManager -ErrorAction SilentlyContinue

    # 1. Mapear IDs de Roles -> Nombre y si es de Sistema o Personalizado
    $RoleMap = @{}
    $CustomRoles = @()
    if ($AuthMgr -and $AuthMgr.RoleList) {
        foreach ($Role in $AuthMgr.RoleList) {
            $RoleMap[$Role.RoleId] = [PSCustomObject]@{
                Name   = $Role.Name
                System = $Role.System
                Privs  = $Role.Privilege.Count
            }
            if (-not $Role.System) {
                $CustomRoles += "$($Role.Name) ($($Role.Privilege.Count) privilegios)"
            }
        }
    }

    # --- A. AUDITORÍA DE ROLES PERSONALIZADOS ---
    if ($CustomRoles.Count -gt 0) {
        $Results.Add([PSCustomObject]@{
            Estado   = "PRECAUCIÓN"
            Tipo     = "Roles Personalizados"
            Elemento = $VIServer.Name
            Detalle  = "Total roles custom ($($CustomRoles.Count)): $($CustomRoles -join ' | ')"
        })
    }
    else {
        $Results.Add([PSCustomObject]@{
            Estado   = "OK"
            Tipo     = "Roles Personalizados"
            Elemento = $VIServer.Name
            Detalle  = "Solo se utilizan roles estándar integrados de VMware (0 roles personalizados)."
        })
    }

    # --- B. AUDITORÍA DE PERMISOS ASIGNADOS EN EL INVENTARIO ---
    $AllPermissions = if ($AuthMgr) { $AuthMgr.RetrieveAllPermissions() } else { @() }
    $EntityNameCache = @{}

    # Ordenar poniendo primero los Administradores y los asignados en la raíz
    $SortedPerms = $AllPermissions | Sort-Object @{Expression={
        $r = $RoleMap[$_.RoleId]
        if ($r -and $r.Name -eq "Admin") { 0 } else { 1 }
    }}, Principal

    foreach ($Perm in $SortedPerms) {
        $RoleObj  = $RoleMap[$Perm.RoleId]
        $RoleName = if ($RoleObj) {
            switch ($RoleObj.Name) {
                "Admin"    { "Administrator (Control Total)" }
                "ReadOnly" { "Read-Only (Solo Lectura)" }
                "NoAccess" { "No Access (Bloqueado)" }
                default    { $RoleObj.Name }
            }
        } else {
            "RoleID: $($Perm.RoleId)"
        }

        # Resolver nombre legible del objeto donde está aplicado el permiso
        $EntKey = $Perm.Entity.ToString()
        if (-not $EntityNameCache.ContainsKey($EntKey)) {
            $EntView = Get-View -Server $VIServer -Id $Perm.Entity -Property Name -ErrorAction SilentlyContinue
            $EntityNameCache[$EntKey] = if ($EntView) { "$($EntView.Name) ($($Perm.Entity.Type))" } else { $EntKey }
        }
        $EntityLabel = $EntityNameCache[$EntKey]

        $TipoPrincipal = if ($Perm.Group) { "Grupo" } else { "Usuario" }
        $PropStr       = if ($Perm.Propagate) { "Sí (Heredado)" } else { "No (Solo este objeto)" }

        # Clasificar riesgo: Administradores totales o cuentas locales vsphere.local en alerta
        $Estado = if ($RoleObj -and $RoleObj.Name -eq "Admin") {
            if ($Perm.Principal -match "vsphere\.local|Administrator") { "PRECAUCIÓN" } else { "CRÍTICO" }
        }
        elseif ($RoleObj -and -not $RoleObj.System) {
            "PRECAUCIÓN"
        }
        else {
            "OK"
        }

        $Results.Add([PSCustomObject]@{
            Estado   = $Estado
            Tipo     = "Permiso ($TipoPrincipal)"
            Elemento = "$($Perm.Principal) -> $RoleName"
            Detalle  = "Objeto: $EntityLabel | Propagar a hijos: $PropStr"
        })
    }

    # --- C. AUDITORÍA DE SESIONES ACTIVAS EN VCENTER ---
    if ($SessMgr -and $SessMgr.SessionList) {
        $ActiveSessions = @()
        foreach ($Sess in ($SessMgr.SessionList | Sort-Object LastActiveTime -Descending)) {
            $IpInfo   = if ($Sess.IpAddress) { $Sess.IpAddress } else { "Local" }
            $LastAct  = $Sess.LastActiveTime.ToLocalTime().ToString("dd/MM HH:mm")
            $ActiveSessions += "$($Sess.UserName) [IP: $IpInfo, Últ. act: $LastAct]"
        }

        $Results.Add([PSCustomObject]@{
            Estado   = if ($ActiveSessions.Count -gt 10) { "PRECAUCIÓN" } else { "OK" }
            Tipo     = "Sesiones Activas"
            Elemento = "$($VIServer.Name) ($($ActiveSessions.Count) sesiones)"
            Detalle  = $ActiveSessions -join " | "
        })
    }

    return $Results
}

Export-ModuleMember -Function Get-ModuleMetadata, Invoke-ModuleAction
