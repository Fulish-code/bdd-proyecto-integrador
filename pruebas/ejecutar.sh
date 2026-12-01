#!/usr/bin/env bash
# Matriz de pruebas P-01 … P-09. Cada prueba guarda su evidencia
# (nodo, consulta ejecutada, hora y resultado) en evidencias/P-0N.txt
#   pruebas/ejecutar.sh             -> todas
#   pruebas/ejecutar.sh P-06 P-07   -> solo esas
set -uo pipefail
cd "$(dirname "$0")/.."
source infra/config.env
EV=evidencias; mkdir -p "$EV"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

# corre <instancia> <base> <<'SQL' … SQL   -> imprime nodo, SQL y resultado
corre() {
  local n=$1 db=$2 sql; sql=$(cat)
  printf '\n┌─ %s · %s · %s\n' "$n" "$db" "$(date '+%H:%M:%S.%3N')"
  sed 's/^/│ /' <<<"$sql"
  echo "└─ resultado:"
  podman exec -i "$n" psql -X -U postgres -d "$db" -P pager=off <<<"$sql" 2>&1
}
nota()   { printf '\n>>> %s\n' "$*"; }
titulo() { printf '%s\n%s\nEjecutado: %s\n' "$1" "$(printf '=%.0s' {1..72})" "$(date '+%F %T')"; }
valor()  { podman exec -i "$1" psql -X -U postgres -d "$2" -Atc "$3" 2>/dev/null; }
SA="'00000000-0000-0000-0000-00000000000a'"

P01() {
  titulo "P-01 · Insertar una venta en Sucursal A"
  nota "Antes de la venta"
  corre sucursala sucursal_a <<'SQL'
SELECT p.sku, s.balance FROM stock s JOIN product p USING (product_id) WHERE p.sku IN ('ABR-001','BEB-002') ORDER BY 1;
SELECT count(*) AS ventas_en_fragmento_a FROM sale;
SQL
  nota "Venta: 2 × ABR-001 + 3 × BEB-002 a la clienta con RFC LOVA900312AB1 (una sola transacción)"
  corre sucursala sucursal_a <<'SQL'
SELECT * FROM registrar_venta('cajero1.a', '[{"sku":"ABR-001","amount":2},{"sku":"BEB-002","amount":3}]', 'LOVA900312AB1') \gset
SELECT sale_id, store_id, username, cliente, total, partidas FROM v_venta_total WHERE sale_id = :'venta';
SELECT p.sku, d.amount, d.price FROM sale_detail d JOIN product p USING (product_id) WHERE d.sale_id = :'venta';
SQL
  nota "Después: ABR-001 bajó 2, BEB-002 bajó 3 y la venta está en el fragmento de A"
  corre sucursala sucursal_a <<'SQL'
SELECT p.sku, s.balance FROM stock s JOIN product p USING (product_id) WHERE p.sku IN ('ABR-001','BEB-002') ORDER BY 1;
SELECT count(*) AS ventas_en_fragmento_a FROM sale;
SELECT sku, entradas, vendido, balance, diferencia FROM v_auditoria_stock WHERE sku IN ('ABR-001','BEB-002');
SQL
}

P02() {
  titulo "P-02 · Insertar una venta en Sucursal B"
  corre sucursalb sucursal_b <<'SQL'
SELECT * FROM registrar_venta('cajero1.b', '[{"sku":"LIM-001","amount":1},{"sku":"ABR-007","amount":1}]') \gset
SELECT sale_id, store_id, username, cliente, total FROM v_venta_total WHERE sale_id = :'venta';
SELECT store_id, count(*) AS ventas FROM sale GROUP BY store_id;   -- en B solo hay ventas de B
SQL
  nota "El fragmento de B rechaza filas de A: el predicado de fragmentación es un CHECK"
  corre sucursalb sucursal_b <<'SQL'
INSERT INTO sale (store_id, user_id)
SELECT '00000000-0000-0000-0000-00000000000a', user_id FROM user_account WHERE username = 'cajero1.b';
SQL
  nota "Desde Central cada venta aparece en la partición de su sucursal"
  corre central cadena_central <<'SQL'
SELECT tableoid::regclass AS particion, count(*) AS ventas FROM global.sale GROUP BY 1 ORDER BY 1;
SQL
}

