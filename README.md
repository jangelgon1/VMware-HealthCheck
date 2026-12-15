# Consola de Administración y Auditoría VMware vSphere (v13)

![Version](https://img.shields.io/badge/Versi%C3%B3n-v13-1e375a?style=for-the-badge)
![PowerShell](https://img.shields.io/badge/PowerShell-5.1%20%7C%207+-2e86c1?style=for-the-badge&logo=powershell&logoColor=white)
![VMware PowerCLI](https://img.shields.io/badge/VMware-PowerCLI-27ae60?style=for-the-badge&logo=vmware&logoColor=white)
![Platform](https://img.shields.io/badge/Plataforma-Windows%2010%2F11%20%7C%20Server-495057?style=for-the-badge&logo=windows&logoColor=white)
![UI](https://img.shields.io/badge/Interfaz-WinForms%20GUI-d35400?style=for-the-badge)

Interfaz gráfica modular desarrollada en **PowerShell (WinForms) + VMware PowerCLI** para la auditoría integral, monitorización y remediación operativa de entornos VMware vCenter y hosts ESXi.

---

## Novedades de la Versión v13

* **Lanzador silencioso incluido (`Iniciar_VMwareGUI_v13.bat`):** Desbloquea automáticamente los scripts de la carpeta y arranca la aplicación ocultando la consola de PowerShell desde el primer instante.
* **Ocultación nativa de consola:** La ventana negra de PowerShell se oculta automáticamente al arrancar la interfaz gráfica (`ShowWindow` API Win32).
* **Interfaz sin solapamientos:** Anclaje dinámico en la cabecera central (`$LblDesc`) para evitar que descripciones largas se superpongan sobre los botones de acción (`Desmontar / Eliminar CD`, `Eliminar Snapshots Sel.`, `Gestionar SSH / Shell`, `Consolidar Discos Sel.`).
* **Gestión independiente de SSH y ESXi Shell:** Selector granular mediante casillas de verificación (`CheckBox`) que permite iniciar o detener de forma independiente **solo SSH (`TSM-SSH`)**, **solo ESXi Shell (`TSM`)** o **ambos a la vez**, tanto en los hosts seleccionados en la tabla como en todo el inventario de vCenter, actualizando opcionalmente su política de arranque (`on` / `off`).
* **Auditoría multicapa en `01_HealthStatus`:** Inspección simultánea de **vCenter Server** (versión, *build*, alarmas activas rojas/amarillas y eventos de error en las últimas 24h vía API nativa `EventManager`), **Clusters** (estado general, HA y DRS) y **Hosts ESXi** (conectividad, `vpxa`, `hostd`, `ntpd` y alarmas).

---

## Estructura de Carpetas

```text
/VMware-HealthGUI/
├── Config/
│   └── vcenters.txt                 # Lista de servidores vCenter habituales (uno por línea)
├── Modules/                         # Módulos de auditoría cargados dinámicamente (.psm1)
│   ├── 01_HealthStatus.psm1         # Estado de salud global (vCenter, Clusters y ESXi)
│   ├── 02_PreUpgradeCheck.psm1      # Comprobación pre-upgrade de hosts y VMs
│   ├── 03_VMToolsHardware.psm1      # Versiones de VMware Tools y Hardware VM
│   ├── 04_CDROMCheck.psm1           # Auditoría de unidades CD/DVD conectadas o con ISO
│   ├── 05_DRSSiteAudit.psm1         # Auditoría de reglas y grupos de afinidad DRS por CPD
│   ├── 13_ESXiHardwareHealth.psm1   # Sensores físicos y hardware de servidores ESXi
│   ├── 14_OrphanedVMDKs.psm1        # Detección de discos VMDK huérfanos en datastores
│   ├── 15_VMKernelAndFirewall.psm1  # Auditoría de servicios SSH, ESXi Shell y Firewall
│   └── 16_DiskConsolidation.psm1    # Detección de máquinas con discos delta pendientes
├── Reports/                         # Carpeta de destino por defecto para exportaciones CSV
├── Iniciar_VMwareGUI_v13.bat        # Lanzador rápido silencioso (doble clic)
├── Invoke-VMwareGUI-v13.ps1         # Aplicación gráfica principal
├── README.md                        # Documentación técnica y guía rápida
└── Manual_Usuario_VMwareGUI_v13.pdf # Manual completo de operación y referencia
```

---

## Requisitos Previos

1. **Sistema Operativo:** Windows 10 / 11 o Windows Server 2016 / 2019 / 2022.
2. **PowerShell:** Windows PowerShell 5.1 o PowerShell 7+ (en entorno Windows con soporte WinForms).
3. **Módulo VMware PowerCLI:** Instalado y accesible en el sistema (`Install-Module -Name VMware.PowerCLI -Scope CurrentUser`).
4. **Permisos en vCenter:** Usuario con permisos de lectura para auditorías y permisos de modificación de inventario/servicios para las acciones de remediación.

---

## Instalación y Puesta en Marcha

1. **Colocar los archivos** en la carpeta raíz del proyecto (por ejemplo, `D:\SOFTWARE\APLICACIONES\VMWARE\VMware-HealthGUI`).
2. **Configurar servidores habituales (Opcional):**
   Edita `Config\vcenters.txt` y añade tus servidores vCenter (uno por línea). Si el archivo no existe, la aplicación lo creará automáticamente en el primer arranque.
3. **Arrancar con un doble clic:**
   Ejecuta **`Iniciar_VMwareGUI_v13.bat`** (puedes crear un acceso directo en el Escritorio apuntando a este archivo `.bat`). El lanzador desbloquea los scripts automáticamente y abre la interfaz gráfica sin dejar ventanas de consola abiertas.

---

## Guía de Uso Rápido

### 1. Conexión a vCenter Server
* Selecciona un vCenter del desplegable superior o escribe directamente su FQDN/IP.
* Pulsa **Conectar** e introduce tus credenciales (`usuario@dominio.local` o `DOMINIO\usuario`) en la ventana de autenticación.

### 2. Ejecución de Módulos y Filtrado
* Haz clic en cualquier módulo del panel izquierdo (**MÓDULOS DISPONIBLES**).
* Utiliza la barra **Filtro rápido** situada encima de la tabla para filtrar en tiempo real por nombre de VM, host, estado (`CRÍTICO`, `PRECAUCIÓN`, `OK`) o detalle.
* Pulsa **Exportar CSV** para guardar el informe completo con separador `;` (compatible directamente con Excel en español) dentro de `Reports\`.

### 3. Remediación Interactiva (Botón Rojo Contextual)
Dependiendo del módulo activo, aparecerá un botón de acción directa en la esquina superior derecha de la tabla:

| Módulo Activo | Botón Contextual | Acción Ejecutada |
| :--- | :--- | :--- |
| **Auditoría Unidades CD-ROM** | `Desmontar / Eliminar CD` | Permite desconectar la ISO/unidad y pasarla a *Dispositivo cliente* (SÍ) o eliminar el hardware CD/DVD (NO) en las VMs seleccionadas. |
| **Snapshots** | `Eliminar Snapshots Sel.` | Elimina permanentemente los snapshots seleccionados y lanza la consolidación en segundo plano. |
| **Seguridad ESXi y Firewall** | `Gestionar SSH / Shell` | Abre el selector granular para iniciar o detener **SSH (`TSM-SSH`)**, **ESXi Shell (`TSM`)** o ambos, eligiendo alcance (hosts seleccionados o todos) y política de arranque. |
| **Consolidación de Discos** | `Consolidar Discos Sel.` | Ejecuta `ConsolidateVMDisks()` sobre las máquinas virtuales seleccionadas. |

---

## Arquitectura de Módulos Personalizados (`.psm1`)

Cualquier archivo `.psm1` colocado dentro de `Modules\` se cargará automáticamente al iniciar la aplicación siempre que exporte dos funciones estándar:

```powershell
function Get-ModuleMetadata {
    return @{
        Title       = "Nombre del Módulo"
        Description = "Descripción breve que aparecerá en la barra superior de resultados."
    }
}

function Invoke-ModuleAction {
    param($VIServer)
    # Lógica de auditoría sobre $VIServer
    return @([PSCustomObject]@{
        Estado   = "OK"
        Elemento = "ObjetoAuditado"
        Detalle  = "Resultado de la comprobación"
    })
}

Export-ModuleMember -Function Get-ModuleMetadata, Invoke-ModuleAction
```
