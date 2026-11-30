#!/usr/bin/env bash
# Ejecuta un script SQL en una instancia (contenedor) con sqlcmd.
# Uso: infra/sql.sh <instancia> <archivo.sql|-> [VAR=valor ...]
#      infra/sql.sh <instancia> -q "consulta"
set -euo pipefail
source "$(dirname "$0")/config.env"
n=$1; shift
base=(podman exec -i "$n" /opt/mssql-tools18/bin/sqlcmd -C -S 127.0.0.1 -U sa -P "$SA_PASSWORD" -I -b -W -s ' | ')
if [[ ${1:-} == -q ]]; then exec "${base[@]}" -Q "$2"; fi
f=$1; shift
vars=(); for v in "$@"; do vars+=(-v "$v"); done
if [[ $f == - ]]; then exec "${base[@]}" "${vars[@]}"; fi
exec "${base[@]}" "${vars[@]}" < "$f"
