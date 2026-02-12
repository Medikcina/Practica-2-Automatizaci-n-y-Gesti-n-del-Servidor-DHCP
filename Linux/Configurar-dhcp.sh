#!/bin/bash

INET_IFACE="enp0s3"
DHCP_IFACE="enp0s8"

validar_ip() {
    # Esta regex ya valida correctamente cualquier IP formato 0.0.0.0 a 255.255.255.255
    [[ $1 =~ ^((25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\.){3}(25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)$ ]]
}

ip_a_entero() {
    IFS=. read -r a b c d <<< "$1"
    echo $((a<<24 | b<<16 | c<<8 | d))
}

entero_a_ip() {
    echo "$(( ($1>>24)&255 )).$(( ($1>>16)&255 )).$(( ($1>>8)&255 )).$(( $1&255 ))"
}

rango_prohibido() {
    # Lista negra estricta solicitada
    local ip_check="$1"
    
    if [[ "$ip_check" == "0.0.0.0" ]] || \
       [[ "$ip_check" == "127.0.0.0" ]] || \
       [[ "$ip_check" == "255.255.255.255" ]]; then
        return 0 # Es prohibida (true)
    fi

    return 1 # No es prohibida (false)
}

verificar_instalacion() {
    if dpkg -l | grep -q isc-dhcp-server; then
        echo "DHCP Server instalado"
    else
        echo "DHCP Server NO instalado"
    fi
}

instalar_dhcp() {
    if dpkg -l | grep -q isc-dhcp-server; then
        read -rp "Ya esta instalado. ¿Reinstalar? (s/n): " RESP
        if [[ $RESP != "s" ]]; then
            return
        fi
    fi

    export DEBIAN_FRONTEND=noninteractive
    apt-get update -y
    apt-get install isc-dhcp-server isc-dhcp-client -y
}

configurar_dhcp() {

    read -rp "Nombre del ambito: " SCOPE_NAME

    # IP INICIAL
    while true; do
        read -rp "IP inicial del rango: " IP_INI
        validar_ip "$IP_INI" || { echo "Formato de IP invalido"; continue; }
        rango_prohibido "$IP_INI" && { echo "IP prohibida (0.0.0.0, 127.0.0.0 o 255.255.255.255)"; continue; }
        break
    done

    # IP FINAL
    while true; do
        read -rp "IP final del rango: " IP_FIN
        validar_ip "$IP_FIN" || { echo "Formato de IP invalido"; continue; }
        rango_prohibido "$IP_FIN" && { echo "IP prohibida (0.0.0.0, 127.0.0.0 o 255.255.255.255)"; continue; }

        ini_int=$(ip_a_entero "$IP_INI")
        fin_int=$(ip_a_entero "$IP_FIN")

        if (( fin_int < ini_int )); then
            echo "IP final no puede ser menor a IP inicial"
            continue
        fi

        # VALIDACION EXTRA: Asegurar que esten en la misma subred /24 (primeros 3 octetos iguales)
        # Esto es necesario porque tu script asume netmask 255.255.255.0
        base_ini=$(echo "$IP_INI" | cut -d. -f1-3)
        base_fin=$(echo "$IP_FIN" | cut -d. -f1-3)
        
        if [[ "$base_ini" != "$base_fin" ]]; then
             echo "Error: Con mascara 255.255.255.0, el inicio y fin deben compartir los primeros 3 octetos (Ej: 10.0.0.X)."
             continue
        fi
        
        break
    done

    # Gateway (opcional)
    read -rp "Gateway (puede ir vacio): " GATEWAY
    if [[ -n "$GATEWAY" ]]; then
        validar_ip "$GATEWAY" || GATEWAY=""
    fi

    # DNS (opcional)
    read -rp "DNS (puede ir vacio): " DNS
    if [[ -n "$DNS" ]]; then
        validar_ip "$DNS" || DNS=""
    fi

    # Lease (solo enteros)
    while true; do
        read -rp "Tiempo de concesion (segundos): " LEASE
        [[ $LEASE =~ ^[0-9]+$ ]] && break
        echo "No se permiten decimales"
    done

    # CALCULO DINAMICO DE LA RED Y LA IP DEL SERVIDOR
    # Extraemos los primeros 3 octetos para crear la red .0
    NETWORK_ID="$(echo "$IP_INI" | cut -d. -f1-3).0"

    # IP estatica = inicio - 1
    ini_int=$(ip_a_entero "$IP_INI")
    server_int=$((ini_int - 1))
    SERVER_IP=$(entero_a_ip $server_int)
    
    # PEQUEÑA SEGURIDAD: Si la IP calculada para el servidor termina en .0 (es identificador de red)
    # esto fallaría. Advertimos.
    if [[ "$SERVER_IP" == "$NETWORK_ID" ]]; then
        echo "CUIDADO: Tu rango inicia muy bajo. La IP del servidor calculada ($SERVER_IP) coincide con la ID de red."
        echo "Se recomienda usar una IP inicial mayor a .1"
    fi

    echo "Configurando Red: $NETWORK_ID Mascara: 255.255.255.0 IP Servidor: $SERVER_IP"

    # CONFIG DHCP
    cat <<EOF > /etc/dhcp/dhcpd.conf
authoritative;
default-lease-time $LEASE;
max-lease-time $((LEASE*2));

subnet $NETWORK_ID netmask 255.255.255.0 {
  range $IP_INI $IP_FIN;
EOF

    [[ -n "$GATEWAY" ]] && echo "  option routers $GATEWAY;" >> /etc/dhcp/dhcpd.conf
    [[ -n "$DNS" ]] && echo "  option domain-name-servers $DNS;" >> /etc/dhcp/dhcpd.conf

    echo "}" >> /etc/dhcp/dhcpd.conf

    # INTERFAZ
    cat <<EOF > /etc/default/isc-dhcp-server
INTERFACESv4="$DHCP_IFACE"
INTERFACESv6=""
EOF

    # RED
    cat <<EOF > /etc/network/interfaces
auto lo
iface lo inet loopback

auto $INET_IFACE
iface $INET_IFACE inet dhcp

auto $DHCP_IFACE
iface $DHCP_IFACE inet static
address $SERVER_IP
netmask 255.255.255.0
EOF

    systemctl restart networking
    sleep 3

    dhcpd -t -cf /etc/dhcp/dhcpd.conf || exit 1

    systemctl enable isc-dhcp-server
    systemctl restart isc-dhcp-server

    echo "Configuracion aplicada correctamente para la red $NETWORK_ID"
}

monitoreo_dhcp() {

    echo "===== ESTADO DEL SERVICIO DHCP ====="
    systemctl status isc-dhcp-server --no-pager

    echo ""
    echo "===== LEASES ACTIVAS ====="

    if [ -f /var/lib/dhcp/dhcpd.leases ]; then
        awk '
        /lease/ {ip=$2}
        /binding state active/ {print "IP Activa: " ip}
        ' /var/lib/dhcp/dhcpd.leases
    else
        echo "Archivo de leases no encontrado."
    fi

    echo ""
    echo "===== ULTIMOS LOGS ====="
    journalctl -u isc-dhcp-server -n 10 --no-pager
}


# =========================
# MENU
# =========================

while true; do
    echo "======== MENU DHCP ========"
    echo "1) Verificar instalacion"
    echo "2) Instalacion"
    echo "3) Configuracion DHCP"
    echo "4) Monitoreo y validacion"
    echo "5) Salir"
    read -rp "Seleccione una opcion: " OPCION

case $OPCION in
    1) verificar_instalacion ;;
    2) instalar_dhcp ;;
    3) configurar_dhcp ;;
    4) monitoreo_dhcp ;;
    5) exit ;;
        *) echo "Opcion invalida" ;;
    esac
done