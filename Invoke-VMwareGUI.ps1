<#
.SYNOPSIS
    Interfaz Gráfica (WinForms) para la gestión y auditoría modular de VMware vSphere.
.DESCRIPTION
    Carga dinámicamente los módulos de la carpeta Modules\, oculta la consola de PowerShell al iniciar,
    ofrece un selector desplegable (ComboBox editable) con la lista habitual de vCenters desde Config\vcenters.txt,
    solicita credenciales mediante una ventana GUI dedicada (sin usuario pre-rellenado),
    muestra los resultados en un DataGridView con búsqueda rápida en tiempo real, selección múltiple,
    código de colores, exportación a CSV y resolución interactiva para:
      - Unidades CD-ROM (Desconectar/Desmontar o Eliminar en VMs seleccionadas)
      - Snapshots (Eliminar en VMs seleccionadas)
      - Seguridad ESXi / SSH y Shell (Iniciar/Detener SSH y/o ESXi Shell de forma independiente)
      - Consolidación de Discos (Consolidar discos delta en VMs seleccionadas)
      - Afinidad DRS CPD / Stretched Cluster (Reubicar individual o masivamente VMs al grupo ESXi de su Site)
#>

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

# Ocultar la ventana de consola de PowerShell al iniciar la GUI
Add-Type -Name WinConsole -Namespace Win32 -MemberDefinition '
    [DllImport("Kernel32.dll")]
    public static extern IntPtr GetConsoleWindow();
    [DllImport("user32.dll")]
    public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
'
$ConsolePtr = [Win32.WinConsole]::GetConsoleWindow()
if ($ConsolePtr -ne [IntPtr]::Zero) {
    [Win32.WinConsole]::ShowWindow($ConsolePtr, 0) | Out-Null
}

# ==============================================================================
# 0. CONFIGURACIÓN GLOBAL, VERSIÓN Y RUTAS
# ==============================================================================
$ErrorActionPreference = "Stop"
###Set-PowerCLIConfiguration -InvalidCertificateAction Ignore -Scope Session -Confirm:$false | Out-Null

$Script:AppVersion = "v14"

$BaseDir = if ($PSScriptRoot) {
    $PSScriptRoot
} elseif ($MyInvocation.MyCommand.Path) {
    Split-Path -Parent $MyInvocation.MyCommand.Path
} else {
    (Get-Location).Path
}

$ModulesDir    = Join-Path -Path $BaseDir -ChildPath "Modules"
$ReportsDir    = Join-Path -Path $BaseDir -ChildPath "Reports"
$ConfigDir     = Join-Path -Path $BaseDir -ChildPath "Config"
$VCListFile    = Join-Path -Path $ConfigDir -ChildPath "vcenters.txt"
$InventoryFile = Join-Path -Path $ConfigDir -ChildPath "inventario.txt"

$Script:CurrentVIServer   = $null
$Script:LastResults       = @()
$Script:CurrentTable      = $null
$Script:LastUser          = ""
$Script:CurrentModuleName = "General"
$Script:ActiveModuleData  = $null

# ==============================================================================
# FUNCIÓN: CARGA DE LISTA DE VCENTERS HABITUALES
# ==============================================================================
function Get-HabitualvCenters {
    $DefaultList = @(
        "vcenter01.dominio.local",
        "vcenter02.test.local"
    )

    if (Test-Path -Path $VCListFile) {
        try {
            $Items = Get-Content -Path $VCListFile -ErrorAction Stop |
                     Where-Object { $_ -notmatch '^\s*#' -and $_ -match '\S' } |
                     ForEach-Object { $_.Trim() } |
                     Select-Object -Unique
            if ($Items) { return @($Items) }
        }
        catch {
            Write-Warning "No se pudo leer $VCListFile : $_"
        }
    }

    if (Test-Path -Path $InventoryFile) {
        try {
            $Items = Get-Content -Path $InventoryFile -ErrorAction Stop |
                     Where-Object { $_ -notmatch '^\s*#' -and $_ -match '\S' } |
                     ForEach-Object { ($_ -split ',')[0].Trim() } |
                     Where-Object { $_ -ne '' } |
                     Select-Object -Unique
            if ($Items) { return @($Items) }
        }
        catch {
            Write-Warning "No se pudo leer $InventoryFile : $_"
        }
    }

    try {
        if (-not (Test-Path -Path $ConfigDir)) {
            New-Item -ItemType Directory -Path $ConfigDir -Force -ErrorAction Stop | Out-Null
        }
        $Header = @(
            "# Lista habitual de servidores vCenter (uno por línea)",
            "# También puedes escribir cualquier otro servidor directamente en el desplegable de la GUI"
        ) + $DefaultList
        $Header | Set-Content -Path $VCListFile -Encoding UTF8 -ErrorAction Stop
    }
    catch {
        # Continúa sin fallar si la carpeta es de solo lectura
    }

    return $DefaultList
}

# ==============================================================================
# FUNCIÓN: FORMATEO LIMPIO DEL NOMBRE VISUAL DE LOS MÓDULOS
# ==============================================================================
function Get-CleanModuleLabel {
    param (
        [string]$RawTitle,
        [string]$FileBaseName
    )

    $KnownTitles = @{
        "01_HealthStatus"         = "Estado de Salud Global"
        "02_PreUpgradeCheck"      = "Comprobación Pre-Upgrade"
        "03_VMToolsHardware"      = "VMware Tools y Hardware VM"
        "04_CDROMCheck"           = "Auditoría Unidades CD-ROM"
        "05_DRSSiteAudit"         = "Auditoría Afinidad DRS CPD"
        "13_ESXiHardwareHealth"   = "Sensores Hardware ESXi"
        "14_OrphanedVMDKs"        = "Discos VMDK Huérfanos"
        "15_VMKernelAndFirewall"  = "Seguridad ESXi y Firewall"
        "16_DiskConsolidation"    = "Consolidación de Discos"
        "17_VeeamBackupAudit"     = "Auditoría Backups Veeam"

    }

    if ([string]::IsNullOrWhiteSpace($RawTitle) -or $RawTitle -eq $FileBaseName) {
        if ($KnownTitles.ContainsKey($FileBaseName)) {
            return $KnownTitles[$FileBaseName]
        }
        $Clean = $FileBaseName -replace '^\d+[_\-\s]*', ''
        $Clean = $Clean -replace '[_\-]+', ' '
        $Clean = $Clean -creplace '([a-z])([A-Z])', '$1 $2'
        return $Clean.Trim()
    }

    return $RawTitle.Trim()
}

# ==============================================================================
# FUNCIÓN: DETERMINAR EL MODO DE RESOLUCIÓN DEL MÓDULO ACTIVO
# ==============================================================================
function Get-ModuleResolutionMode {
    param (
        [string]$ModuleName,
        [string]$DisplayTitle
    )

    $Combined = "$ModuleName $DisplayTitle"
    if ($Combined -match 'CDROM|CD-ROM|CD_ROM') {
        return "CDROM"
    }
    if ($Combined -match 'Snapshot') {
        return "SNAPSHOT"
    }
    if ($Combined -match 'VMKernelAndFirewall|Seguridad ESXi|SSH|Shell') {
        return "SSH_SHELL"
    }
    if ($Combined -match 'DiskConsolidation|Consolidaci') {
        return "CONSOLIDATE"
    }
    if ($Combined -match 'DRSSiteAudit|Afinidad DRS') {
        return "DRS_SITE"
    }
    return "NONE"
}
# ==============================================================================
# FUNCIÓN AUXILIAR: APLICAR COLORES SEGÚN SEVERIDAD EN EL DATAGRIDVIEW
# ==============================================================================
function Update-GridRowColors {
    foreach ($GridRow in $Grid.Rows) {
        if ($GridRow.Cells.Count -eq 0) { continue }
        $St = [string]$GridRow.Cells[0].Value
        if ($St -match "CRÍTICO|NO RECOMENDADO|NO EJECUTAR|ERROR|ALERTA") {
            $GridRow.DefaultCellStyle.BackColor = [System.Drawing.Color]::FromArgb(253, 237, 236)
            $GridRow.DefaultCellStyle.ForeColor = [System.Drawing.Color]::FromArgb(146, 43, 33)
        }
        elseif ($St -match "PRECAUCIÓN|DESACTUALIZADO|CONECTADO") {
            $GridRow.DefaultCellStyle.BackColor = [System.Drawing.Color]::FromArgb(254, 249, 231)
            $GridRow.DefaultCellStyle.ForeColor = [System.Drawing.Color]::FromArgb(125, 102, 8)
        }
        elseif ($St -match "OK|APTO|RECOMENDADO") {
            $GridRow.DefaultCellStyle.BackColor = [System.Drawing.Color]::FromArgb(234, 250, 241)
            $GridRow.DefaultCellStyle.ForeColor = [System.Drawing.Color]::FromArgb(24, 106, 59)
        }
    }
}

