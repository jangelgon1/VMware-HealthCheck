function Get-ModuleMetadata {
    return @{
        Title       = "Discos VMDK Huérfanos"
        Description = "Detecta ficheros .vmdk no asociados a ninguna VM ni plantilla registrada en vCenter"
    }
}

function Invoke-ModuleAction {
    param($VIServer)

    $Results = @()

    # Recopilar todas las rutas de discos registradas en VMs y Plantillas
    $RegisteredPaths = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)

    $AllVMs = Get-VM -Server $VIServer
    foreach ($VM in $AllVMs) {
        foreach ($LayoutFile in $VM.ExtensionData.LayoutEx.File) {
            if ($LayoutFile.Name -like "*.vmdk") {
                [void]$RegisteredPaths.Add($LayoutFile.Name.Trim())
            }
        }
    }

    $AllTemplates = Get-Template -Server $VIServer -ErrorAction SilentlyContinue
    foreach ($Tpl in $AllTemplates) {
        foreach ($LayoutFile in $Tpl.ExtensionData.LayoutEx.File) {
            if ($LayoutFile.Name -like "*.vmdk") {
                [void]$RegisteredPaths.Add($LayoutFile.Name.Trim())
            }
        }
    }

    # Escanear Datastores activos (excluyendo locales o de solo lectura)
    $Datastores = Get-Datastore -Server $VIServer | Where-Object { $_.State -eq "Available" -and $_.Type -eq "VMFS" }

    foreach ($DS in $Datastores) {
        try {
            $DsBrowser = Get-View -Id $DS.ExtensionData.Browser -Server $VIServer
            $SearchSpec = New-Object VMware.Vim.HostDatastoreBrowserSearchSpec
            $SearchSpec.MatchPattern = @("*.vmdk")
            $SearchSpec.Details = New-Object VMware.Vim.FileQueryFlags
            $SearchSpec.Details.FileSize = $true
            $SearchSpec.Details.Modification = $true

            $SearchResults = $DsBrowser.SearchDatastoreSubFolders("[$($DS.Name)]", $SearchSpec)

            foreach ($Folder in $SearchResults) {
                if ($Folder.FolderPath -match '\.snapshot|\.vSphere-HA|\.naa\.|contentlib') { continue }

                foreach ($File in $Folder.File) {
                    $FileName = $File.Path
                    if ($FileName -match '-(flat|delta|sesparse|ctk|rdm|rdmp)\.vmdk$') { continue }

                    $Separator = if ($Folder.FolderPath.EndsWith("]")) { " " } else { "/" }
                    $FullPath = "$($Folder.FolderPath)$Separator$FileName"

                    if (-not $RegisteredPaths.Contains($FullPath)) {
                        $SizeGB = [math]::Round(($File.FileSize / 1GB), 2)
                        $ModDate = $File.Modification.ToLocalTime().ToString("yyyy-MM-dd")
                        $Results += [PSCustomObject]@{
                            Estado   = "PRECAUCIÓN"
                            Tipo     = "VMDK Huérfano"
                            Elemento = $FullPath
                            Detalle  = "Disco no registrado en ninguna VM/Plantilla | Tamaño: $SizeGB GB | Última mod.: $ModDate"
                        }
                    }
                }
            }
        }
        catch {
            $Results += [PSCustomObject]@{
                Estado   = "PRECAUCIÓN"
                Tipo     = "Datastore"
                Elemento = $DS.Name
                Detalle  = "No se pudo explorar el datastore: $_"
            }
        }
    }

    if ($Results.Count -eq 0) {
        $Results += [PSCustomObject]@{
            Estado   = "OK"
            Tipo     = "Almacenamiento VMFS"
            Elemento = "Todos los Datastores"
            Detalle  = "No se han detectado discos .vmdk huérfanos sin registrar en vCenter."
        }
    }

    return $Results
}

Export-ModuleMember -Function Get-ModuleMetadata, Invoke-ModuleAction