P03() {
  titulo "P-03 · Consultar ventas consolidadas"
  nota "Totales de cada sucursal consultados localmente"
  corre sucursala sucursal_a <<'SQL'
SELECT count(*) AS ventas, sum(total) AS importe FROM v_venta_total;
SQL
  corre sucursalb sucursal_b <<'SQL'
SELECT count(*) AS ventas, sum(total) AS importe FROM v_venta_total;
SQL
  nota "Reporte consolidado EN VIVO desde Central (postgres_fdw)"
  corre central cadena_central <<'SQL'
SELECT coalesce(sucursal::text, 'TOTAL') AS sucursal, sum(ventas) AS ventas, sum(unidades) AS unidades, sum(importe) AS importe
FROM v_reporte_ventas GROUP BY ROLLUP (sucursal) ORDER BY 1;
-- Sin duplicados: cada sale_id aparece una sola vez en la unión de fragmentos
SELECT count(*) AS filas, count(DISTINCT sale_id) AS ventas_distintas FROM global.sale;
-- Top 5 productos de la cadena
SELECT p.sku, p.name, sum(d.amount) AS unidades, sum(d.amount * d.price) AS importe
FROM global.sale_detail d JOIN product p USING (product_id)
GROUP BY p.sku, p.name ORDER BY importe DESC LIMIT 5;
SQL
  nota "Plan de ejecución: sin filtro consulta ambas sucursales; con filtro por store_id solo una (poda de particiones)"
  corre central cadena_central <<'SQL'
EXPLAIN (VERBOSE, COSTS OFF) SELECT count(*) FROM global.sale;
EXPLAIN (VERBOSE, COSTS OFF) SELECT count(*) FROM global.sale WHERE store_id = '00000000-0000-0000-0000-00000000000a';
SQL
  nota "Consolidación en tablas locales de Central y comparación con el reporte en vivo"
  corre central cadena_central <<'SQL'
SELECT * FROM consolidar_ventas();
SELECT coalesce(sucursal::text, 'TOTAL') AS sucursal, sum(ventas) AS ventas, sum(importe) AS importe
FROM v_reporte_ventas_local GROUP BY ROLLUP (sucursal) ORDER BY 1;
SQL
}

P04() {
  titulo "P-04 · Modificar un producto en el nodo que publica el catálogo"
  nota "Antes: ABR-003 en los cuatro nodos"
  for n in "central cadena_central" "distribuidor distribucion" "sucursala sucursal_a" "sucursalb sucursal_b"; do
    corre $n <<'SQL'
SELECT sku, name, price FROM product WHERE sku IN ('ABR-003','NUE-001') ORDER BY sku;
SQL
  done
  nota "Cambio en Central: sube el precio de ABR-003 y se da de alta NUE-001"
  corre central cadena_central <<'SQL'
UPDATE product SET price = 52.40 WHERE sku = 'ABR-003';
INSERT INTO product (sku, name, supplier_id, price)
SELECT 'NUE-001', 'Galletas integrales 300 g', supplier_id, 41.00 FROM supplier WHERE name = 'Distribuidora del Pacífico';
SQL
  local t0 i; t0=$(date +%s%N)
  for i in $(seq 1 100); do
    [[ $(valor sucursala sucursal_a "SELECT price FROM product WHERE sku='NUE-001'") == 41.00 &&
       $(valor sucursalb sucursal_b "SELECT price FROM product WHERE sku='NUE-001'") == 41.00 ]] && break
    sleep 0.1
  done
  nota "Latencia medida Central → Distribuidor → Sucursales: $(( ($(date +%s%N) - t0) / 1000000 )) ms"
  nota "Después: el cambio llegó a ambas sucursales pasando por el distribuidor"
  for n in "distribuidor distribucion" "sucursala sucursal_a" "sucursalb sucursal_b"; do
    corre $n <<'SQL'
SELECT sku, name, price FROM product WHERE sku IN ('ABR-003','NUE-001') ORDER BY sku;
SQL
  done
  nota "Estado de la replicación en el distribuidor (un emisor por suscriptor)"
  corre distribuidor distribucion <<'SQL'
SELECT application_name AS suscriptor, state, sent_lsn, replay_lsn, replay_lag FROM pg_stat_replication ORDER BY 1;
SQL
  nota "La sucursal no puede modificar el catálogo localmente (trigger que el proceso de replicación no dispara)"
  corre sucursala sucursal_a <<'SQL'
UPDATE product SET price = 1 WHERE sku = 'ABR-003';
SQL
}

