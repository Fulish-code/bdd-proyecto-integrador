# Funciones comunes de los scripts Linux (se carga con: source linux/lib.sh)
# shellcheck shell=bash
set -Eeuo pipefail

RAIZ=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=config.env
source "$RAIZ/linux/config.env"
# shellcheck disable=SC2034  # se usa en instalar.sh
NODOS=(central distribuidor sucursala sucursalb)

# ---------- mensajes y errores ----------
if [[ -t 1 ]]; then B=$'\e[1m'; V=$'\e[32m'; A=$'\e[33m'; R=$'\e[31m'; N=$'\e[0m'; else B='' V='' A='' R='' N=''; fi
paso()  { printf '\n%s== %s ==%s\n' "$B" "$*" "$N"; }
ok()    { printf '%s✔%s %s\n' "$V" "$N" "$*"; }
aviso() { printf '%s!%s %s\n' "$A" "$N" "$*" >&2; }
error() { printf '%s✘ %s%s\n' "$R" "$*" "$N" >&2; exit 1; }
trap 'printf "%s✘ Falló la línea %s: %s%s\n" "$R" "$LINENO" "$BASH_COMMAND" "$N" >&2' ERR

# ---------- motor de contenedores ----------
motor() {
  if [[ -n ${MOTOR:-} ]]; then echo "$MOTOR"; return; fi
  if command -v podman >/dev/null; then echo podman
  elif command -v docker >/dev/null; then
    if docker info >/dev/null 2>&1; then echo docker; else echo "sudo docker"; fi
  else return 1; fi
}
M() { $(motor) "$@"; }
contenedor() { echo "${PREFIJO}$1"; }

# ---------- dependencias ----------
gestor_paquetes() {
  for g in apt-get dnf pacman zypper; do command -v $g >/dev/null && { echo $g; return; }; done
  return 1
}
instalar_paquetes() {  # instalar_paquetes <paquete-apt> <paquete-dnf> <paquete-pacman> <paquete-zypper>
  local g; g=$(gestor_paquetes) || error "No reconozco el gestor de paquetes; instala a mano: $*"
  local su=; [[ $EUID -ne 0 ]] && su=sudo
  case $g in
    apt-get) $su apt-get update -qq && $su apt-get install -y -qq $1 ;;
    dnf)     $su dnf install -y -q $2 ;;
    pacman)  $su pacman -S --needed --noconfirm $3 ;;
    zypper)  $su zypper -n -q install $4 ;;
  esac
}
verificar_dependencias() {  # [pdf]
  [[ $(uname -m) == x86_64 ]] || error "SQL Server en contenedor solo existe para x86_64 (esta máquina es $(uname -m))."
  if ! motor >/dev/null; then
    aviso "No hay podman ni docker; instalando podman…"
    instalar_paquetes podman podman podman podman
  fi
  ok "Motor de contenedores: $(motor)"
  local mem; mem=$(awk '/MemAvailable/ {print int($2/1024)}' /proc/meminfo)
  (( mem < 6000 )) && aviso "Hay ${mem} MB libres; cuatro instancias de SQL Server necesitan ~6 GB (pueden fallar al arrancar)."
  if [[ ${1:-} == pdf ]]; then
    command -v node >/dev/null || { aviso "Instalando Node.js…"; instalar_paquetes "nodejs npm" "nodejs npm" "nodejs npm" "nodejs npm"; }
    navegador >/dev/null || { aviso "Instalando Chromium…"; instalar_paquetes chromium chromium chromium chromium; }
    ok "Node $(node --version) y navegador $(navegador)"
  fi
}
navegador() {
  for b in ${NAVEGADOR:-} chromium chromium-browser google-chrome google-chrome-stable brave brave-browser microsoft-edge; do
    command -v "$b" >/dev/null && { echo "$b"; return; }
  done
  return 1
}

