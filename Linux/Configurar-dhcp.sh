#!/bin/bash

# VALIDACIÓN DE ROOT 
if [ "$EUID" -ne 0 ]; then
   echo "Error: Debes ejecutar este script con sudo."
   exit 1
fi

echo "--- Iniciando Configuración del Servidor DHCP (Linux) ---"

# INSTALACIÓN IDEMPOTENTE 
# Se utiliza dpkg para validar la existencia del servicio antes de instalar
if ! dpkg -l | grep -q isc-dhcp-server; then
    echo "[+] Instalando isc-dhcp-server..."
    apt-get update
    DEBIAN_FRONTEND=noninteractive apt-get install -y isc-dhcp-server
else
    echo "[!] El servicio ya está instalado. Saltando instalación."
fi

# CONFIGURACIÓN DE RED
# Detección dinámica de la interfaz activa para evitar errores de hardware
INTERFAZ=$(ls /sys/class/net | grep -v lo | head -n 1)
echo "[*] Tarjeta de red detectada: $INTERFAZ"

# Asignación de IP estática necesaria para que el servicio pueda iniciar
echo "[*] Asignando IP estática 192.168.100.10 a $INTERFAZ..."
ip addr add 192.168.100.10/24 dev $INTERFAZ 2>/dev/null || echo "   (IP ya configurada)"
ip link set $INTERFAZ up

sed -i "s/INTERFACESv4=\".*\"/INTERFACESv4=\"$INTERFAZ\"/" /etc/default/isc-dhcp-server

# RECOLECCIÓN DE DATOS 
echo "--- Ingrese los parámetros del Ámbito ---"
read -p "Nombre del Ámbito: " SCOPE_NAME
read -p "IP Inicial [192.168.100.50]: " IP_START
read -p "IP Final [192.168.100.150]: " IP_END
read -p "Gateway [192.168.100.1]: " GW_IP
read -p "DNS Server [192.168.100.30]: " DNS_IP
read -p "Lease Time (segundos) [600]: " LEASE_TIME

# GENERACIÓN DEL ARCHIVO DHCPD.CONF
cat <<EOF > /etc/dhcp/dhcpd.conf
option domain-name "practica.local";
option domain-name-servers $DNS_IP;

default-lease-time $LEASE_TIME;
max-lease-time 7200;
authoritative;

subnet 192.168.100.0 netmask 255.255.255.0 {
  range $IP_START $IP_END;
  option routers $GW_IP;
  option subnet-mask 255.255.255.0;
  option broadcast-address 192.168.100.255;
}
EOF

# VALIDACIÓN Y REINICIO
echo "[+] Validando sintaxis del archivo..."
if dhcpd -t -cf /etc/dhcp/dhcpd.conf; then
    systemctl restart isc-dhcp-server
    echo "ÉXITO: Servidor DHCP ACTIVO en $INTERFAZ."
    systemctl status isc-dhcp-server | grep "Active:"
else
    echo "Fallo en la configuración. Revisar los datos ingresados."
    exit 1
fi