# ==============================================================================
# FUNCIÓN AUXILIAR: FILTRAR TABLA EN TIEMPO REAL
# ==============================================================================
function Invoke-ApplyGridFilter {
    if ($null -eq $Script:CurrentTable) { return }

    $Query = $TxtSearch.Text.Trim()
    if ([string]::IsNullOrWhiteSpace($Query)) {
        $Script:CurrentTable.DefaultView.RowFilter = ""
    }
    else {
        $SafeQuery = $Query -replace "'", "''" -replace '\[', '[[]' -replace '%', '[%]' -replace '\*', '[*]'
        $Clauses = @()
        foreach ($Col in $Script:CurrentTable.Columns) {
            $ColName = $Col.ColumnName -replace '\]', ']]'
            $Clauses += "CONVERT([$ColName], 'System.String') LIKE '%$SafeQuery%'"
        }
        $Script:CurrentTable.DefaultView.RowFilter = ($Clauses -join " OR ")
    }

    $Grid.ClearSelection()
    Update-GridRowColors
}

# ==============================================================================
# FUNCIÓN AUXILIAR: EXTRAER ENTRADAS SELECCIONADAS DE LA TABLA
# ==============================================================================
function Get-SelectedTargetEntries {
    $SelectedItems = @()
    foreach ($Row in $Grid.SelectedRows) {
        if ($Row.DataBoundItem -is [System.Data.DataRowView]) {
            $DataRow = $Row.DataBoundItem.Row
            $ObjHash = [ordered]@{}
            foreach ($Col in $Script:CurrentTable.Columns) {
                $ObjHash[$Col.ColumnName] = $DataRow[$Col.ColumnName]
            }
            $SelectedItems += [PSCustomObject]$ObjHash
        }
        else {
            $RowIdx = $Row.Index
            if ($RowIdx -ge 0 -and $RowIdx -lt $Script:LastResults.Count) {
                $SelectedItems += $Script:LastResults[$RowIdx]
            }
        }
    }

    $TargetEntries = @()
    foreach ($Item in $SelectedItems) {
        $Props = $Item.PSObject.Properties
        $EntityVal   = $null
        $SnapNameVal = $null

        foreach ($ColName in @("VM", "Host", "ESXi", "Elemento", "Maquina", "Servidor", "Name", "Nombre")) {
            if ($Props[$ColName] -and -not [string]::IsNullOrWhiteSpace($Props[$ColName].Value)) {
                $RawVal = [string]$Props[$ColName].Value
                if ($RawVal -match '^(.+?)\s*->\s*(.+)$') {
                    $EntityVal   = $Matches[1].Trim()
                    $SnapNameVal = $Matches[2].Trim()
                } else {
                    $EntityVal = $RawVal.Trim()
                }
                break
            }
        }

        foreach ($SnapCol in @("Snapshot", "SnapshotName", "NombreSnapshot")) {
            if ($Props[$SnapCol] -and -not [string]::IsNullOrWhiteSpace($Props[$SnapCol].Value)) {
                $SnapNameVal = ([string]$Props[$SnapCol].Value).Trim()
                break
            }
        }

        if ($EntityVal) {
            $TargetEntries += [PSCustomObject]@{
                Name         = $EntityVal
                SnapshotName = $SnapNameVal
                Detalle      = if ($Props["Detalle"]) { [string]$Props["Detalle"].Value } else { "" }
            }
        }
    }

    return $TargetEntries
}

# ==============================================================================
# FUNCIÓN: VENTANA DE LOGIN PERSONALIZADA (SIN USUARIO PREDEFINIDO)
# ==============================================================================
function Show-vCenterLoginDialog {
    param (
        [string]$vCenterName = "vCenter",
        [string]$DefaultUser = ""
    )

    $LoginForm = New-Object System.Windows.Forms.Form
    $LoginForm.Text = "Autenticación en $vCenterName"
    $LoginForm.ClientSize = New-Object System.Drawing.Size(380, 195)
    $LoginForm.StartPosition = "CenterParent"
    $LoginForm.FormBorderStyle = "FixedDialog"
    $LoginForm.MaximizeBox = $false
    $LoginForm.MinimizeBox = $false
    $LoginForm.TopMost = $true
    $LoginForm.BackColor = [System.Drawing.Color]::White
    $LoginForm.ForeColor = [System.Drawing.Color]::Black

    $LblUser = New-Object System.Windows.Forms.Label
    $LblUser.Text = "Usuario (ej. usuario@dominio.local o DOMINIO\usuario):"
    $LblUser.Font = New-Object System.Drawing.Font("Segoe UI", 9)
    $LblUser.ForeColor = [System.Drawing.Color]::Black
    $LblUser.Location = New-Object System.Drawing.Point(20, 18)
    $LblUser.Size = New-Object System.Drawing.Size(340, 22)
    $LoginForm.Controls.Add($LblUser)

    $TxtUser = New-Object System.Windows.Forms.TextBox
    $TxtUser.Font = New-Object System.Drawing.Font("Segoe UI", 9.5)
    $TxtUser.ForeColor = [System.Drawing.Color]::Black
    $TxtUser.BackColor = [System.Drawing.Color]::White
    $TxtUser.Location = New-Object System.Drawing.Point(20, 42)
    $TxtUser.Size = New-Object System.Drawing.Size(340, 25)
    $TxtUser.Text = $DefaultUser
    $LoginForm.Controls.Add($TxtUser)

    $LblPass = New-Object System.Windows.Forms.Label
    $LblPass.Text = "Contraseña:"
    $LblPass.Font = New-Object System.Drawing.Font("Segoe UI", 9)
    $LblPass.ForeColor = [System.Drawing.Color]::Black
    $LblPass.Location = New-Object System.Drawing.Point(20, 78)
    $LblPass.Size = New-Object System.Drawing.Size(340, 22)
    $LoginForm.Controls.Add($LblPass)

    $TxtPass = New-Object System.Windows.Forms.TextBox
    $TxtPass.Font = New-Object System.Drawing.Font("Segoe UI", 9.5)
    $TxtPass.ForeColor = [System.Drawing.Color]::Black
    $TxtPass.BackColor = [System.Drawing.Color]::White
    $TxtPass.Location = New-Object System.Drawing.Point(20, 102)
    $TxtPass.Size = New-Object System.Drawing.Size(340, 25)
    $TxtPass.UseSystemPasswordChar = $true
    $LoginForm.Controls.Add($TxtPass)

    $BtnOk = New-Object System.Windows.Forms.Button
    $BtnOk.Text = "Conectar"
    $BtnOk.Font = New-Object System.Drawing.Font("Segoe UI", 9)
    $BtnOk.Location = New-Object System.Drawing.Point(185, 145)
    $BtnOk.Size = New-Object System.Drawing.Size(85, 30)
    $BtnOk.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $LoginForm.AcceptButton = $BtnOk
    $LoginForm.Controls.Add($BtnOk)

    $BtnCancel = New-Object System.Windows.Forms.Button
    $BtnCancel.Text = "Cancelar"
    $BtnCancel.Font = New-Object System.Drawing.Font("Segoe UI", 9)
    $BtnCancel.Location = New-Object System.Drawing.Point(275, 145)
    $BtnCancel.Size = New-Object System.Drawing.Size(85, 30)
    $BtnCancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $LoginForm.CancelButton = $BtnCancel
    $LoginForm.Controls.Add($BtnCancel)

    $LoginForm.Add_Shown({
        if ([string]::IsNullOrWhiteSpace($TxtUser.Text)) {
            $TxtUser.Select()
        } else {
            $TxtPass.Select()
        }
    })

    $DialogResult = $LoginForm.ShowDialog()
    if ($DialogResult -eq [System.Windows.Forms.DialogResult]::OK) {
        if ([string]::IsNullOrWhiteSpace($TxtUser.Text) -or [string]::IsNullOrEmpty($TxtPass.Text)) {
            [System.Windows.Forms.MessageBox]::Show("Debes introducir usuario y contraseña.", "Datos incompletos", "OK", "Warning") | Out-Null
            return $null
        }
        $SecurePass = ConvertTo-SecureString $TxtPass.Text -AsPlainText -Force
        return New-Object System.Management.Automation.PSCredential($TxtUser.Text.Trim(), $SecurePass)
    }

    return $null
}