P05() {
  titulo "P-05 · Reconstruir la entidad fragmentada verticalmente (customer)"
  nota "Los dos fragmentos verticales en Central"
  corre central cadena_central <<'SQL'
SELECT * FROM customer_general ORDER BY last_name LIMIT 3;
SELECT c.* FROM customer_contact c JOIN customer_general g USING (customer_id) ORDER BY g.last_name LIMIT 3;
SQL
  nota "Reconstrucción: customer = customer_general ⟕ customer_contact por customer_id"
  corre central cadena_central <<'SQL'
SELECT * FROM customer ORDER BY last_name LIMIT 3;
SELECT (SELECT count(*) FROM customer_general) AS generales, (SELECT count(*) FROM customer_contact) AS contactos,
       (SELECT count(*) FROM customer) AS reconstruidos,
       (SELECT count(*) FROM customer_general g WHERE NOT EXISTS (SELECT 1 FROM customer_contact c WHERE c.customer_id = g.customer_id)) AS sin_contacto;
SQL
  nota "En la sucursal solo existe el fragmento general (no hay datos de contacto)"
  corre sucursala sucursal_a <<'SQL'
SELECT column_name, data_type FROM information_schema.columns WHERE table_name = 'customer_general' ORDER BY ordinal_position;
SELECT to_regclass('customer_contact') AS customer_contact_en_sucursal;
SQL
  nota "Fragmentación MIXTA de stock: π balance (cada sucursal) ⋈ π min/max (Central)"
  corre central cadena_central <<'SQL'
SELECT sucursal, sku, balance, min_stock, max_stock, bajo_minimo FROM v_stock WHERE sku IN ('ABR-001','LAC-002') ORDER BY sku, sucursal;
SELECT sucursal, count(*) AS productos, count(*) FILTER (WHERE bajo_minimo) AS bajo_minimo,
       count(*) FILTER (WHERE balance IS NULL) AS sin_fragmento_operativo
FROM v_stock GROUP BY sucursal ORDER BY 1;
SQL
}

