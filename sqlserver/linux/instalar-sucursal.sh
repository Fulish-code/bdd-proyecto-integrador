#!/usr/bin/env bash
# Prepara un equipo Linux como Sucursal A o B (despliegue físico).
#   linux/instalar-sucursal.sh A        (o B)
# Instala podman si falta y levanta SQL Server 2022 en el puerto 1433 con el
# nombre de servidor del equipo. Después, desde el Nodo 1:
#   IP_SUCURSAL_A=… IP_SUCURSAL_B=… SUB_A=<nombre A> SUB_B=<nombre B> linux/instalar.sh
source "$(dirname "$0")/lib.sh"
S=${1:-}; [[ $S == A || $S == B ]] || error "Uso: $0 A|B"
n=sucursal${S,,}
NOMBRE=${NOMBRE:-$(hostname -s | tr '[:upper:]' '[:lower:]')}

paso "Dependencias"
verificar_dependencias
paso "SQL Server para la Sucursal $S (nombre de servidor: $NOMBRE)"
c=$(contenedor "$n")
if ! M container inspect "$c" >/dev/null 2>&1; then
  puerto_libre 1433 || error "El puerto 1433 está ocupado (¿ya hay un SQL Server instalado?)."
  M run -d --name "$c" --hostname "$NOMBRE" -p 1433:1433 \
    -e ACCEPT_EULA=Y -e MSSQL_PID=Developer -e MSSQL_SA_PASSWORD="$SA_PASSWORD" \
    -e MSSQL_MEMORY_LIMIT_MB=2048 -e TZ=America/Mazatlan -v "$c-datos:/var/opt/mssql" "$IMAGEN" >/dev/null
fi
M start "$c" >/dev/null
esperar "SQL Server" 180 M exec "$c" /opt/mssql-tools18/bin/sqlcmd -C -S 127.0.0.1 -U sa -P "$SA_PASSWORD" -Q "SELECT 1"
if command -v firewall-cmd >/dev/null && firewall-cmd --state >/dev/null 2>&1; then
  sudo firewall-cmd --add-port=1433/tcp --permanent >/dev/null && sudo firewall-cmd --reload >/dev/null && ok "Puerto 1433 abierto (firewalld)"
elif command -v ufw >/dev/null && sudo ufw status | grep -q active; then
  sudo ufw allow 1433/tcp >/dev/null && ok "Puerto 1433 abierto (ufw)"
fi
ip=$(hostname -I 2>/dev/null | awk '{print $1}')
ok "Sucursal $S lista. En el Nodo 1 usa:  IP_SUCURSAL_$S=$ip  SUB_$S=$NOMBRE"