# ---------- instancias ----------
puerto_libre() { ! (ss -ltn 2>/dev/null || netstat -ltn 2>/dev/null) | grep -qE "[:.]$1\s"; }
levantar() {  # levantar <nodo> [args extra de run]
  local n=$1 c; c=$(contenedor "$1"); shift
  local p="PUERTO_$n"
  M network exists "$RED" 2>/dev/null || M network inspect "$RED" >/dev/null 2>&1 || M network create "$RED" >/dev/null
  if M container inspect "$c" >/dev/null 2>&1; then
    M start "$c" >/dev/null
  else
    puerto_libre "${!p}" || error "El puerto ${!p} (para $n) está ocupado. Cambia PUERTO_$n en linux/config.env."
    M pull -q "$IMAGEN" >/dev/null 2>&1 || true
    M run -d --name "$c" --hostname "$n" --network "$RED" --network-alias "$n" -p "${!p}:1433" \
      -e ACCEPT_EULA=Y -e MSSQL_PID=Developer -e MSSQL_AGENT_ENABLED=true \
      -e MSSQL_SA_PASSWORD="$SA_PASSWORD" -e MSSQL_MEMORY_LIMIT_MB=1536 -e TZ=America/Mazatlan \
      -v "$c-datos:/var/opt/mssql" "$@" "$IMAGEN" >/dev/null
  fi
  esperar "SQL Server en $n" 180 sql_ok "$n"
}
eliminar() {  # eliminar <nodo>
  local c; c=$(contenedor "$1")
  M rm -f "$c" >/dev/null 2>&1 || true
  M volume rm -f "$c-datos" >/dev/null 2>&1 || true
}
# esperar <descripción> <segundos> <comando…>
esperar() {
  local d=$1 t=$2; shift 2; local i=0
  printf 'Esperando %s' "$d"
  until "$@" >/dev/null 2>&1; do
    (( i++ >= t )) && { echo; error "Tiempo agotado esperando $d (${t} s)."; }
    printf .; sleep 1
  done
  echo " listo"
}

# ---------- ejecutar SQL ----------
# destino de un nodo: contenedor local, o IP remota (se ejecuta desde ss-central)
destino() {
  local n=$1
  case $n in
    sucursala) [[ -n $IP_SUCURSAL_A ]] && { echo "$(contenedor central) $IP_SUCURSAL_A,1433"; return; } ;;
    sucursalb) [[ -n $IP_SUCURSAL_B ]] && { echo "$(contenedor central) $IP_SUCURSAL_B,1433"; return; } ;;
  esac
  echo "$(contenedor "$n") 127.0.0.1"
}
_sqlcmd() {  # _sqlcmd <nodo> <args sqlcmd…>
  local c s; read -r c s < <(destino "$1"); shift
  M exec -i "$c" /opt/mssql-tools18/bin/sqlcmd -C -S "$s" -U sa -P "$SA_PASSWORD" -I -W -s ' | ' "$@"
}
sql_ok() { _sqlcmd "$1" -l 5 -Q "SELECT 1" </dev/null; }
# sql <nodo> <archivo.sql relativo a la raíz> [VAR=valor …]   — imprime la salida
sql() {
  local n=$1 f=$2; shift 2
  [[ -f $RAIZ/$f ]] || error "No existe $f"
  local vars=(-v "SA_PASS=$SA_PASSWORD" "DIST_PASS=$DIST_PASSWORD" "PUBLISHER=$PUBLISHER" "DISTRIBUTOR=$DISTRIBUTOR" "SUB_A=$SUB_A" "SUB_B=$SUB_B")
  for v in "$@"; do vars+=("$v"); done
  _sqlcmd "$n" -b "${vars[@]}" < "$RAIZ/$f"
}
# consulta <nodo> "<SQL>"  — devuelve solo el valor (sin encabezados)
consulta() { _sqlcmd "$1" -h -1 -Q "SET NOCOUNT ON; $2" </dev/null | tr -d '\r' | sed '/^\s*$/d' | tail -1 | xargs; }