# ==============================================================================
# FUNCIÓN: DIÁLOGO INTERACTIVO PARA INICIAR / DETENER SSH Y ESXi SHELL INDEPENDIENTES
# ==============================================================================
function Show-SSHControlDialog {
    param (
        [string[]]$SelectedHosts = @()
    )

    $Dlg = New-Object System.Windows.Forms.Form
    $Dlg.Text = "Gestión de Servicios SSH y ESXi Shell"
    $Dlg.ClientSize = New-Object System.Drawing.Size(445, 330)
    $Dlg.StartPosition = "CenterParent"
    $Dlg.FormBorderStyle = "FixedDialog"
    $Dlg.MaximizeBox = $false
    $Dlg.MinimizeBox = $false
    $Dlg.TopMost = $true
    $Dlg.BackColor = [System.Drawing.Color]::White
    $Dlg.ForeColor = [System.Drawing.Color]::Black

    $LblTitle = New-Object System.Windows.Forms.Label
    $LblTitle.Text = "Selecciona los servicios, el alcance de hosts ESXi y la acción a ejecutar:"
    $LblTitle.Font = New-Object System.Drawing.Font("Segoe UI", 9.5, [System.Drawing.FontStyle]::Bold)
    $LblTitle.Location = New-Object System.Drawing.Point(18, 14)
    $LblTitle.Size = New-Object System.Drawing.Size(410, 32)
    $Dlg.Controls.Add($LblTitle)

    $GrpServices = New-Object System.Windows.Forms.GroupBox
    $GrpServices.Text = "1. Servicios a gestionar (selección individual o ambos)"
    $GrpServices.Font = New-Object System.Drawing.Font("Segoe UI", 9)
    $GrpServices.Location = New-Object System.Drawing.Point(18, 50)
    $GrpServices.Size = New-Object System.Drawing.Size(408, 62)
    $Dlg.Controls.Add($GrpServices)

    $ChkSSH = New-Object System.Windows.Forms.CheckBox
    $ChkSSH.Text = "SSH (TSM-SSH)"
    $ChkSSH.Font = New-Object System.Drawing.Font("Segoe UI", 9, [System.Drawing.FontStyle]::Bold)
    $ChkSSH.Location = New-Object System.Drawing.Point(18, 25)
    $ChkSSH.Size = New-Object System.Drawing.Size(160, 24)
    $ChkSSH.Checked = $true
    $GrpServices.Controls.Add($ChkSSH)

    $ChkShell = New-Object System.Windows.Forms.CheckBox
    $ChkShell.Text = "ESXi Shell (TSM)"
    $ChkShell.Font = New-Object System.Drawing.Font("Segoe UI", 9, [System.Drawing.FontStyle]::Bold)
    $ChkShell.Location = New-Object System.Drawing.Point(205, 25)
    $ChkShell.Size = New-Object System.Drawing.Size(180, 24)
    $ChkShell.Checked = $true
    $GrpServices.Controls.Add($ChkShell)

    $GrpScope = New-Object System.Windows.Forms.GroupBox
    $GrpScope.Text = "2. Alcance de servidores ESXi"
    $GrpScope.Font = New-Object System.Drawing.Font("Segoe UI", 9)
    $GrpScope.Location = New-Object System.Drawing.Point(18, 120)
    $GrpScope.Size = New-Object System.Drawing.Size(408, 82)
    $Dlg.Controls.Add($GrpScope)

    $RbSelected = New-Object System.Windows.Forms.RadioButton
    $RbSelected.Text = "Solo los hosts seleccionados en la tabla ($($SelectedHosts.Count) host(s))"
    $RbSelected.Location = New-Object System.Drawing.Point(18, 23)
    $RbSelected.Size = New-Object System.Drawing.Size(375, 22)
    $RbSelected.Enabled = ($SelectedHosts.Count -gt 0)
    $GrpScope.Controls.Add($RbSelected)

    $RbAll = New-Object System.Windows.Forms.RadioButton
    $RbAll.Text = "TODOS los hosts ESXi del vCenter conectado"
    $RbAll.Location = New-Object System.Drawing.Point(18, 49)
    $RbAll.Size = New-Object System.Drawing.Size(375, 22)
    $GrpScope.Controls.Add($RbAll)

    if ($SelectedHosts.Count -gt 0) {
        $RbSelected.Checked = $true
    } else {
        $RbAll.Checked = $true
    }
    $ChkPolicy = New-Object System.Windows.Forms.CheckBox
    $ChkPolicy.Text = "Actualizar también política de arranque ('on' al iniciar / 'off' al detener)"
    $ChkPolicy.Font = New-Object System.Drawing.Font("Segoe UI", 8.8)
    $ChkPolicy.Location = New-Object System.Drawing.Point(18, 212)
    $ChkPolicy.Size = New-Object System.Drawing.Size(410, 24)
    $ChkPolicy.Checked = $true
    $Dlg.Controls.Add($ChkPolicy)

    $Script:SSHDialogChoice = $null

    $GetSelectedKeys = {
        $Keys = @()
        if ($ChkSSH.Checked)   { $Keys += "TSM-SSH" }
        if ($ChkShell.Checked) { $Keys += "TSM" }
        return $Keys
    }

    $BtnStart = New-Object System.Windows.Forms.Button
    $BtnStart.Text = "Iniciar Seleccionados"
    $BtnStart.Font = New-Object System.Drawing.Font("Segoe UI", 9, [System.Drawing.FontStyle]::Bold)
    $BtnStart.BackColor = [System.Drawing.Color]::FromArgb(39, 174, 96)
    $BtnStart.ForeColor = [System.Drawing.Color]::White
    $BtnStart.FlatStyle = "Flat"
    $BtnStart.FlatAppearance.BorderSize = 0
    $BtnStart.Location = New-Object System.Drawing.Point(18, 255)
    $BtnStart.Size = New-Object System.Drawing.Size(150, 36)
    $BtnStart.Add_Click({
        $Keys = & $GetSelectedKeys
        if ($Keys.Count -eq 0) {
            [System.Windows.Forms.MessageBox]::Show("Marca al menos un servicio (SSH o ESXi Shell).", "Ningún servicio marcado", "OK", "Warning") | Out-Null
            return
        }
        $Script:SSHDialogChoice = [PSCustomObject]@{
            Action       = "Start"
            ServiceKeys  = $Keys
            Scope        = if ($RbSelected.Checked) { "Selected" } else { "All" }
            UpdatePolicy = $ChkPolicy.Checked
        }
        $Dlg.DialogResult = [System.Windows.Forms.DialogResult]::OK
        $Dlg.Close()
    })
    $Dlg.Controls.Add($BtnStart)

    $BtnStop = New-Object System.Windows.Forms.Button
    $BtnStop.Text = "Detener Seleccionados"
    $BtnStop.Font = New-Object System.Drawing.Font("Segoe UI", 9, [System.Drawing.FontStyle]::Bold)
    $BtnStop.BackColor = [System.Drawing.Color]::FromArgb(192, 57, 43)
    $BtnStop.ForeColor = [System.Drawing.Color]::White
    $BtnStop.FlatStyle = "Flat"
    $BtnStop.FlatAppearance.BorderSize = 0
    $BtnStop.Location = New-Object System.Drawing.Point(176, 255)
    $BtnStop.Size = New-Object System.Drawing.Size(155, 36)
    $BtnStop.Add_Click({
        $Keys = & $GetSelectedKeys
        if ($Keys.Count -eq 0) {
            [System.Windows.Forms.MessageBox]::Show("Marca al menos un servicio (SSH o ESXi Shell).", "Ningún servicio marcado", "OK", "Warning") | Out-Null
            return
        }
        $Script:SSHDialogChoice = [PSCustomObject]@{
            Action       = "Stop"
            ServiceKeys  = $Keys
            Scope        = if ($RbSelected.Checked) { "Selected" } else { "All" }
            UpdatePolicy = $ChkPolicy.Checked
        }
        $Dlg.DialogResult = [System.Windows.Forms.DialogResult]::OK
        $Dlg.Close()
    })
    $Dlg.Controls.Add($BtnStop)

    $BtnClose = New-Object System.Windows.Forms.Button
    $BtnClose.Text = "Cancelar"
    $BtnClose.Font = New-Object System.Drawing.Font("Segoe UI", 9)
    $BtnClose.Location = New-Object System.Drawing.Point(339, 255)
    $BtnClose.Size = New-Object System.Drawing.Size(87, 36)
    $BtnClose.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $Dlg.CancelButton = $BtnClose
    $Dlg.Controls.Add($BtnClose)

    if ($Dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        return $Script:SSHDialogChoice
    }
    return $null
}

