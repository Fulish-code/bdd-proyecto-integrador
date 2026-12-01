#!/usr/bin/env bash
# shellcheck disable=SC2154  # PUERTO_* y demás variables vienen de linux/config.env
# Instalación completa de la versión SQL Server en Linux (máquina principal = Nodo 1).
#
#   linux/instalar.sh                 Simulación: los 4 nodos en esta máquina (contenedores)
#   IP_SUCURSAL_A=… IP_SUCURSAL_B=… SUB_A=<@@SERVERNAME A> SUB_B=<@@SERVERNAME B> linux/instalar.sh
#                                     Físico: central+distribuidor aquí; las sucursales ya preparadas
#                                     con linux/instalar-sucursal.sh o windows/Instalar-Sucursal.ps1
# Opciones:
#   --sin-pruebas     no ejecuta la matriz P-01…P-09
#   --sin-pdf         no genera el PDF del reporte
#   --conservar       no borra instancias existentes (por omisión se recrea todo desde cero)
#
# Instala lo que falte (podman, y Node.js + Chromium si se genera el PDF), verifica cada paso
# y se detiene con un mensaje claro en el primer error.
source "$(dirname "$0")/lib.sh"

PRUEBAS=1; PDF=1; CONSERVAR=0
for a in "$@"; do
  case $a in
    --sin-pruebas) PRUEBAS=0 ;; --sin-pdf) PDF=0 ;; --conservar) CONSERVAR=1 ;;
    -h|--help) sed -n '3,16p' "$0"; exit 0 ;;
    *) error "Opción desconocida: $a" ;;
  esac
done
FISICO=0; [[ -n $IP_SUCURSAL_A || -n $IP_SUCURSAL_B ]] && FISICO=1
if (( FISICO )); then
  [[ -n $IP_SUCURSAL_A && -n $IP_SUCURSAL_B ]] || error "En modo físico define IP_SUCURSAL_A e IP_SUCURSAL_B."
  [[ $SUB_A != sucursala && $SUB_B != sucursalb ]] || aviso "SUB_A/SUB_B deben ser el @@SERVERNAME de cada sucursal; se usarán '$SUB_A' y '$SUB_B'."
fi
GENERADOR=$RAIZ/../docs/pdf/generar.mjs
(( PDF )) && [[ ! -f $GENERADOR ]] && { aviso "No está el generador de PDF (docs/pdf); se omite el PDF."; PDF=0; }

paso "0. Dependencias"
if (( PDF )); then verificar_dependencias pdf; else verificar_dependencias; fi

paso "1. Instancias"
if (( ! CONSERVAR )); then
  for n in "${NODOS[@]}"; do eliminar "$n"; done
  ok "Instancias anteriores eliminadas"
fi
extra=()
(( FISICO )) && extra=(--add-host "$SUB_A:$IP_SUCURSAL_A" --add-host "$SUB_B:$IP_SUCURSAL_B")
levantar central "${extra[@]}"
levantar distribuidor "${extra[@]}"
if (( FISICO )); then
  for s in a b; do esperar "Sucursal ${s^^} por la red" 60 sql_ok sucursal$s; done
else
  levantar sucursala; levantar sucursalb
fi

ya_existe() { [[ $(consulta "$1" "SELECT COUNT(*) FROM sys.databases WHERE name = '$2'") != 0 ]]; }

paso "2. Central: esquema y catálogo maestro"
if ya_existe central CadenaCentral; then aviso "CadenaCentral ya existe (se conserva)"; else
  sql central sql/central/01_esquema.sql >/dev/null
  sql central sql/central/02_datos.sql
fi

for s in A B; do
  paso "3. Sucursal $s: esquema y procedimientos"
  if ya_existe sucursal${s,,} Sucursal$s; then aviso "Sucursal$s ya existe (se conserva)"; else
    sql sucursal${s,,} sql/sucursal/01_esquema.sql SUC=$s >/dev/null
    sql sucursal${s,,} sql/sucursal/02_procedimientos.sql SUC=$s >/dev/null
    ok "Sucursal$s creada"
  fi
done

paso "4. Distribuidor"
if [[ $(consulta distribuidor "SELECT COUNT(*) FROM sys.databases WHERE is_distributor = 1") != 0 ]]; then
  aviso "El distribuidor ya está configurado"
else
  M exec "$(contenedor distribuidor)" mkdir -p /var/opt/mssql/ReplData
  sql distribuidor sql/distribuidor/01_distribuidor.sql SNAPSHOT_DIR=/var/opt/mssql/ReplData | grep -vE '^(Creat|Dropping|DBCC|Adding| $)' || true
  ok "Distribuidor configurado"
fi

paso "5. Publicación y suscripciones push"
if [[ $(consulta central "SELECT COUNT(*) FROM CadenaCentral.sys.tables WHERE name = 'syspublications'") != 0 ]]; then
  aviso "La publicación ya existe"
else
  sql central sql/central/03_replicacion.sql | grep -vE '^(DBCC| $)' || true
fi
for s in A B; do
  esperar "la instantánea inicial en Sucursal $s" 240 \
    bash -c "source '$RAIZ/linux/lib.sh'; [[ \$(consulta sucursal${s,,} 'SELECT COUNT(*) FROM Sucursal$s.dbo.product') -gt 0 ]]"
done

for s in A B; do
  paso "6. Sucursal $s: datos de prueba"
  if [[ $(consulta sucursal${s,,} "SELECT COUNT(*) FROM Sucursal$s.dbo.sale") != 0 ]]; then aviso "Ya tiene ventas (se conservan)"
  else sql sucursal${s,,} sql/sucursal/03_datos.sql SUC=$s; fi
done

paso "7. Central: servidores vinculados, vistas distribuidas y consolidación"
A_SRC=$SUB_A; B_SRC=$SUB_B
(( FISICO )) && { A_SRC="$IP_SUCURSAL_A,1433"; B_SRC="$IP_SUCURSAL_B,1433"; }
sql central sql/central/04_consultas_distribuidas.sql "SRC_A=$A_SRC" "SRC_B=$B_SRC" >/dev/null
_sqlcmd central -Q "EXEC CadenaCentral.dbo.sp_consolidar_ventas"
ok "Base de datos distribuida instalada"

if (( PRUEBAS )); then
  paso "8. Matriz de pruebas P-01 … P-09"
  "$RAIZ/linux/pruebas.sh"
fi

if (( PDF )); then
  paso "9. Reporte técnico en PDF"
  ( cd "$(dirname "$GENERADOR")" || exit 1
    [[ -d node_modules ]] || npm install --silent
    NAVEGADOR=$(navegador) node generar.mjs --version sqlserver )
fi
paso "Terminado"
cat <<EOF
Conexión desde SSMS / Azure Data Studio (usuario sa):
  Central (Publisher)      localhost,$PUERTO_central
  Distribuidor             localhost,$PUERTO_distribuidor
  Sucursal A / Sucursal B  $( (( FISICO )) && echo "$IP_SUCURSAL_A / $IP_SUCURSAL_B" || echo "localhost,$PUERTO_sucursala / localhost,$PUERTO_sucursalb")
EOF
