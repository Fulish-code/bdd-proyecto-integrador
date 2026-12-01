#!/usr/bin/env bash
# Ejecuta la matriz de pruebas (pruebas/P-0N.pasos) y guarda la evidencia en evidencias/P-0N.txt
#   linux/pruebas.sh              todas
#   linux/pruebas.sh P-06 P-07    solo esas
# En modo físico (IP_SUCURSAL_A/B definidas) las pruebas de red piden desconectar el cable
# del equipo y los pasos sobre un nodo aislado se muestran para ejecutarlos en ese equipo.
source "$(dirname "$0")/lib.sh"
trap - ERR; set +e
EV=$RAIZ/evidencias; mkdir -p "$EV"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
FISICO=0; [[ -n $IP_SUCURSAL_A || -n $IP_SUCURSAL_B ]] && FISICO=1
declare -A AISLADO=()

ahora() { date '+%H:%M:%S.%3N'; }
ms()    { date +%s%3N; }

# Ejecuta un bloque SQL e imprime nodo, consulta y resultado
bloque() {  # bloque <nodo> <base> <archivo-con-sql>
  local n=$1 db=$2 f=$3
  printf '\n┌─ %s · %s · %s\n' "$n" "$db" "$(ahora)"
  sed 's/^/│ /' "$f"
  echo "└─ resultado:"
  if (( FISICO )) && [[ -n ${AISLADO[$n]:-} ]]; then
    echo "(nodo aislado: ejecuta este bloque en SSMS en el equipo de $n y anota el resultado)"
    read -r -p "Enter cuando termines… " _ </dev/tty
    return
  fi
  { echo "USE [$db];"; echo "GO"; cat "$f"; } |
    _sqlcmd "$n" -v "PUBLISHER=$PUBLISHER" "SUB_A=$SUB_A" "SUB_B=$SUB_B" 2>&1 |
    grep -v "^Changed database context" | tr -d '\r'
  return 0
}

red() {  # red cortar|restaurar <nodo>
  local acc=$1 n=$2 c; c=$(contenedor "$n")
  if (( FISICO )); then
    if [[ $acc == cortar ]]; then
      read -r -p ">>> Desconecta el cable / Wi-Fi del equipo de $n y presiona Enter… " _ </dev/tty; AISLADO[$n]=1
    else
      read -r -p ">>> Vuelve a conectar el equipo de $n y presiona Enter… " _ </dev/tty; unset "AISLADO[$n]"
    fi
  elif [[ $acc == cortar ]]; then
    # Se guarda la IP para reconectar con la misma, como al volver a enchufar el cable:
    # las conexiones TCP abiertas (p. ej. la del agente de distribución) se reanudan.
    M inspect "$c" --format '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' > "$EV/.ip_$n"
    echo "\$ $(motor) network disconnect $RED $c"; M network disconnect "$RED" "$c" && echo "desconectado a las $(date +%T)"
  else
    reconectar "$n"
  fi
}

reconectar() {  # reconectar <nodo>  (misma IP y alias que antes del corte)
  local n=$1 c ip=(); c=$(contenedor "$n")
  M inspect "$c" --format '{{json .NetworkSettings.Networks}}' | grep -q "\"$RED\"" && return 0
  [[ -s $EV/.ip_$n ]] && ip=(--ip "$(cat "$EV/.ip_$n")")
  echo "\$ $(motor) network connect --alias $n ${ip[*]} $RED $c"
  M network connect --alias "$n" "${ip[@]}" "$RED" "$c" && echo "reconectado a las $(date +%T)"
}

ejecutar() {  # ejecutar <archivo.pasos>
  local f=$1 linea nodo db sqlf modo='' n=0 t0=0 pids=()
  while IFS= read -r linea || [[ -n $linea ]]; do
    linea=${linea%$'\r'}
    if [[ -n $modo ]]; then                                   # dentro de un bloque SQL
      if [[ $linea == FIN ]]; then
        if [[ $modo == paralelo ]]; then
          bloque "$nodo" "$db" "$sqlf" > "$sqlf.out" 2>&1 & pids+=($!); sleep 0.5
        else bloque "$nodo" "$db" "$sqlf"; fi
        modo=; continue
      fi
      printf '%s\n' "$linea" >> "$sqlf"; continue
    fi
    case $linea in
      TITULO\ *)  printf '%s\n%s\nEjecutado: %s\n' "${linea#TITULO }" "$(printf '=%.0s' {1..72})" "$(date '+%F %T')" ;;
      NOTA\ *)    printf '\n>>> %s\n' "${linea#NOTA }" ;;
      SQL\ *)     read -r _ nodo db <<<"$linea"; sqlf=$TMP/b$((n++)).sql; : > "$sqlf"
                  modo=${enpar:+paralelo}; modo=${modo:-normal} ;;
      PARALELO)   enpar=1; pids=() ;;
      "FIN PARALELO") wait "${pids[@]}"; for o in "$TMP"/b*.sql.out; do cat "$o"; rm -f "$o"; done; enpar= ;;
      ESPERAR\ *) sleep "${linea#ESPERAR }" ;;
      ESPERAR_HASTA\ *)
        local resto=${linea#ESPERAR_HASTA } q=${linea#*:: } en t v i
        read -r en t v _ <<<"${resto%% ::*}"
        for (( i = 0; i < t; i++ )); do
          [[ $(consulta "$en" "$q" 2>/dev/null) == "$v" ]] && break; sleep 1
        done
        (( i >= t )) && printf '\n>>> (aviso) %s no devolvió %s en %s s\n' "$en" "$v" "$t" ;;
      CRONO_INICIO) t0=$(ms) ;;
      CRONO_FIN\ *) printf '\n>>> %s: %s ms\n' "${linea#CRONO_FIN }" "$(( $(ms) - t0 ))" ;;
      RED_CORTAR\ *)    printf '\n>>> Se aísla %s de la red\n' "${linea#RED_CORTAR }"; red cortar "${linea#RED_CORTAR }" ;;
      RED_RESTAURAR\ *) printf '\n>>> Se restablece la red de %s\n' "${linea#RED_RESTAURAR }"; red restaurar "${linea#RED_RESTAURAR }" ;;
      ''|\#*) ;;
      *) aviso "Instrucción desconocida en $(basename "$f"): $linea" ;;
    esac
  done < "$f"
}

for n in central distribuidor sucursala sucursalb; do
  sql_ok "$n" >/dev/null 2>&1 || error "No responde el nodo $n; ¿corriste linux/instalar.sh?"
done
pruebas=("$@"); [[ ${#pruebas[@]} -eq 0 ]] && pruebas=(P-01 P-02 P-03 P-04 P-05 P-06 P-07 P-08 P-09)
for p in "${pruebas[@]}"; do
  [[ -f $RAIZ/pruebas/$p.pasos ]] || error "No existe pruebas/$p.pasos"
  printf 'Ejecutando %s… ' "$p"
  ejecutar "$RAIZ/pruebas/$p.pasos" > "$EV/$p.txt" 2>&1
  echo "evidencias/$p.txt"
done
# Si una prueba de red quedó a medias, no dejar el nodo aislado
(( FISICO )) || reconectar sucursalb >/dev/null 2>&1 || true