# ==============================================================================
# 1. CONSTRUCCIÓN DE LA INTERFAZ PRINCIPAL
# ==============================================================================
$Form = New-Object System.Windows.Forms.Form
$Form.Text = "Consola de Administración y Auditoría VMware vSphere ($($Script:AppVersion))"
$Form.Size = New-Object System.Drawing.Size(1200, 750)
$Form.StartPosition = "CenterScreen"
$Form.MinimumSize = New-Object System.Drawing.Size(980, 620)
$Form.Font = New-Object System.Drawing.Font("Segoe UI", 9.5)

# Panel Superior (Conexión vCenter + Etiqueta de Versión a la derecha)
$TopPanel = New-Object System.Windows.Forms.Panel
$TopPanel.Dock = "Top"
$TopPanel.Height = 62
$TopPanel.BackColor = [System.Drawing.Color]::FromArgb(30, 55, 90)
$Form.Controls.Add($TopPanel)

$LblVC = New-Object System.Windows.Forms.Label
$LblVC.Text = "vCenter Server:"
$LblVC.ForeColor = [System.Drawing.Color]::White
$LblVC.BackColor = [System.Drawing.Color]::Transparent
$LblVC.Font = New-Object System.Drawing.Font("Segoe UI", 9.5, [System.Drawing.FontStyle]::Bold)
$LblVC.Location = New-Object System.Drawing.Point(15, 20)
$LblVC.AutoSize = $true
$TopPanel.Controls.Add($LblVC)

$CmbVC = New-Object System.Windows.Forms.ComboBox
$CmbVC.Location = New-Object System.Drawing.Point(130, 17)
$CmbVC.Size = New-Object System.Drawing.Size(250, 26)
$CmbVC.Font = New-Object System.Drawing.Font("Segoe UI", 9.5)
$CmbVC.ForeColor = [System.Drawing.Color]::Black
$CmbVC.BackColor = [System.Drawing.Color]::White
$CmbVC.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDown
$CmbVC.AutoCompleteMode = [System.Windows.Forms.AutoCompleteMode]::SuggestAppend
$CmbVC.AutoCompleteSource = [System.Windows.Forms.AutoCompleteSource]::ListItems

$HabitualVCs = Get-HabitualvCenters
foreach ($VCItem in $HabitualVCs) {
    [void]$CmbVC.Items.Add($VCItem)
}
if ($CmbVC.Items.Count -gt 0) {
    $CmbVC.SelectedIndex = 0
}
$TopPanel.Controls.Add($CmbVC)

$BtnConnect = New-Object System.Windows.Forms.Button
$BtnConnect.Text = "Conectar"
$BtnConnect.Location = New-Object System.Drawing.Point(390, 15)
$BtnConnect.Size = New-Object System.Drawing.Size(95, 30)
$BtnConnect.BackColor = [System.Drawing.Color]::FromArgb(46, 134, 193)
$BtnConnect.ForeColor = [System.Drawing.Color]::White
$BtnConnect.FlatStyle = "Flat"
$BtnConnect.FlatAppearance.BorderSize = 0
$TopPanel.Controls.Add($BtnConnect)

$BtnDisconnect = New-Object System.Windows.Forms.Button
$BtnDisconnect.Text = "Desconectar"
$BtnDisconnect.Location = New-Object System.Drawing.Point(493, 15)
$BtnDisconnect.Size = New-Object System.Drawing.Size(100, 30)
$BtnDisconnect.BackColor = [System.Drawing.Color]::FromArgb(192, 57, 43)
$BtnDisconnect.ForeColor = [System.Drawing.Color]::White
$BtnDisconnect.FlatStyle = "Flat"
$BtnDisconnect.FlatAppearance.BorderSize = 0
$BtnDisconnect.Enabled = $false
$TopPanel.Controls.Add($BtnDisconnect)

$LblConnStatus = New-Object System.Windows.Forms.Label
$LblConnStatus.Text = "Estado: Desconectado"
$LblConnStatus.ForeColor = [System.Drawing.Color]::FromArgb(255, 230, 150)
$LblConnStatus.BackColor = [System.Drawing.Color]::Transparent
$LblConnStatus.Font = New-Object System.Drawing.Font("Segoe UI", 9.5, [System.Drawing.FontStyle]::Bold)
$LblConnStatus.Location = New-Object System.Drawing.Point(610, 20)
$LblConnStatus.AutoSize = $true
$TopPanel.Controls.Add($LblConnStatus)

$LblVersion = New-Object System.Windows.Forms.Label
$LblVersion.Text = "Versión $($Script:AppVersion)"
$LblVersion.ForeColor = [System.Drawing.Color]::FromArgb(185, 205, 230)
$LblVersion.BackColor = [System.Drawing.Color]::Transparent
$LblVersion.Font = New-Object System.Drawing.Font("Segoe UI", 9, [System.Drawing.FontStyle]::Bold)
$LblVersion.AutoSize = $false
$LblVersion.Size = New-Object System.Drawing.Size(110, 24)
$LblVersion.TextAlign = [System.Drawing.ContentAlignment]::MiddleRight
$LblVersion.Location = New-Object System.Drawing.Point(($TopPanel.ClientSize.Width - 125), 19)
$LblVersion.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Right
$TopPanel.Controls.Add($LblVersion)
# Panel Izquierdo Contenedor (Cabecera fija + Scroll independiente)
$LeftPanel = New-Object System.Windows.Forms.Panel
$LeftPanel.Dock = "Left"
$LeftPanel.Width = 250
$LeftPanel.BackColor = [System.Drawing.Color]::FromArgb(242, 244, 247)
$LeftPanel.AutoScroll = $false
$Form.Controls.Add($LeftPanel)

$LeftHeaderPanel = New-Object System.Windows.Forms.Panel
$LeftHeaderPanel.Dock = "Top"
$LeftHeaderPanel.Height = 44
$LeftHeaderPanel.BackColor = [System.Drawing.Color]::FromArgb(242, 244, 247)
$LeftPanel.Controls.Add($LeftHeaderPanel)

$LblMenuTitle = New-Object System.Windows.Forms.Label
$LblMenuTitle.Text = "MÓDULOS DISPONIBLES"
$LblMenuTitle.Font = New-Object System.Drawing.Font("Segoe UI", 9.5, [System.Drawing.FontStyle]::Bold)
$LblMenuTitle.ForeColor = [System.Drawing.Color]::FromArgb(44, 62, 80)
$LblMenuTitle.BackColor = [System.Drawing.Color]::Transparent
$LblMenuTitle.Location = New-Object System.Drawing.Point(15, 14)
$LblMenuTitle.AutoSize = $true
$LeftHeaderPanel.Controls.Add($LblMenuTitle)

$ModulesScrollPanel = New-Object System.Windows.Forms.Panel
$ModulesScrollPanel.Dock = "Fill"
$ModulesScrollPanel.BackColor = [System.Drawing.Color]::FromArgb(242, 244, 247)
$ModulesScrollPanel.AutoScroll = $true
$ModulesScrollPanel.Padding = New-Object System.Windows.Forms.Padding(0, 0, 0, 12)
$LeftPanel.Controls.Add($ModulesScrollPanel)
$ModulesScrollPanel.BringToFront()

# Panel Central (Resultados, Búsqueda Rápida, Resolución y Exportación)
$MainPanel = New-Object System.Windows.Forms.Panel
$MainPanel.Dock = "Fill"
$MainPanel.Padding = New-Object System.Windows.Forms.Padding(10)
$MainPanel.BackColor = [System.Drawing.Color]::White
$Form.Controls.Add($MainPanel)
$MainPanel.BringToFront()

$SubHeaderPanel = New-Object System.Windows.Forms.Panel
$SubHeaderPanel.Dock = "Top"
$SubHeaderPanel.Height = 44
$SubHeaderPanel.BackColor = [System.Drawing.Color]::White
$MainPanel.Controls.Add($SubHeaderPanel)

# Etiqueta descriptiva con anclaje dinámico (evita superposición con botones)
$LblDesc = New-Object System.Windows.Forms.Label
$LblDesc.Text = "Selecciona o escribe un servidor vCenter, conéctate y elige un módulo a la izquierda."
$LblDesc.Font = New-Object System.Drawing.Font("Segoe UI", 9.5)
$LblDesc.ForeColor = [System.Drawing.Color]::FromArgb(33, 37, 41)
$LblDesc.BackColor = [System.Drawing.Color]::Transparent
$LblDesc.Location = New-Object System.Drawing.Point(4, 6)
$LblDesc.AutoSize = $false
$LblDesc.AutoEllipsis = $true
$LblDesc.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
$LblDesc.Size = New-Object System.Drawing.Size(($SubHeaderPanel.ClientSize.Width - 340), 34)
$LblDesc.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
$SubHeaderPanel.Controls.Add($LblDesc)

