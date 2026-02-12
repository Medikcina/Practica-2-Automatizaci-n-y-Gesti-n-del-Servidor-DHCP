#!/bin/bash


RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

INET_IFACE="enp0s3"
DHCP_IFACE="enp0s8"


header() {
    clear
    echo -e "${CYAN}===============================================${NC}"
    echo -e "${CYAN}        SERVIDOR DHCP         ${NC}"
    echo -e "${CYAN}===============================================${NC}"
    echo -e "${CYAN}-----------------------------------------------${NC}"
    echo ""
}

pause() {
    echo ""
    read -rp "ENTER para continuar..."
}


validar_ip() {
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
    local ip_check="$1"
    if [[ "$ip_check" == "0.0.0.0" ]] || \
       [[ "$ip_check" == "127.0.0.0" ]] || \
       [[ "$ip_check" == "255.255.255.255" ]]; then
        return 0
    fi
    return 1
}

verificar_instalacion() {
    echo -e "${YELLOW}Verificando estado...${NC}"
    if dpkg -l | grep -q isc-dhcp-server; then
        echo -e "${GREEN}DHCP Server instalado${NC}"
    else
        echo -e "${RED}DHCP Server NO instalado${NC}"
    fi
    pause
}

instalar_dhcp() {
    echo -e "${YELLOW}Iniciando proceso de instalación...${NC}"
    if dpkg -l | grep -q isc-dhcp-server; then
        read -rp "Ya esta instalado. ¿Reinstalar? (s/n): " RESP
        if [[ $RESP != "s" ]]; then
            return
        fi
    fi

    export DEBIAN_FRONTEND=noninteractive
    apt-get update -y
    apt-get install isc-dhcp-server isc-dhcp-client -y
    echo -e "${GREEN}Instalación finalizada.${NC}"
    pause
}

configurar_dhcp() {
    echo -e "${YELLOW}--- Asistente de Configuración ---${NC}"

    read -rp "Nombre del ambito: " SCOPE_NAME

    # IP INICIAL
    while true; do
        read -rp "IP inicial del rango: " IP_INI
        validar_ip "$IP_INI" || { echo -e "${RED}Formato de IP invalido${NC}"; continue; }
        rango_prohibido "$IP_INI" && { echo -e "${RED}IP prohibida (Reservada)${NC}"; continue; }
        break
    done

    # IP FINAL
    while true; do
        read -rp "IP final del rango:   " IP_FIN
        validar_ip "$IP_FIN" || { echo -e "${RED}Formato de IP invalido${NC}"; continue; }
        rango_prohibido "$IP_FIN" && { echo -e "${RED}IP prohibida (Reservada)${NC}"; continue; }

        ini_int=$(ip_a_entero "$IP_INI")
        fin_int=$(ip_a_entero "$IP_FIN")

        if (( fin_int < ini_int )); then
            echo -e "${RED}Error: IP final no puede ser menor a IP inicial${NC}"
            continue
        fi

        base_ini=$(echo "$IP_INI" | cut -d. -f1-3)
        base_fin=$(echo "$IP_FIN" | cut -d. -f1-3)
        
        if [[ "$base_ini" != "$base_fin" ]]; then
             echo -e "${RED}Error: Inicio y Fin deben compartir los primeros 3 octetos (Mascara /24).${NC}"
             continue
        fi
        
        break
    done

    # Gateway
    read -rp "Gateway (puede ir vacio): " GATEWAY
    if [[ -n "$GATEWAY" ]]; then
        validar_ip "$GATEWAY" || GATEWAY=""
    fi

    # DNS
    read -rp "DNS (puede ir vacio):     " DNS
    if [[ -n "$DNS" ]]; then
        validar_ip "$DNS" || DNS=""
    fi

    # Lease
    while true; do
        read -rp "Tiempo de concesion (segundos): " LEASE
        [[ $LEASE =~ ^[0-9]+$ ]] && break
        echo -e "${RED}No se permiten decimales${NC}"
    done

    # CALCULOS
    NETWORK_ID="$(echo "$IP_INI" | cut -d. -f1-3).0"
    ini_int=$(ip_a_entero "$IP_INI")
    server_int=$((ini_int - 1))
    SERVER_IP=$(entero_a_ip $server_int)
    
    if [[ "$SERVER_IP" == "$NETWORK_ID" ]]; then
        echo -e "${RED}CUIDADO: IP del servidor calculada coincide con ID de red.${NC}"
        echo "Se recomienda usar una IP inicial mayor a .1"
    fi

    echo -e "\n${BLUE}Resumen de configuración:${NC}"
    echo -e "Red: ${GREEN}$NETWORK_ID${NC} | Mascara: ${GREEN}255.255.255.0${NC} | Server IP: ${GREEN}$SERVER_IP${NC}"

    # ARCHIVOS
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

    cat <<EOF > /etc/default/isc-dhcp-server
INTERFACESv4="$DHCP_IFACE"
INTERFACESv6=""
EOF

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

    echo -e "${YELLOW}Aplicando cambios en la red...${NC}"
    systemctl restart networking
    sleep 3

    dhcpd -t -cf /etc/dhcp/dhcpd.conf || exit 1

    systemctl enable isc-dhcp-server
    systemctl restart isc-dhcp-server

    echo -e "${GREEN}Configuracion aplicada correctamente.${NC}"
    pause
}

monitoreo_dhcp() {
    echo -e "${BLUE}===== ESTADO DEL SERVICIO DHCP =====${NC}"
    systemctl status isc-dhcp-server --no-pager

    echo -e "\n${BLUE}===== LEASES ACTIVAS =====${NC}"
    if [ -f /var/lib/dhcp/dhcpd.leases ]; then
        awk '
        /lease/ {ip=$2}
        /binding state active/ {print "IP Activa: " ip}
        ' /var/lib/dhcp/dhcpd.leases
    else
        echo "Archivo de leases no encontrado."
    fi

    echo -e "\n${BLUE}===== ULTIMOS LOGS =====${NC}"
    journalctl -u isc-dhcp-server -n 10 --no-pager
    pause
}


# MENU 

while true; do
    header
    echo -e "Seleccione una opcion:"
    echo ""
    echo -e " ${GREEN}1)${NC} Verificar instalacion"
    echo -e " ${GREEN}2)${NC} Instalacion / Actualización"
    echo -e " ${GREEN}3)${NC} Configurar Servidor DHCP"
    echo -e " ${GREEN}4)${NC} Monitoreo y validacion"
    echo -e " ${RED}5)${NC} Salir"
    echo ""
    echo -e "-----------------------------------------------"
    read -rp "Opción > " OPCION

    case $OPCION in
        1) verificar_instalacion ;;
        2) instalar_dhcp ;;
        3) configurar_dhcp ;;
        4) monitoreo_dhcp ;;
        5) echo -e "${CYAN}Saliendo...${NC}"; exit ;;
        *) echo -e "${RED}Opcion invalida${NC}"; sleep 1 ;;
    esac
done