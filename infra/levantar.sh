#!/usr/bin/env bash
# Levanta las instancias de SQL Server en la máquina principal (Nodo 1).
#   central      -> Instancia 1: Publisher  (puerto 1433)
#   distribuidor -> Instancia 2: Distributor (puerto 1434)
# Con SIMULAR=1 también levanta sucursala/sucursalb en esta máquina
# (puertos 14331/14332) para probar todo antes de usar los equipos reales.
# Para equipos reales: exportar IP_SUCURSAL_A / IP_SUCURSAL_B (y opcionalmente
# NOMBRE_SUCURSAL_A / NOMBRE_SUCURSAL_B = @@SERVERNAME de cada equipo).
set -euo pipefail
cd "$(dirname "$0")"
source ./config.env

IMG=mcr.microsoft.com/mssql/server:2022-latest
podman network exists "$RED" || podman network create "$RED"

hosts=()
if [[ "${SIMULAR:-0}" != 1 ]]; then
  [[ -n "${IP_SUCURSAL_A:-}" && -n "${IP_SUCURSAL_B:-}" ]] || {
    echo "Define IP_SUCURSAL_A e IP_SUCURSAL_B, o usa SIMULAR=1"; exit 1; }
  hosts+=(--add-host "${NOMBRE_SUCURSAL_A}:${IP_SUCURSAL_A}"
          --add-host "${NOMBRE_SUCURSAL_B}:${IP_SUCURSAL_B}")
fi

instancia() {  # nombre puerto [args extra]
  local n=$1 p=$2; shift 2
  if podman container exists "$n"; then podman start "$n" >/dev/null; return; fi
  podman run -d --name "$n" --hostname "$n" --network "$RED" -p "$p:1433" \
    -e ACCEPT_EULA=Y -e MSSQL_PID=Developer -e MSSQL_AGENT_ENABLED=true \
    -e MSSQL_SA_PASSWORD="$SA_PASSWORD" -e MSSQL_MEMORY_LIMIT_MB=1536 \
    -v "$n-datos:/var/opt/mssql" "$@" "$IMG" >/dev/null
}

instancia central 1433 "${hosts[@]}"
instancia distribuidor 1434 "${hosts[@]}"
if [[ "${SIMULAR:-0}" == 1 ]]; then
  instancia sucursala 14331
  instancia sucursalb 14332
fi

for n in $(podman ps --format '{{.Names}}' | grep -E '^(central|distribuidor|sucursala|sucursalb)$'); do
  printf 'Esperando %s' "$n"
  until podman exec "$n" /opt/mssql-tools18/bin/sqlcmd -C -S localhost -U sa \
        -P "$SA_PASSWORD" -Q "SELECT 1" >/dev/null 2>&1; do printf .; sleep 2; done
  echo " listo"
done