$ActionButtonsPanel = New-Object System.Windows.Forms.FlowLayoutPanel
$ActionButtonsPanel.Dock = "Right"
$ActionButtonsPanel.FlowDirection = "RightToLeft"
$ActionButtonsPanel.WrapContents = $false
$ActionButtonsPanel.AutoSize = $true
$ActionButtonsPanel.Padding = New-Object System.Windows.Forms.Padding(0, 4, 0, 4)
$SubHeaderPanel.Controls.Add($ActionButtonsPanel)

$BtnExport = New-Object System.Windows.Forms.Button
$BtnExport.Text = "Exportar CSV"
$BtnExport.Size = New-Object System.Drawing.Size(120, 32)
$BtnExport.Margin = New-Object System.Windows.Forms.Padding(8, 0, 0, 0)
$BtnExport.BackColor = [System.Drawing.Color]::FromArgb(39, 174, 96)
$BtnExport.ForeColor = [System.Drawing.Color]::White
$BtnExport.FlatStyle = "Flat"
$BtnExport.FlatAppearance.BorderSize = 0
$BtnExport.Enabled = $false
$ActionButtonsPanel.Controls.Add($BtnExport)

$BtnResolve = New-Object System.Windows.Forms.Button
$BtnResolve.Text = "Resolver Seleccionados"
$BtnResolve.Size = New-Object System.Drawing.Size(185, 32)
$BtnResolve.Margin = New-Object System.Windows.Forms.Padding(8, 0, 0, 0)
$BtnResolve.BackColor = [System.Drawing.Color]::FromArgb(211, 84, 0)
$BtnResolve.ForeColor = [System.Drawing.Color]::White
$BtnResolve.FlatStyle = "Flat"
$BtnResolve.FlatAppearance.BorderSize = 0
$BtnResolve.Visible = $false
$BtnResolve.Enabled = $false
$ActionButtonsPanel.Controls.Add($BtnResolve)

# Barra de filtro de búsqueda rápida encima de la tabla
$FilterPanel = New-Object System.Windows.Forms.Panel
$FilterPanel.Dock = "Top"
$FilterPanel.Height = 38
$FilterPanel.BackColor = [System.Drawing.Color]::FromArgb(248, 249, 250)
$MainPanel.Controls.Add($FilterPanel)
$FilterPanel.BringToFront()

$LblSearch = New-Object System.Windows.Forms.Label
$LblSearch.Text = "Filtro rápido:"
$LblSearch.Font = New-Object System.Drawing.Font("Segoe UI", 9, [System.Drawing.FontStyle]::Bold)
$LblSearch.ForeColor = [System.Drawing.Color]::FromArgb(73, 80, 87)
$LblSearch.Location = New-Object System.Drawing.Point(6, 10)
$LblSearch.AutoSize = $true
$FilterPanel.Controls.Add($LblSearch)

$TxtSearch = New-Object System.Windows.Forms.TextBox
$TxtSearch.Font = New-Object System.Drawing.Font("Segoe UI", 9)
$TxtSearch.ForeColor = [System.Drawing.Color]::Black
$TxtSearch.BackColor = [System.Drawing.Color]::White
$TxtSearch.Location = New-Object System.Drawing.Point(95, 7)
$TxtSearch.Size = New-Object System.Drawing.Size(340, 24)
$TxtSearch.Enabled = $false
$TxtSearch.Add_TextChanged({ Invoke-ApplyGridFilter })
$FilterPanel.Controls.Add($TxtSearch)

$BtnClearSearch = New-Object System.Windows.Forms.Button
$BtnClearSearch.Text = "Limpiar"
$BtnClearSearch.Font = New-Object System.Drawing.Font("Segoe UI", 8.5)
$BtnClearSearch.Location = New-Object System.Drawing.Point(442, 6)
$BtnClearSearch.Size = New-Object System.Drawing.Size(75, 25)
$BtnClearSearch.FlatStyle = "Flat"
$BtnClearSearch.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(206, 212, 218)
$BtnClearSearch.BackColor = [System.Drawing.Color]::White
$BtnClearSearch.ForeColor = [System.Drawing.Color]::FromArgb(73, 80, 87)
$BtnClearSearch.Enabled = $false
$BtnClearSearch.Add_Click({
    $TxtSearch.Clear()
    $TxtSearch.Focus()
})
$FilterPanel.Controls.Add($BtnClearSearch)

# Tabla Principal de Resultados
$Grid = New-Object System.Windows.Forms.DataGridView
$Grid.Dock = "Fill"
$Grid.ReadOnly = $true
$Grid.AllowUserToAddRows = $false
$Grid.AllowUserToDeleteRows = $false
$Grid.SelectionMode = "FullRowSelect"
$Grid.MultiSelect = $true
$Grid.AutoSizeColumnsMode = "Fill"
$Grid.RowHeadersVisible = $false
$Grid.BackgroundColor = [System.Drawing.Color]::White
$Grid.ForeColor = [System.Drawing.Color]::Black
$Grid.DefaultCellStyle.ForeColor = [System.Drawing.Color]::Black
$Grid.DefaultCellStyle.BackColor = [System.Drawing.Color]::White
$Grid.DefaultCellStyle.Font = New-Object System.Drawing.Font("Segoe UI", 9)
$Grid.ColumnHeadersDefaultCellStyle.Font = New-Object System.Drawing.Font("Segoe UI", 9.5, [System.Drawing.FontStyle]::Bold)
$Grid.ColumnHeadersDefaultCellStyle.ForeColor = [System.Drawing.Color]::Black
$Grid.ColumnHeadersDefaultCellStyle.BackColor = [System.Drawing.Color]::FromArgb(233, 236, 239)
$Grid.EnableHeadersVisualStyles = $false
$Grid.AutoSizeRowsMode = "AllCells"
$Grid.DefaultCellStyle.WrapMode = [System.Windows.Forms.DataGridViewTriState]::True
$Grid.BorderStyle = "Fixed3D"
$MainPanel.Controls.Add($Grid)
$Grid.BringToFront()

$Grid.Add_Sorted({ Update-GridRowColors })

$Grid.Add_SelectionChanged({
    if ($BtnResolve.Visible) {
        $Mode = [string]$BtnResolve.Tag
        if ($Mode -in @("SSH_SHELL", "DRS_SITE")) {
            $BtnResolve.Enabled = ($null -ne $Script:CurrentVIServer)
        } else {
            $BtnResolve.Enabled = ($Grid.SelectedRows.Count -gt 0)
        }
    }
})
# ==============================================================================
# FUNCIÓN AUXILIAR: EJECUTAR Y REFRESCAR UN MÓDULO EN LA TABLA
# ==============================================================================
function Invoke-RefreshActiveModule {
    param ($ModData)

    if (-not $ModData -or -not $Script:CurrentVIServer) { return }

    $Script:ActiveModuleData  = $ModData
    $Script:CurrentModuleName = $ModData.ModuleName
    $Form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
    $LblDesc.Text = "Ejecutando: $($ModData.Description)..."
    $Form.Refresh()

    try {
        $VIServerRef = $Script:CurrentVIServer
        $Data = & $ModData.ModuleObj.NewBoundScriptBlock({ param($vc) Invoke-ModuleAction -VIServer $vc }) $VIServerRef
        $Script:LastResults = @($Data)

        $Table = New-Object System.Data.DataTable
        if ($Script:LastResults.Count -gt 0) {
            $Script:LastResults[0].PSObject.Properties.Name | ForEach-Object {
                [void]$Table.Columns.Add($_)
            }
            foreach ($Row in $Script:LastResults) {
                $Dr = $Table.NewRow()
                foreach ($Prop in $Row.PSObject.Properties) {
                    $Dr[$Prop.Name] = $Prop.Value
                }
                [void]$Table.Rows.Add($Dr)
            }
        }

        $Script:CurrentTable = $Table
        $Grid.DataSource = $Table

        $HasRows = ($Script:LastResults.Count -gt 0)
        $TxtSearch.Enabled = $HasRows
        $BtnClearSearch.Enabled = $HasRows

        if (-not [string]::IsNullOrWhiteSpace($TxtSearch.Text)) {
            Invoke-ApplyGridFilter
        } else {
            $Grid.ClearSelection()
            Update-GridRowColors
        }

        if ($Grid.Columns.Count -ge 4) {
            $Grid.Columns[0].FillWeight = 20
            $Grid.Columns[1].FillWeight = 18
            $Grid.Columns[2].FillWeight = 24
            $Grid.Columns[3].FillWeight = 58
        }

        $ResMode = Get-ModuleResolutionMode -ModuleName $ModData.ModuleName -DisplayTitle $ModData.DisplayTitle
        $BtnResolve.Tag = $ResMode

        switch ($ResMode) {
            "CDROM" {
                $BtnResolve.Text = "Desmontar / Eliminar CD"
                $BtnResolve.Visible = $HasRows
                $BtnResolve.Enabled = $false
            }
            "SNAPSHOT" {
                $BtnResolve.Text = "Eliminar Snapshots Sel."
                $BtnResolve.Visible = $HasRows
                $BtnResolve.Enabled = $false
            }
            "SSH_SHELL" {
                $BtnResolve.Text = "Gestionar SSH / Shell"
                $BtnResolve.Visible = $true
                $BtnResolve.Enabled = $true
            }
            "CONSOLIDATE" {
                $BtnResolve.Text = "Consolidar Discos Sel."
                $BtnResolve.Visible = $HasRows
                $BtnResolve.Enabled = $false
            }
            "DRS_SITE" {
                $BtnResolve.Text = "Reubicar VMs a su Site"
                $BtnResolve.Visible = $HasRows
                $BtnResolve.Enabled = $HasRows
            }
            default {
                $BtnResolve.Visible = $false
                $BtnResolve.Enabled = $false
            }
        }

        $LblDesc.Text = "$($ModData.Description)  ($($Script:LastResults.Count) registros encontrados)"
        $BtnExport.Enabled = $HasRows
    }
    catch {
        [System.Windows.Forms.MessageBox]::Show("Error ejecutando el módulo $($ModData.DisplayTitle):`n$_", "Error de Ejecución", "OK", "Error") | Out-Null
        $LblDesc.Text = "Error en la ejecución de $($ModData.DisplayTitle)."
    }
    finally {
        $Form.Cursor = [System.Windows.Forms.Cursors]::Default
    }
}