P06() {
  titulo "P-06 · Operaciones concurrentes sobre existencias limitadas (LAC-002 en Sucursal A)"
  nota "Estado inicial: 1 unidad"
  corre sucursala sucursal_a <<'SQL'
SELECT sku, entradas, vendido, balance, diferencia FROM v_auditoria_stock WHERE sku = 'LAC-002';
SQL
  nota "Caso 1 · venta_ingenua (lee sin bloquear, espera 3 s, escribe): dos cajas venden 1 unidad a la vez"
  corre sucursala sucursal_a > "$TMP/1" <<'SQL' &
SELECT * FROM venta_ingenua('cajero1.a', 'LAC-002', 1, 3000);
SQL
  sleep 0.5
  corre sucursala sucursal_a > "$TMP/2" <<'SQL' &
SELECT * FROM venta_ingenua('cajero2.a', 'LAC-002', 1, 3000);
SQL
  wait; cat "$TMP/1" "$TMP/2"
  nota "Resultado: las dos ventas pasaron; se vendieron 2 unidades de 1 (actualización perdida, diferencia = 1)"
  corre sucursala sucursal_a <<'SQL'
SELECT sku, entradas, vendido, esperado, balance, diferencia FROM v_auditoria_stock WHERE sku = 'LAC-002';
SQL
  nota "Se repone 1 unidad para repetir el escenario con la función correcta (la diferencia queda como evidencia)"
  corre sucursala sucursal_a <<'SQL'
SELECT reabastecer('LAC-002', 1);
SELECT sku, balance, diferencia FROM v_auditoria_stock WHERE sku = 'LAC-002';
SQL
  nota "Caso 2 · registrar_venta (SELECT … FOR UPDATE + UPDATE condicionado): la primera retiene la transacción 3 s"
  corre sucursala sucursal_a > "$TMP/3" <<'SQL' &
\timing on
SELECT * FROM registrar_venta('cajero1.a', '[{"sku":"LAC-002","amount":1}]', NULL, 3000);
SQL
  sleep 0.5
  corre sucursala sucursal_a > "$TMP/4" <<'SQL' &
\timing on
SELECT * FROM registrar_venta('cajero2.a', '[{"sku":"LAC-002","amount":1}]');
SQL
  wait; cat "$TMP/3" "$TMP/4"
  nota "Resultado: una sola venta; la segunda esperó el bloqueo (~2.5 s), re-evaluó la existencia y se rechazó completa"
  corre sucursala sucursal_a <<'SQL'
SELECT sku, entradas, vendido, esperado, balance, diferencia FROM v_auditoria_stock WHERE sku = 'LAC-002';
SQL
  nota "Caso 3 · mismo escenario con nivel SERIALIZABLE y la función ingenua: PostgreSQL detecta el conflicto"
  corre sucursala sucursal_a <<'SQL'
SELECT reabastecer('LAC-002', 1);
SQL
  corre sucursala sucursal_a > "$TMP/5" <<'SQL' &
BEGIN ISOLATION LEVEL SERIALIZABLE;
SELECT * FROM venta_ingenua('cajero1.a', 'LAC-002', 1, 3000);
COMMIT;
SQL
  sleep 0.5
  corre sucursala sucursal_a > "$TMP/6" <<'SQL' &
BEGIN ISOLATION LEVEL SERIALIZABLE;
SELECT * FROM venta_ingenua('cajero2.a', 'LAC-002', 1, 3000);
COMMIT;
SQL
  wait; cat "$TMP/5" "$TMP/6"
  corre sucursala sucursal_a <<'SQL'
SELECT sku, entradas, vendido, esperado, balance, diferencia FROM v_auditoria_stock WHERE sku = 'LAC-002';
SQL
}

P07() {
  titulo "P-07 · Interrumpir la comunicación (Sucursal B aislada de la red)"
  nota "Se desconecta el contenedor sucursalb de la red (equivale a desconectar el cable o el Wi-Fi del equipo de B)"
  echo "\$ podman network disconnect $RED sucursalb"
  podman network disconnect "$RED" sucursalb && echo "desconectado a las $(date +%T)"
  nota "1) Central modifica el catálogo durante la partición"
  corre central cadena_central <<'SQL'
UPDATE product SET price = 30.00 WHERE sku = 'LAC-001';
SELECT sku, price FROM product WHERE sku = 'LAC-001';
SQL
  sleep 5
  nota "2) El distribuidor y Sucursal A reciben el cambio; Sucursal B conserva el precio anterior"
  for n in "distribuidor distribucion" "sucursala sucursal_a" "sucursalb sucursal_b"; do
    corre $n <<'SQL'
SELECT sku, price FROM product WHERE sku = 'LAC-001';
SQL
  done
  nota "3) En el distribuidor: el slot de B retiene los cambios que no ha podido entregar (A ya está al día)"
  corre distribuidor distribucion <<'SQL'
SELECT slot_name, active, pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_lsn(), confirmed_flush_lsn)) AS pendiente_por_entregar,
       wal_status
FROM pg_replication_slots ORDER BY 1;
SQL
  nota "4) Sucursal B sigue vendiendo (operación local)… con el precio ANTERIOR de LAC-001"
  corre sucursalb sucursal_b <<'SQL'
SELECT * FROM registrar_venta('cajero2.b', '[{"sku":"LAC-001","amount":4}]') \gset
SELECT p.sku, d.amount, d.price AS precio_cobrado FROM sale_detail d JOIN product p USING (product_id) WHERE d.sale_id = :'venta';
SQL
  nota "5) Sucursal A sigue operando con normalidad (ya con el precio nuevo)"
  corre sucursala sucursal_a <<'SQL'
