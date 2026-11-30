#!/usr/bin/env bash
# Instalación completa y reproducible (modo simulación: los 4 nodos en esta máquina).
#   SIMULAR=1 infra/instalar.sh          -> crea todo desde cero
# En el despliegue físico se ejecutan los mismos scripts SQL en cada equipo
# (ver docs/DESPLIEGUE.md); este script automatiza el orden.
set -euo pipefail
cd "$(dirname "$0")/.."
source infra/config.env
DIST_PASS='Dist#Proyecto2026'
S=infra/sql.sh
paso() { printf '\n\033[1m== %s ==\033[0m\n' "$*"; }

if [[ ${LIMPIAR:-1} == 1 ]]; then
  paso "Eliminando instancias anteriores"
  podman rm -f central distribuidor sucursala sucursalb 2>/dev/null || true
  podman volume rm -f central-datos distribuidor-datos sucursala-datos sucursalb-datos 2>/dev/null || true
fi
paso "1. Levantando instancias"
SIMULAR=1 infra/levantar.sh

paso "2. Central: esquema y catálogo maestro"
$S central sql/central/01_esquema.sql
$S central sql/central/02_datos.sql

for s in A B; do
  paso "3. Sucursal $s: esquema y procedimientos"
  $S sucursal${s,,} sql/sucursal/01_esquema.sql SUC=$s
  $S sucursal${s,,} sql/sucursal/02_procedimientos.sql SUC=$s
done

paso "4. Distribuidor"
podman exec distribuidor mkdir -p /var/opt/mssql/ReplData
$S distribuidor sql/distribuidor/01_distribuidor.sql "SA_PASS=$SA_PASSWORD" "DIST_PASS=$DIST_PASS" | grep -v '^Creat' || true

paso "5. Publicación y suscripciones"
$S central sql/central/03_replicacion.sql "SA_PASS=$SA_PASSWORD" "DIST_PASS=$DIST_PASS" \
   SUB_A=$NOMBRE_SUCURSAL_A SUB_B=$NOMBRE_SUCURSAL_B | grep -v DBCC || true

paso "6. Esperando la instantánea inicial en las sucursales"
for s in A B; do
  until [[ $($S sucursal${s,,} -q "SET NOCOUNT ON; SELECT COUNT(*) FROM Sucursal$s.dbo.product" | tail -1 | tr -d ' ') -gt 0 ]] 2>/dev/null; do
    printf .; sleep 3; done; echo " Sucursal $s recibió el catálogo"
done

for s in A B; do
  paso "7. Sucursal $s: datos de prueba"
  $S sucursal${s,,} sql/sucursal/03_datos.sql SUC=$s
done

paso "8. Central: servidores vinculados, vistas distribuidas y consolidación"
$S central sql/central/04_consultas_distribuidas.sql "SA_PASS=$SA_PASSWORD" SUB_A=$NOMBRE_SUCURSAL_A SUB_B=$NOMBRE_SUCURSAL_B
$S central -q "EXEC CadenaCentral.dbo.sp_consolidar_ventas"
paso "Instalación terminada"