# ==============================================================================
# 2. EVENTOS DE RESOLUCIÓN INTERACTIVA (CD-ROM, SNAPSHOTS, SSH, DISCOS, DRS)
# ==============================================================================
$BtnResolve.Add_Click({
    if (-not $Script:CurrentVIServer) { return }

    $Mode = [string]$BtnResolve.Tag
    $Entries = Get-SelectedTargetEntries

    if ($Mode -notin @("SSH_SHELL", "DRS_SITE") -and $Entries.Count -eq 0) {
        [System.Windows.Forms.MessageBox]::Show("Selecciona una o varias filas en la tabla antes de ejecutar la acción.", "Sin selección", "OK", "Information") | Out-Null
        return
    }

    # --- MODO A: RESOLUCIÓN DE UNIDADES CD-ROM ---
    if ($Mode -eq "CDROM") {
        $UniqueVMs = @($Entries | Select-Object -ExpandProperty Name -Unique)
        $Msg = "Has seleccionado $($UniqueVMs.Count) máquina(s) virtual(es):`n- $($UniqueVMs -join "`n- ")`n`n" +
               "¿Qué acción deseas realizar sobre sus unidades CD/DVD conectadas?`n" +
               "  • SÍ  = Desconectar y dejar en modo 'Dispositivo cliente' (Recomendado / Seguro)`n" +
               "  • NO  = Eliminar el hardware de unidad CD/DVD de la VM`n" +
               "  • CANCELAR = No hacer nada"

        $Choice = [System.Windows.Forms.MessageBox]::Show($Msg, "Resolver Unidades CD-ROM", "YesNoCancel", "Question")
        if ($Choice -eq [System.Windows.Forms.DialogResult]::Cancel) { return }

        $Form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
        $ActionLog = @()

        foreach ($VMName in $UniqueVMs) {
            try {
                $VM = Get-VM -Name $VMName -Server $Script:CurrentVIServer -ErrorAction Stop
                $CDs = Get-CDDrive -VM $VM -ErrorAction Stop
                if (-not $CDs) {
                    $ActionLog += "[INFO] $VMName : No tiene unidades CD-ROM."
                    continue
                }

                if ($Choice -eq [System.Windows.Forms.DialogResult]::Yes) {
                    foreach ($CD in $CDs) {
                        Set-CDDrive -CD $CD -NoMedia -StartConnected:$false -Confirm:$false -ErrorAction Stop | Out-Null
                    }
                    $ActionLog += "[OK] $VMName : CD-ROM desconectado y configurado en modo cliente."
                }
                elseif ($Choice -eq [System.Windows.Forms.DialogResult]::No) {
                    foreach ($CD in $CDs) {
                        Remove-CDDrive -CD $CD -Confirm:$false -ErrorAction Stop
                    }
                    $ActionLog += "[OK] $VMName : Unidad CD-ROM eliminada."
                }
            }
            catch {
                $ActionLog += "[ERROR] $VMName : $_"
            }
        }

        $Form.Cursor = [System.Windows.Forms.Cursors]::Default
        [System.Windows.Forms.MessageBox]::Show(($ActionLog -join "`n"), "Resultado Resolución CD-ROM", "OK", "Information") | Out-Null
        Invoke-RefreshActiveModule -ModData $Script:ActiveModuleData
    }

    # --- MODO B: ELIMINACIÓN DE SNAPSHOTS ---
    elseif ($Mode -eq "SNAPSHOT") {
        $DisplayList = foreach ($E in $Entries) {
            if ($E.SnapshotName) { "$($E.Name)  [Snapshot: $($E.SnapshotName)]" } else { "$($E.Name)  [Todos sus snapshots]" }
        }
        $Msg = "¿Confirmas que deseas ELIMINAR PERMANENTEMENTE los snapshots seleccionados?`n`n" +
               "Elementos seleccionados ($($Entries.Count)):`n- $($DisplayList -join "`n- ")`n`n" +
               "Esta operación consolidará los discos delta en segundo plano."

        $Confirm = [System.Windows.Forms.MessageBox]::Show($Msg, "Confirmar Eliminación de Snapshots", "YesNo", "Warning")
        if ($Confirm -ne [System.Windows.Forms.DialogResult]::Yes) { return }

        $Form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
        $ActionLog = @()

        foreach ($Entry in $Entries) {
            try {
                $VM = Get-VM -Name $Entry.Name -Server $Script:CurrentVIServer -ErrorAction Stop
                if ($Entry.SnapshotName) {
                    $Snaps = Get-Snapshot -VM $VM -Name $Entry.SnapshotName -ErrorAction Stop
                } else {
                    $Snaps = Get-Snapshot -VM $VM -ErrorAction Stop
                }

                if (-not $Snaps) {
                    $ActionLog += "[INFO] $($Entry.Name) : No se encontraron snapshots pendientes."
                    continue
                }

                foreach ($Sn in $Snaps) {
                    Remove-Snapshot -Snapshot $Sn -RemoveChildren:$false -Confirm:$false -ErrorAction Stop
                    $ActionLog += "[OK] $($Entry.Name) : Snapshot '$($Sn.Name)' eliminado."
                }
            }
            catch {
                $ActionLog += "[ERROR] $($Entry.Name) : $_"
            }
        }

        $Form.Cursor = [System.Windows.Forms.Cursors]::Default
        [System.Windows.Forms.MessageBox]::Show(($ActionLog -join "`n"), "Resultado Eliminación Snapshots", "OK", "Information") | Out-Null
        Invoke-RefreshActiveModule -ModData $Script:ActiveModuleData
    }
    # --- MODO C: GESTIÓN INDEPENDIENTE DE SSH Y ESXI SHELL ---
    elseif ($Mode -eq "SSH_SHELL") {
        $SelectedHostNames = @($Entries | Select-Object -ExpandProperty Name -Unique)
        $DialogChoice = Show-SSHControlDialog -SelectedHosts $SelectedHostNames
        if (-not $DialogChoice) { return }

        $Form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
        $ActionLog = @()

        try {
            if ($DialogChoice.Scope -eq "Selected") {
                $TargetHosts = @(Get-VMHost -Name $SelectedHostNames -Server $Script:CurrentVIServer -ErrorAction Stop)
            } else {
                $TargetHosts = @(Get-VMHost -Server $Script:CurrentVIServer -ErrorAction Stop | Sort-Object Name)
            }

            foreach ($VMHost in $TargetHosts) {
                $HostName = $VMHost.Name
                $Services = Get-VMHostService -VMHost $VMHost -ErrorAction SilentlyContinue | Where-Object { $DialogChoice.ServiceKeys -contains $_.Key }

                foreach ($Svc in $Services) {
                    $SvcLabel = if ($Svc.Key -eq "TSM-SSH") { "SSH (TSM-SSH)" } else { "ESXi Shell (TSM)" }
                    try {
                        if ($DialogChoice.Action -eq "Start") {
                            if (-not $Svc.Running) {
                                Start-VMHostService -HostService $Svc -Confirm:$false -ErrorAction Stop | Out-Null
                            }
                            if ($DialogChoice.UpdatePolicy -and $Svc.Policy -ne "on") {
                                Set-VMHostService -HostService $Svc -Policy "on" -Confirm:$false -ErrorAction Stop | Out-Null
                            }
                            $ActionLog += "[OK] $HostName : $SvcLabel INICIADO$(if ($DialogChoice.UpdatePolicy) { ' (Política: on)' })."
                        }
                        else {
                            if ($Svc.Running) {
                                Stop-VMHostService -HostService $Svc -Confirm:$false -ErrorAction Stop | Out-Null
                            }
                            if ($DialogChoice.UpdatePolicy -and $Svc.Policy -ne "off") {
                                Set-VMHostService -HostService $Svc -Policy "off" -Confirm:$false -ErrorAction Stop | Out-Null
                            }
                            $ActionLog += "[OK] $HostName : $SvcLabel DETENIDO$(if ($DialogChoice.UpdatePolicy) { ' (Política: off)' })."
                        }
                    }
                    catch {
                        $ActionLog += "[ERROR] $HostName ($SvcLabel) : $_"
                    }
                }
            }
        }
        catch {
            $ActionLog += "[ERROR GENERAL] $_"
        }

        $Form.Cursor = [System.Windows.Forms.Cursors]::Default
        [System.Windows.Forms.MessageBox]::Show(($ActionLog -join "`n"), "Resultado Gestión SSH / ESXi Shell", "OK", "Information") | Out-Null
        Invoke-RefreshActiveModule -ModData $Script:ActiveModuleData
    }

    # --- MODO D: CONSOLIDACIÓN DE DISCOS DELTA ---
    elseif ($Mode -eq "CONSOLIDATE") {
        $UniqueVMs = @($Entries | Select-Object -ExpandProperty Name -Unique)
        $Msg = "¿Confirmas que deseas CONSOLIDAR LOS DISCOS de las siguientes VMs?`n`n" +
               "VMs seleccionadas ($($UniqueVMs.Count)):`n- $($UniqueVMs -join "`n- ")"

        $Confirm = [System.Windows.Forms.MessageBox]::Show($Msg, "Confirmar Consolidación de Discos", "YesNo", "Question")
        if ($Confirm -ne [System.Windows.Forms.DialogResult]::Yes) { return }

        $Form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
        $ActionLog = @()

        foreach ($VMName in $UniqueVMs) {
            try {
                $VM = Get-VM -Name $VMName -Server $Script:CurrentVIServer -ErrorAction Stop
                $VM.ExtensionData.ConsolidateVMDisks()
                $ActionLog += "[OK] $VMName : Consolidación de discos completada."
            }
            catch {
                $ActionLog += "[ERROR] $VMName : $_"
            }
        }

        $Form.Cursor = [System.Windows.Forms.Cursors]::Default
        [System.Windows.Forms.MessageBox]::Show(($ActionLog -join "`n"), "Resultado Consolidación de Discos", "OK", "Information") | Out-Null
        Invoke-RefreshActiveModule -ModData $Script:ActiveModuleData
    }

    # --- MODO E: REUBICACIÓN EN STRETCHED CLUSTER (INDIVIDUAL O MASIVA) ---
    elseif ($Mode -eq "DRS_SITE") {
        $ActionableRows = @($Script:LastResults | Where-Object { $_.Estado -in @("CRÍTICO", "PRECAUCIÓN") -and $_.GrupoDestino -like "ESXi_*" })
        if ($ActionableRows.Count -eq 0) {
            [System.Windows.Forms.MessageBox]::Show("No hay VMs pendientes de reubicación o sincronización DRS.", "Cluster equilibrado", "OK", "Information") | Out-Null
            return
        }

        $SelectedRows = @()
        if ($Grid.SelectedRows.Count -gt 0) {
            $SelNames = @($Entries | Select-Object -ExpandProperty Name -Unique)
            $SelectedRows = @($ActionableRows | Where-Object { $SelNames -contains $_.VM })
        }

        $Msg = "¿Cómo deseas reubicar las VMs hacia el grupo de nodos ESXi de su Site?`n`n" +
               "  • SÍ  = Reubicar SOLO las seleccionadas en la tabla ($($SelectedRows.Count) VM(s))`n" +
               "  • NO  = Reubicar TODAS las VMs desubicadas ($($ActionableRows.Count) VM(s))`n" +
               "  • CANCELAR = No realizar cambios"

        $Choice = [System.Windows.Forms.MessageBox]::Show($Msg, "Reubicar VMs en Stretched Cluster", "YesNoCancel", "Question")
        if ($Choice -eq [System.Windows.Forms.DialogResult]::Cancel) { return }

        $Targets = if ($Choice -eq [System.Windows.Forms.DialogResult]::Yes) { $SelectedRows } else { $ActionableRows }
        if ($Targets.Count -eq 0) {
            [System.Windows.Forms.MessageBox]::Show("Selecciona al menos una fila en estado CRÍTICO o PRECAUCIÓN.", "Selección vacía", "OK", "Warning") | Out-Null
            return
        }

        $Form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
        $ActionLog = @()

        foreach ($Item in $Targets) {
            try {
                $VMObj = Get-VM -Name $Item.VM -Server $Script:CurrentVIServer -ErrorAction Stop
                $ClusterObj = $VMObj.VMHost.Parent
                $HostGrp = Get-DrsClusterGroup -Cluster $ClusterObj -Name $Item.GrupoDestino -Server $Script:CurrentVIServer -ErrorAction Stop

                $VMGrpName = $Item.GrupoDestino -replace '^ESXi_', 'GR_VM_'
                $VMGrp = Get-DrsClusterGroup -Cluster $ClusterObj -Name $VMGrpName -Server $Script:CurrentVIServer -ErrorAction SilentlyContinue
                if ($VMGrp -and ($VMGrp.Member.Id -notcontains $VMObj.Id)) {
                    Set-DrsClusterGroup -DrsClusterGroup $VMGrp -VM $VMObj -Add -Confirm:$false -ErrorAction Stop | Out-Null
                }

                $CandidateHosts = @($HostGrp.Member | Where-Object { $_.ConnectionState -eq "Connected" -and -not $_.IsInMaintenanceMode } | Sort-Object MemoryUsageGB)
                if ($CandidateHosts.Count -eq 0) { throw "No hay nodos ESXi disponibles en $($Item.GrupoDestino)." }

                $BestHost = $CandidateHosts[0]
                if ($HostGrp.Member.Id -notcontains $VMObj.VMHost.Id) {
                    Move-VM -VM $VMObj -Destination $BestHost -Confirm:$false -ErrorAction Stop | Out-Null
                    $ActionLog += "[OK] $($Item.VM) -> Movida a $($BestHost.Name) ($($Item.GrupoDestino)) y sincronizada en $VMGrpName."
                } else {
                    $ActionLog += "[OK] $($Item.VM) -> Añadida al grupo DRS $VMGrpName (ya estaba en nodo correcto)."
                }
            }
            catch {
                $ActionLog += "[ERROR] $($Item.VM) : $_"
            }
        }

        $Form.Cursor = [System.Windows.Forms.Cursors]::Default
        [System.Windows.Forms.MessageBox]::Show(($ActionLog -join "`n"), "Resultado Reubicación DRS", "OK", "Information") | Out-Null
        Invoke-RefreshActiveModule -ModData $Script:ActiveModuleData
    }
})
# ==============================================================================
# 3. EVENTO DE EXPORTACIÓN A CSV
# ==============================================================================
$BtnExport.Add_Click({
    if ($Script:LastResults.Count -eq 0) { return }

    if (-not (Test-Path -Path $ReportsDir)) {
        New-Item -ItemType Directory -Path $ReportsDir -Force | Out-Null
    }

    $Timestamp = Get-Date -Format "yyyyMMdd_HHmmss"
    $SafeMod   = $Script:CurrentModuleName -replace '[^\w\-]', '_'
    $DefaultFile = Join-Path -Path $ReportsDir -ChildPath "${SafeMod}_${Timestamp}.csv"

    $SaveDlg = New-Object System.Windows.Forms.SaveFileDialog
    $SaveDlg.Filter = "Archivos CSV (*.csv)|*.csv"
    $SaveDlg.InitialDirectory = $ReportsDir
    $SaveDlg.FileName = [System.IO.Path]::GetFileName($DefaultFile)

    if ($SaveDlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        try {
            $Script:LastResults | Export-Csv -Path $SaveDlg.FileName -NoTypeInformation -Encoding UTF8 -Delimiter ";"
            [System.Windows.Forms.MessageBox]::Show("Informe exportado correctamente en:`n$($SaveDlg.FileName)", "Exportación Completada", "OK", "Information") | Out-Null
        }
        catch {
            [System.Windows.Forms.MessageBox]::Show("Error al exportar el CSV:`n$_", "Error", "OK", "Error") | Out-Null
        }
    }
})

