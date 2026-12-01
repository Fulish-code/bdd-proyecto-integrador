#!/usr/bin/env bash
# Instalación completa y reproducible en modo SIMULACIÓN (los 4 nodos en esta máquina).
#   infra/instalar.sh            -> borra todo y lo crea desde cero
# Para los equipos físicos se ejecutan los mismos scripts en cada nodo (docs/DESPLIEGUE.md).
set -euo pipefail
cd "$(dirname "$0")/.."
source infra/config.env
S=infra/sql.sh
paso() { printf '\n\033[1m== %s ==\033[0m\n' "$*"; }

paso "0. Eliminando instancias anteriores"
podman rm -f central distribuidor sucursala sucursalb >/dev/null 2>&1 || true
podman volume rm -f central-datos distribuidor-datos sucursala-datos sucursalb-datos >/dev/null 2>&1 || true

paso "1. Levantando instancias"
SIMULAR=1 infra/levantar.sh

paso "2. Central: esquema y catálogo maestro"
$S central postgres sql/central/01_esquema.sql >/dev/null
$S central cadena_central sql/central/02_datos.sql

for s in a b; do
  paso "3. Sucursal ${s^^}: esquema y funciones"
  $S sucursal$s postgres sql/sucursal/01_esquema.sql SUC=$s >/dev/null
  $S sucursal$s sucursal_$s sql/sucursal/02_funciones.sql "FDW_PASS=$FDW_PASSWORD" >/dev/null
done

paso "4. Central: publicación"
$S central cadena_central sql/central/03_publicacion.sql "REPL_PASS=$REPL_PASSWORD"

paso "5. Distribuidor: suscripción a Central y re-publicación"
$S distribuidor postgres sql/distribuidor/01_distribuidor.sql \
   CENTRAL_HOST=central CENTRAL_PORT=5432 "REPL_PASS=$REPL_PASSWORD"
until [[ $($S distribuidor distribucion -Atc "SELECT count(*) FROM product" 2>/dev/null || echo 0) -gt 0 ]]; do printf .; sleep 1; done
echo "distribuidor recibió el catálogo"

for s in a b; do
  paso "6. Sucursal ${s^^}: suscripción al distribuidor"
  $S sucursal$s sucursal_$s sql/sucursal/04_suscripcion.sql \
     DIST_HOST=distribuidor DIST_PORT=5432 "REPL_PASS=$REPL_PASSWORD"
done
for s in a b; do
  until [[ $($S sucursal$s sucursal_$s -Atc "SELECT count(*) FROM pg_subscription_rel WHERE srsubstate <> 'r'" 2>/dev/null) == 0 \
        && $($S sucursal$s sucursal_$s -Atc "SELECT count(*) FROM product") -gt 0 ]]; do printf .; sleep 1; done
  echo "sucursal ${s^^} sincronizada"
done

for s in a b; do
  paso "7. Sucursal ${s^^}: datos de prueba"
  $S sucursal$s sucursal_$s sql/sucursal/03_datos.sql
done

paso "8. Central: tablas foráneas, relaciones globales y consolidación"
$S central cadena_central sql/central/04_consultas_distribuidas.sql \
   A_HOST=$HOST_SUCURSAL_A A_PORT=$PORT_SUCURSAL_A B_HOST=$HOST_SUCURSAL_B B_PORT=$PORT_SUCURSAL_B \
   "FDW_PASS=$FDW_PASSWORD" >/dev/null
$S central cadena_central -c "SELECT * FROM consolidar_ventas()"
paso "Instalación terminada"