SELECT * FROM registrar_venta('cajero2.a', '[{"sku":"LAC-001","amount":1}]');
SQL
  nota "6) Las consultas de Central que necesitan a B fallan"
  corre central cadena_central <<'SQL'
\timing on
SELECT sucursal, sum(ventas) AS ventas FROM v_reporte_ventas GROUP BY sucursal;
SQL
  nota "7) …pero si solo se necesita A, la poda de particiones evita contactar a B y la consulta funciona"
  corre central cadena_central <<SQL
SELECT count(*) AS ventas_a FROM global.sale WHERE store_id = $SA;
SQL
  nota "8) Consolidación: A se actualiza, B queda en la bitácora con error; el reporte local sigue disponible (atrasado)"
  corre central cadena_central <<'SQL'
SELECT * FROM consolidar_ventas();
SELECT coalesce(sucursal::text, 'TOTAL') AS sucursal, sum(ventas) AS ventas, sum(importe) AS importe
FROM v_reporte_ventas_local GROUP BY ROLLUP (sucursal) ORDER BY 1;
SQL
}

P08() {
  titulo "P-08 · Restablecer la comunicación"
  echo "\$ podman network connect $RED sucursalb"
  podman network connect "$RED" sucursalb && echo "reconectado a las $(date +%T)"
  local i
  for i in $(seq 1 120); do
    [[ $(valor sucursalb sucursal_b "SELECT price FROM product WHERE sku='LAC-001'") == 30.00 ]] && break
    sleep 1
  done
  nota "Sincronización automática después de ~${i} s, sin intervención manual"
  nota "1) El cambio pendiente llegó a B"
  corre sucursalb sucursal_b <<'SQL'
SELECT sku, price FROM product WHERE sku = 'LAC-001';
SELECT subname, received_lsn, latest_end_time FROM pg_stat_subscription WHERE relid IS NULL;
SQL
  corre distribuidor distribucion <<'SQL'
SELECT slot_name, active, pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_lsn(), confirmed_flush_lsn)) AS pendiente_por_entregar
FROM pg_replication_slots ORDER BY 1;
SQL
  nota "2) Las consultas en vivo vuelven a funcionar y la consolidación recupera la venta hecha durante la partición"
  corre central cadena_central <<'SQL'
SELECT * FROM consolidar_ventas();
SELECT coalesce(sucursal::text, 'TOTAL') AS sucursal, sum(ventas) AS ventas, sum(importe) AS importe
FROM v_reporte_ventas GROUP BY ROLLUP (sucursal) ORDER BY 1;
SELECT coalesce(sucursal::text, 'TOTAL') AS sucursal, sum(ventas) AS ventas, sum(importe) AS importe
FROM v_reporte_ventas_local GROUP BY ROLLUP (sucursal) ORDER BY 1;
SELECT cuando, sucursal, resultado FROM rep_bitacora ORDER BY id DESC LIMIT 6;
SQL
  nota "3) Integridad: el catálogo es idéntico en los cuatro nodos (huella MD5 de cada tabla)"
  for n in "central cadena_central" "distribuidor distribucion" "sucursala sucursal_a" "sucursalb sucursal_b"; do
    corre $n <<'SQL'
SELECT (SELECT count(*) FROM product) AS productos,
       (SELECT md5(string_agg(t::text, '|' ORDER BY product_id))  FROM product t)          AS md5_product,
       (SELECT md5(string_agg(t::text, '|' ORDER BY supplier_id)) FROM supplier t)         AS md5_supplier,
       (SELECT md5(string_agg(t::text, '|' ORDER BY store_id))    FROM store t)            AS md5_store,
       (SELECT md5(string_agg(t::text, '|' ORDER BY customer_id)) FROM customer_general t) AS md5_customer;
SQL
  done
  nota "4) Integridad de los fragmentos: copias de Central = datos de cada sucursal"
  corre central cadena_central <<'SQL'
SELECT s.code AS sucursal,
       (SELECT count(*) FROM rep_sale r WHERE r.store_id = s.store_id) AS ventas_copiadas,
       (SELECT count(*) FROM global.sale g WHERE g.store_id = s.store_id) AS ventas_en_sucursal