# ==============================================================================
# 4. EVENTOS DE CONEXIÓN Y DESCONEXIÓN A VCENTER
# ==============================================================================
$BtnConnect.Add_Click({
    $TargetVC = $CmbVC.Text.Trim()
    if ([string]::IsNullOrWhiteSpace($TargetVC)) {
        [System.Windows.Forms.MessageBox]::Show("Selecciona o escribe el nombre/IP de un servidor vCenter.", "Dato requerido", "OK", "Warning") | Out-Null
        return
    }

    $Creds = Show-vCenterLoginDialog -vCenterName $TargetVC -DefaultUser $Script:LastUser
    if (-not $Creds) { return }

    $Script:LastUser = $Creds.UserName
    $Form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
    $LblConnStatus.Text = "Estado: Conectando a $TargetVC..."
    $LblConnStatus.ForeColor = [System.Drawing.Color]::White
    $Form.Refresh()

    try {
        if ($Script:CurrentVIServer) {
            Disconnect-VIServer -Server $Script:CurrentVIServer -Confirm:$false -ErrorAction SilentlyContinue
            $Script:CurrentVIServer = $null
        }

        Set-PowerCLIConfiguration -InvalidCertificateAction Ignore -Scope Session -Confirm:$false -ErrorAction SilentlyContinue | Out-Null
        $Conn = Connect-VIServer -Server $TargetVC -Credential $Creds -ErrorAction Stop
        $Script:CurrentVIServer = $Conn

        if (-not $CmbVC.Items.Contains($TargetVC)) {
            [void]$CmbVC.Items.Add($TargetVC)
        }

        $LblConnStatus.Text = "Estado: Conectado a $($Conn.Name) ($($Conn.User))"
        $LblConnStatus.ForeColor = [System.Drawing.Color]::FromArgb(130, 224, 170)

        $CmbVC.Enabled = $false
        $BtnConnect.Enabled = $false
        $BtnDisconnect.Enabled = $true
        $LblDesc.Text = "Conectado a $($Conn.Name). Haz clic en cualquier módulo de la izquierda para auditar."

        foreach ($Ctrl in $ModulesScrollPanel.Controls) {
            if ($Ctrl -is [System.Windows.Forms.Button]) {
                $Ctrl.Enabled = $true
            }
        }
    }
    catch {
        $Script:CurrentVIServer = $null
        $LblConnStatus.Text = "Estado: Error de conexión"
        $LblConnStatus.ForeColor = [System.Drawing.Color]::FromArgb(241, 148, 138)
        [System.Windows.Forms.MessageBox]::Show("No se pudo conectar a '$TargetVC':`n$_", "Error de Conexión", "OK", "Error") | Out-Null
    }
    finally {
        $Form.Cursor = [System.Windows.Forms.Cursors]::Default
    }
})

