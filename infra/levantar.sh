#!/usr/bin/env bash
# Levanta las instancias PostgreSQL en contenedores (podman).
#   infra/levantar.sh                -> Nodo 1: central (Publisher) + distribuidor (Distributor)
#   SIMULAR=1 infra/levantar.sh      -> además sucursala y sucursalb en esta misma máquina
#   infra/levantar.sh sucursala      -> solo esa instancia (p. ej. en el equipo de la Sucursal A)
set -euo pipefail
cd "$(dirname "$0")"; source ./config.env
podman network exists "$RED" || podman network create "$RED" >/dev/null

instancias=("$@")
if [[ ${#instancias[@]} -eq 0 ]]; then
  instancias=(central distribuidor); [[ ${SIMULAR:-0} == 1 ]] && instancias+=(sucursala sucursalb)
fi
for n in "${instancias[@]}"; do
  p=PUERTO_$n
  if podman container exists "$n"; then podman start "$n" >/dev/null
  else
    podman run -d --name "$n" --hostname "$n" --network "$RED" -p "${!p}:5432" \
      -e POSTGRES_PASSWORD="$PG_PASSWORD" -e TZ=America/Mazatlan -e PGTZ=America/Mazatlan \
      -v "$n-datos:/var/lib/postgresql" "$IMG" \
      -c wal_level=logical -c max_replication_slots=10 -c max_wal_senders=10 \
      -c max_slot_wal_keep_size=2GB -c wal_sender_timeout=30s -c wal_receiver_timeout=30s \
      -c log_min_messages=info >/dev/null
  fi
  printf 'Esperando %s' "$n"
  until podman exec "$n" pg_isready -q -U postgres 2>/dev/null; do printf .; sleep 1; done
  sleep 2; echo " listo (puerto ${!p})"
done