FROM store s ORDER BY 1;
SQL
  nota "5) Auditoría de inventario (solo filas con diferencia distinta de 0)"
  for n in "sucursala sucursal_a" "sucursalb sucursal_b"; do
    corre $n <<'SQL'
SELECT sku, balance, esperado, diferencia FROM v_auditoria_stock WHERE diferencia <> 0;
SQL
  done
}

P09() {
  titulo "P-09 · Venta con producto inexistente o existencias insuficientes"
  nota "Producto inexistente"
  corre sucursala sucursal_a <<'SQL'
SELECT * FROM registrar_venta('cajero1.a', '[{"sku":"ABR-001","amount":1},{"sku":"XXX-999","amount":1}]');
SQL
  nota "Existencias insuficientes en UNA partida: la venta completa se revierte (atomicidad)"
  corre sucursala sucursal_a <<'SQL'
SELECT (SELECT count(*) FROM sale) AS ventas_antes, (SELECT balance FROM v_auditoria_stock WHERE sku = 'ABR-001') AS abr001_antes;
SELECT * FROM registrar_venta('cajero1.a', '[{"sku":"ABR-001","amount":1},{"sku":"BEB-001","amount":9999}]');
SELECT (SELECT count(*) FROM sale) AS ventas_despues, (SELECT balance FROM v_auditoria_stock WHERE sku = 'ABR-001') AS abr001_despues;
SQL
  nota "Producto dado de baja en Central (active = false) se replica y ya no se puede vender"
  corre central cadena_central <<'SQL'
UPDATE product SET active = false WHERE sku = 'NUE-001';
DELETE FROM product WHERE sku = 'NUE-001';   -- el borrado físico está prohibido
SQL
  sleep 3
  corre sucursala sucursal_a <<'SQL'
SELECT * FROM registrar_venta('cajero1.a', '[{"sku":"NUE-001","amount":1}]');
SQL
  nota "Cantidad inválida, usuario o cliente inexistente"
  corre sucursala sucursal_a <<'SQL'
SELECT * FROM registrar_venta('cajero1.a', '[{"sku":"ABR-001","amount":-2}]');
SELECT * FROM registrar_venta('nadie', '[{"sku":"ABR-001","amount":1}]');
SELECT * FROM registrar_venta('cajero1.a', '[{"sku":"ABR-001","amount":1}]', 'XAXX010101000');
SQL
  nota "Las restricciones de la base protegen aunque se salte la función"
  corre sucursala sucursal_a <<'SQL'
INSERT INTO sale_detail (sale_id, product_id, amount, price) SELECT sale_id, gen_random_uuid(), 1, 10 FROM sale LIMIT 1;
UPDATE stock SET balance = -5 WHERE product_id = (SELECT product_id FROM product WHERE sku = 'ABR-001');
INSERT INTO stock (store_id, product_id, balance) SELECT '00000000-0000-0000-0000-00000000000b', product_id, 1 FROM product LIMIT 1;
SQL
  nota "Devoluciones: no se puede devolver más de lo vendido; una devolución válida regresa existencias"
  corre sucursala sucursal_a <<'SQL'
SELECT d.sale_id AS v FROM sale_detail d JOIN product p USING (product_id) WHERE p.sku = 'ABR-001' AND d.amount = 2 LIMIT 1 \gset
SELECT registrar_devolucion('cajero1.a', :'v', 'ABR-001', 5);
SELECT registrar_devolucion('cajero1.a', :'v', 'ABR-001', 1) IS NOT NULL AS devolucion_registrada;
SELECT sku, balance, devuelto, diferencia FROM v_auditoria_stock WHERE sku = 'ABR-001';
SQL
}

pruebas=("$@"); [[ ${#pruebas[@]} -eq 0 ]] && pruebas=(P-01 P-02 P-03 P-04 P-05 P-06 P-07 P-08 P-09)
for p in "${pruebas[@]}"; do
  echo "Ejecutando $p…"
  "${p/-/}" > "$EV/$p.txt" 2>&1
done
echo "Evidencias en $EV/"
