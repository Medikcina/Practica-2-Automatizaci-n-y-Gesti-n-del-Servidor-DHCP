# VALIDACIÓN DE PRIVILEGIOS
if (!([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole] "Administrator")) {
    Write-Host "ERROR: ¡Debes ejecutar PowerShell como Administrador!" -ForegroundColor Red
    Break
}

Clear-Host
Write-Host "--- INICIANDO CONFIGURACIÓN DE DHCP SERVER (WINDOWS) ---" 

# INSTALACIÓN IDEMPOTENTE 
# Consultar el estado del rol para evitar reinstalaciones innecesarias
$feature = Get-WindowsFeature -Name DHCP
if ($feature.InstallState -ne "Installed") {
    Write-Host "[+] Instalando Rol DHCP..." -ForegroundColor Yellow
    Install-WindowsFeature -Name DHCP -IncludeManagementTools
} else {
    Write-Host "[!] El servicio DHCP ya está instalado." -ForegroundColor Green
}

# RECOLECCIÓN DE DATOS
Write-Host "`n--- Ingrese los parámetros de la red ---" -ForegroundColor Cyan
$ScopeName = Read-Host "Nombre del Ámbito"
$StartIP   = Read-Host "IP Inicial [192.168.100.50]"
$EndIP     = Read-Host "IP Final   [192.168.100.150]"
$Gateway   = Read-Host "Gateway    [192.168.100.1]"
$DNS       = Read-Host "DNS Server [192.168.100.10]"
$LeaseSec  = Read-Host "Lease Time [600]"

$NetworkId = "192.168.100.0"

# CONFIGURACIÓN DEL ÁMBITO
# Elimina ámbitos previos para evitar conflictos de duplicación
if (Get-DhcpServerv4Scope -ScopeId $NetworkId -ErrorAction SilentlyContinue) {
    Remove-DhcpServerv4Scope -ScopeId $NetworkId -Force
}

# Creación del Ámbito y conversión de Lease Time a objeto TimeSpan
$LeaseDuration = New-TimeSpan -Seconds $LeaseSec
Add-DhcpServerv4Scope -Name $ScopeName -StartRange $StartIP -EndRange $EndIP -SubnetMask 255.255.255.0 -LeaseDuration $LeaseDuration -State Active

# CONFIGURACIÓN DE OPCIONES (CON FORZADO DE VALIDACIÓN)
Write-Host "[+] Configurando Gateway y DNS..." -ForegroundColor Yellow

# Uso de -Force para omitir la validación de red en tiempo real
Set-DhcpServerv4OptionValue -ScopeId $NetworkId -OptionId 3 -Value $Gateway -Force
Set-DhcpServerv4OptionValue -ScopeId $NetworkId -OptionId 6 -Value $DNS -Force

Restart-Service DHCPServer

# VALIDACIÓN FINAL
Write-Host "`n--- ESTADO DEL SERVICIO ---" -ForegroundColor Cyan
$ServiceStatus = Get-Service DHCPServer
if ($ServiceStatus.Status -eq "Running") {
    Write-Host "ACTIVO (Running)" -ForegroundColor Green
    Get-DhcpServerv4OptionValue -ScopeId $NetworkId
} else {
    Write-Host "INACTIVO" -ForegroundColor Red
}