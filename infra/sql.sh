#!/usr/bin/env bash
# Ejecuta SQL en una instancia con psql (dentro del contenedor, por socket local).
#   infra/sql.sh <instancia> <base> <archivo.sql|-> [VAR=valor …]
#   infra/sql.sh <instancia> <base> -c "consulta"
set -euo pipefail
n=$1 db=$2; shift 2
base=(podman exec -i "$n" psql -X -U postgres -d "$db" -v ON_ERROR_STOP=1 -P pager=off -P footer=on)
if [[ ${1:-} == -c || ${1:-} == -Atc ]]; then exec "${base[@]}" "$1" "$2"; fi
f=$1; shift
vars=(); for v in "$@"; do vars+=(-v "$v"); done
if [[ $f == - ]]; then exec "${base[@]}" "${vars[@]}" -f -; fi
# Se copia la carpeta sql/ al contenedor para que funcionen los \ir (includes relativos)
raiz=$(cd "$(dirname "$0")/.." && pwd)
podman exec "$n" rm -rf /tmp/sql && podman cp "$raiz/sql" "$n:/tmp/sql"
exec "${base[@]}" "${vars[@]}" -f "/tmp/sql/${f#sql/}"