$BtnDisconnect.Add_Click({
    if ($Script:CurrentVIServer) {
        try {
            Disconnect-VIServer -Server $Script:CurrentVIServer -Confirm:$false -ErrorAction SilentlyContinue
        } catch {}
        $Script:CurrentVIServer = $null
    }

    $Script:LastResults       = @()
    $Script:CurrentTable      = $null
    $Script:ActiveModuleData  = $null
    $Script:CurrentModuleName = "General"

    $Grid.DataSource          = $null
    $TxtSearch.Text           = ""
    $TxtSearch.Enabled        = $false
    $BtnClearSearch.Enabled   = $false
    $BtnExport.Enabled        = $false
    $BtnResolve.Visible       = $false
    $BtnResolve.Enabled       = $false

    $CmbVC.Enabled            = $true
    $BtnConnect.Enabled       = $true
    $BtnDisconnect.Enabled    = $false

    $LblConnStatus.Text       = "Estado: Desconectado"
    $LblConnStatus.ForeColor  = [System.Drawing.Color]::FromArgb(255, 230, 150)
    $LblDesc.Text             = "Sesión cerrada. Selecciona o escribe un servidor vCenter y conéctate."

    foreach ($Ctrl in $ModulesScrollPanel.Controls) {
        if ($Ctrl -is [System.Windows.Forms.Button]) {
            $Ctrl.Enabled = $false
        }
    }
})

# ==============================================================================
# 5. CARGA DINÁMICA DE MÓDULOS Y GENERACIÓN DE BOTONES LATERALES
# ==============================================================================
if (Test-Path -Path $ModulesDir) {
    $ModuleFiles = Get-ChildItem -Path $ModulesDir -Filter "*.psm1" | Sort-Object Name
    $BtnTopY = 8

    foreach ($ModFile in $ModuleFiles) {
        $RawContent = Get-Content -Path $ModFile.FullName -Raw -ErrorAction SilentlyContinue
        $RawTitle   = if ($RawContent -match 'Title\s*=\s*["'']([^"'']+)["'']') { $Matches[1] } else { $ModFile.BaseName }
        $DescText   = if ($RawContent -match 'Description\s*=\s*["'']([^"'']+)["'']') { $Matches[1] } else { "" }
        $CleanLabel = Get-CleanModuleLabel -RawTitle $RawTitle -FileBaseName $ModFile.BaseName
        if ([string]::IsNullOrWhiteSpace($DescText)) { $DescText = "Ejecuta auditoría de $CleanLabel." }

        $ModInfo = [PSCustomObject]@{
            ModuleName   = $ModFile.BaseName
            ModulePath   = $ModFile.FullName
            DisplayTitle = $CleanLabel
            Description  = $DescText
            ModuleObj    = $null
        }

        $BtnMod = New-Object System.Windows.Forms.Button
        $BtnMod.Text = $CleanLabel
        $BtnMod.Font = New-Object System.Drawing.Font("Segoe UI", 9, [System.Drawing.FontStyle]::Regular)
        $BtnMod.ForeColor = [System.Drawing.Color]::FromArgb(33, 37, 41)
        $BtnMod.BackColor = [System.Drawing.Color]::White
        $BtnMod.FlatStyle = "Flat"
        $BtnMod.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(206, 212, 218)
        $BtnMod.FlatAppearance.BorderSize = 1
        $BtnMod.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
        $BtnMod.Padding = New-Object System.Windows.Forms.Padding(10, 0, 6, 0)
        $BtnMod.Location = New-Object System.Drawing.Point(12, $BtnTopY)
        $BtnMod.Size = New-Object System.Drawing.Size(218, 38)
        $BtnMod.Enabled = $false
        $BtnMod.Tag = $ModInfo

        $BtnMod.Add_Click({
            param($Sender, $EventArgs)
            foreach ($C in $ModulesScrollPanel.Controls) {
                if ($C -is [System.Windows.Forms.Button]) {
                    $C.BackColor = [System.Drawing.Color]::White
                    $C.Font = New-Object System.Drawing.Font("Segoe UI", 9, [System.Drawing.FontStyle]::Regular)
                }
            }
            $Sender.BackColor = [System.Drawing.Color]::FromArgb(214, 234, 248)
            $Sender.Font = New-Object System.Drawing.Font("Segoe UI", 9, [System.Drawing.FontStyle]::Bold)

            $TargetMod = $Sender.Tag
            if (-not $TargetMod.ModuleObj) {
                $Form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
                $LblDesc.Text = "Cargando módulo $($TargetMod.DisplayTitle)..."
                $Form.Refresh()
                $TargetMod.ModuleObj = Import-Module $TargetMod.ModulePath -Force -PassThru -ErrorAction Stop
            }
            Invoke-RefreshActiveModule -ModData $TargetMod
        })

        $ModulesScrollPanel.Controls.Add($BtnMod)
        $BtnTopY += 44
    }
}
else {
    [System.Windows.Forms.MessageBox]::Show("No se encontró la carpeta de módulos:`n$ModulesDir", "Carpeta no encontrada", "OK", "Warning") | Out-Null
}

# ==============================================================================
# 6. CIERRE LIMPIO DE SESIÓN Y ARRANQUE DE LA APLICACIÓN
# ==============================================================================
$Form.Add_FormClosing({
    if ($Script:CurrentVIServer) {
        try {
            Disconnect-VIServer -Server $Script:CurrentVIServer -Confirm:$false -ErrorAction SilentlyContinue
        } catch {}
    }
})

[void]$Form.ShowDialog()
$Form.Dispose()
