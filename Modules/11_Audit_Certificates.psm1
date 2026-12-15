function Get-ModuleMetadata {
    return [PSCustomObject]@{
        Title       = "Certificados SSL"
        Description = "Verifica fechas de caducidad de certificados SSL en vCenter y hosts ESXi (<30 / <60 días)"
    }
}

function Get-RemoteSslCertificate {
    param (
        [string]$Hostname,
        [int]$Port = 443,
        [int]$TimeoutMs = 4000
    )

    $TcpClient = $null
    $SslStream = $null
    try {
        $TcpClient = New-Object System.Net.Sockets.TcpClient
        $ConnectTask = $TcpClient.ConnectAsync($Hostname, $Port)
        if (-not $ConnectTask.Wait($TimeoutMs)) {
            throw "Tiempo de espera agotado conectando al puerto $Port"
        }

        # Callback para aceptar certificados autofirmados o caducados sin bloquear la lectura
        $Callback = [System.Net.Security.RemoteCertificateValidationCallback]{ param($s, $c, $ch, $e) return $true }
        $SslStream = New-Object System.Net.Security.SslStream($TcpClient.GetStream(), $false, $Callback)
        $SslStream.AuthenticateAsClient($Hostname)

        $Cert = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2($SslStream.RemoteCertificate)
        return $Cert
    }
    finally {
        if ($SslStream) { $SslStream.Dispose() }
        if ($TcpClient) { $TcpClient.Close() }
    }
}

function Invoke-ModuleAction {
    param (
        [Parameter(Mandatory = $true)]
        $VIServer
    )

    $Results = [System.Collections.Generic.List[PSCustomObject]]::new()
    $Now = Get-Date

    # Construir lista de objetivos: primero vCenter, luego todos los hosts ESXi
    $Targets = [System.Collections.Generic.List[PSCustomObject]]::new()
    $Targets.Add([PSCustomObject]@{
        Tipo = "vCenter Server"
        Name = $VIServer.Name
    })

    $HostViews = Get-View -Server $VIServer -ViewType HostSystem -Property Name, Runtime.ConnectionState -ErrorAction SilentlyContinue
    foreach ($Esx in ($HostViews | Sort-Object Name)) {
        if ($Esx.Runtime.ConnectionState -eq "connected") {
            $Targets.Add([PSCustomObject]@{
                Tipo = "Host ESXi"
                Name = $Esx.Name
            })
        }
        else {
            $Results.Add([PSCustomObject]@{
                Estado   = "CRÍTICO"
                Tipo     = "Host ESXi"
                Elemento = $Esx.Name
                Detalle  = "Host en estado '$($Esx.Runtime.ConnectionState)'. No se puede verificar su certificado SSL."
            })
        }
    }

    foreach ($Target in $Targets) {
        try {
            $Cert = Get-RemoteSslCertificate -Hostname $Target.Name
            $DaysRemaining = [math]::Round(($Cert.NotAfter - $Now).TotalDays, 0)
            $ExpiryDateStr = $Cert.NotAfter.ToString("dd/MM/yyyy HH:mm")

            # Extraer CN limpio del Subject e Issuer
            $SubjectCN = if ($Cert.Subject -match "CN=([^,]+)") { $Matches[1] } else { $Cert.Subject }
            $IssuerCN  = if ($Cert.Issuer -match "CN=([^,]+)") { $Matches[1] } else { $Cert.Issuer }

            $Estado = if ($DaysRemaining -lt 0) {
                "CRÍTICO"
            }
            elseif ($DaysRemaining -lt 30) {
                "CRÍTICO"
            }
            elseif ($DaysRemaining -lt 60) {
                "PRECAUCIÓN"
            }
            else {
                "OK"
            }

            $EstadoDias = if ($DaysRemaining -lt 0) {
                "CADUCADO hace $([math]::Abs($DaysRemaining)) días"
            }
            else {
                "Válido ($DaysRemaining días restantes)"
            }

            $Results.Add([PSCustomObject]@{
                Estado   = $Estado
                Tipo     = $Target.Tipo
                Elemento = $Target.Name
                Detalle  = "$EstadoDias | Caduca: $ExpiryDateStr | CN: $SubjectCN | Emisor: $IssuerCN"
            })
        }
        catch {
            $Results.Add([PSCustomObject]@{
                Estado   = "ERROR"
                Tipo     = $Target.Tipo
                Elemento = $Target.Name
                Detalle  = "No se pudo leer el certificado SSL en puerto 443: $($_.Exception.Message)"
            })
        }
    }

    return $Results
}

Export-ModuleMember -Function Get-ModuleMetadata, Invoke-ModuleAction
