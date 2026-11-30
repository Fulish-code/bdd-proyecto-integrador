#!/usr/bin/env bash
# Matriz de pruebas P-01 … P-09. Cada prueba guarda su evidencia
# (consulta ejecutada + resultado + hora) en evidencias/P-0N.txt
# Uso: pruebas/ejecutar.sh            -> todas
#      pruebas/ejecutar.sh P-06 P-07  -> solo esas
set -uo pipefail
cd "$(dirname "$0")/.."
source infra/config.env
EV=evidencias; mkdir -p "$EV"
A=00000000-0000-0000-0000-00000000000A
B=00000000-0000-0000-0000-00000000000B

# corre <instancia> [base] <<'SQL' ... SQL   -> imprime nodo, SQL y resultado
corre() {
  local n=$1 db=${2:-master} sql; sql=$(cat)
  printf '\n┌─ %s · %s · %s\n' "$n" "$db" "$(date '+%H:%M:%S')"
  sed 's/^/│ /' <<<"$sql"
  echo "└─ resultado:"
  printf 'USE %s;\n%s\n' "$db" "$sql" | infra/sql.sh "$n" - 2>&1 | grep -v "^Changed database context"
}
nota() { printf '\n>>> %s\n' "$*"; }
titulo() { printf '%s\n%s\nEjecutado: %s\n' "$1" "$(printf '=%.0s' {1..70})" "$(date '+%F %T')"; }

P01() {
  titulo "P-01 · Insertar una venta en Sucursal A"
  nota "Existencias antes de la venta"
  corre sucursala SucursalA <<'SQL'
SELECT p.sku, s.balance FROM dbo.stock s JOIN dbo.product p ON p.product_id = s.product_id
WHERE p.sku IN ('ABR-001','BEB-002') ORDER BY p.sku;
SELECT COUNT(*) AS ventas_en_fragmento_A FROM dbo.sale;
SQL
  nota "Venta: 2 x ABR-001 + 3 x BEB-002 a cliente con RFC LOVA900312AB1 (una sola transacción)"
  corre sucursala SucursalA <<'SQL'
DECLARE @id UNIQUEIDENTIFIER;
EXEC dbo.sp_registrar_venta @username = 'cajero1.a',
     @items = N'[{"sku":"ABR-001","amount":2},{"sku":"BEB-002","amount":3}]',
     @rfc = 'LOVA900312AB1', @sale_id = @id OUTPUT;
SELECT * FROM dbo.v_venta_total WHERE sale_id = @id;
SELECT p.sku, d.amount, d.price FROM dbo.sale_detail d JOIN dbo.product p ON p.product_id = d.product_id WHERE d.sale_id = @id;
SQL
  nota "Existencias después: ABR-001 bajó 2 y BEB-002 bajó 3; la venta está en el fragmento de A"
  corre sucursala SucursalA <<'SQL'
SELECT p.sku, s.balance FROM dbo.stock s JOIN dbo.product p ON p.product_id = s.product_id
WHERE p.sku IN ('ABR-001','BEB-002') ORDER BY p.sku;
SELECT COUNT(*) AS ventas_en_fragmento_A FROM dbo.sale;
SELECT sku, diferencia FROM dbo.v_auditoria_stock WHERE sku IN ('ABR-001','BEB-002');
SQL
}

P02() {
  titulo "P-02 · Insertar una venta en Sucursal B"
  corre sucursalb SucursalB <<'SQL'
DECLARE @id UNIQUEIDENTIFIER;
EXEC dbo.sp_registrar_venta @username = 'cajero1.b',
     @items = N'[{"sku":"LIM-001","amount":1},{"sku":"ABR-007","amount":1}]', @sale_id = @id OUTPUT;
SELECT sale_id, store_id, username, cliente, total FROM dbo.v_venta_total WHERE sale_id = @id;
SELECT store_id, COUNT(*) AS ventas FROM dbo.sale GROUP BY store_id;   -- solo existe B
SQL
  nota "El fragmento de B no acepta ventas de A (predicado de fragmentación como CHECK)"
  corre sucursalb SucursalB <<'SQL'
INSERT dbo.sale (store_id, user_id)
SELECT '00000000-0000-0000-0000-00000000000A', user_id FROM dbo.user_account WHERE username = 'cajero1.b';
SQL
  nota "Desde Central: la venta nueva aparece solo en la rama B de la vista distribuida"
  corre central CadenaCentral <<'SQL'
SELECT st.code AS sucursal, COUNT(*) AS ventas FROM dbo.v_sale s JOIN dbo.store st ON st.store_id = s.store_id GROUP BY st.code;
SQL
}

P03() {
  titulo "P-03 · Consultar ventas consolidadas"
  nota "Conteo en cada nodo (consulta local)"
  corre sucursala SucursalA <<'SQL'
SELECT COUNT(*) AS ventas, SUM(total) AS importe FROM dbo.v_venta_total;
SQL
  corre sucursalb SucursalB <<'SQL'
SELECT COUNT(*) AS ventas, SUM(total) AS importe FROM dbo.v_venta_total;
SQL
  nota "Reporte consolidado en vivo desde Central (servidores vinculados)"
  corre central CadenaCentral <<'SQL'
SELECT COALESCE(sucursal, 'TOTAL') AS sucursal, SUM(ventas) AS ventas, SUM(unidades) AS unidades, SUM(importe) AS importe
FROM dbo.v_reporte_ventas GROUP BY ROLLUP(sucursal);
-- Sin duplicados: cada sale_id aparece una sola vez en la unión
SELECT COUNT(*) AS filas, COUNT(DISTINCT sale_id) AS ventas_distintas FROM dbo.v_sale;
-- Top 5 productos de la cadena
SELECT TOP 5 p.sku, p.name, SUM(d.amount) AS unidades, SUM(d.amount * d.price) AS importe
FROM dbo.v_sale_detail d JOIN dbo.product p ON p.product_id = d.product_id
GROUP BY p.sku, p.name ORDER BY importe DESC;
SQL
  nota "Plan: al filtrar por sucursal, solo se consulta el nodo que corresponde (CHECK del fragmento)"
  corre central CadenaCentral <<'SQL'
SET STATISTICS PROFILE ON;
SELECT COUNT(*) FROM dbo.v_sale WHERE store_id = '00000000-0000-0000-0000-00000000000A';
SET STATISTICS PROFILE OFF;
SQL
  nota "Consolidación a tablas de reporte en Central y comparación"
  corre central CadenaCentral <<'SQL'
EXEC dbo.sp_consolidar_ventas;
SELECT COALESCE(sucursal, 'TOTAL') AS sucursal, SUM(ventas) AS ventas, SUM(importe) AS importe
FROM dbo.v_reporte_ventas_local GROUP BY ROLLUP(sucursal);
SQL
}

P04() {
  titulo "P-04 · Modificar un producto en el nodo que publica el catálogo"
  nota "Antes: precio de ABR-003 en los tres nodos"
  for n in "central CadenaCentral" "sucursala SucursalA" "sucursalb SucursalB"; do
    corre $n <<'SQL'
SELECT sku, name, price FROM dbo.product WHERE sku IN ('ABR-003','NUE-001');
SQL
  done
  nota "Cambio en Central: sube el precio y se da de alta un producto nuevo"
  corre central CadenaCentral <<'SQL'
UPDATE dbo.product SET price = 52.40 WHERE sku = 'ABR-003';
INSERT dbo.product (sku, name, supplier_id, price)
SELECT 'NUE-001', N'Galletas integrales 300 g', supplier_id, 41.00 FROM dbo.supplier WHERE name = N'Distribuidora del Pacífico';
SQL
  nota "Token de seguimiento para medir la latencia de replicación"
  corre central CadenaCentral <<'SQL'
DECLARE @t INT;
EXEC sys.sp_posttracertoken @publication = N'pub_catalogo', @tracer_token_id = @t OUTPUT;
SELECT @t AS tracer_token_id;
SQL
  sleep 15
  corre central CadenaCentral <<'SQL'
DECLARE @tok TABLE (tracer_id INT, publisher_commit DATETIME);
INSERT @tok EXEC sys.sp_helptracertokens @publication = N'pub_catalogo';
DECLARE @t INT = (SELECT MAX(tracer_id) FROM @tok);
EXEC sys.sp_helptracertokenhistory @publication = N'pub_catalogo', @tracer_id = @t;  -- latencias en segundos
SQL
  nota "Después (15 s): el cambio llegó a ambos suscriptores"
  for n in "sucursala SucursalA" "sucursalb SucursalB"; do
    corre $n <<'SQL'
SELECT sku, name, price FROM dbo.product WHERE sku IN ('ABR-003','NUE-001');
SQL
  done
  corre distribuidor distribution <<'SQL'
SELECT TOP 4 a.subscriber_db, h.time, h.comments
FROM dbo.MSdistribution_history h JOIN dbo.MSdistribution_agents a ON a.id = h.agent_id
WHERE h.comments LIKE '%delivered%' ORDER BY h.time DESC;
SQL
  nota "La sucursal no puede modificar el catálogo (trigger NOT FOR REPLICATION)"
  corre sucursala SucursalA <<'SQL'
UPDATE dbo.product SET price = 1 WHERE sku = 'ABR-003';
SQL
}

P05() {
  titulo "P-05 · Reconstruir la entidad fragmentada verticalmente (customer)"
  nota "Fragmentos en Central"
  corre central CadenaCentral <<'SQL'
SELECT TOP 3 * FROM dbo.customer_general ORDER BY last_name;
SELECT TOP 3 * FROM dbo.customer_contact c ORDER BY (SELECT last_name FROM dbo.customer_general g WHERE g.customer_id = c.customer_id);
SQL
  nota "Reconstrucción: customer = customer_general ⋈ customer_contact (customer_id)"
  corre central CadenaCentral <<'SQL'
SELECT TOP 3 customer_id, first_name, last_name, phone_number, email, rfc FROM dbo.customer ORDER BY last_name;
SELECT (SELECT COUNT(*) FROM dbo.customer_general) AS generales, (SELECT COUNT(*) FROM dbo.customer_contact) AS contactos,
       (SELECT COUNT(*) FROM dbo.customer) AS reconstruidos,
       (SELECT COUNT(*) FROM dbo.customer_general g WHERE NOT EXISTS (SELECT 1 FROM dbo.customer_contact c WHERE c.customer_id = g.customer_id)) AS sin_contacto;
SQL
  nota "En la sucursal solo existe el fragmento general (no hay columnas de contacto)"
  corre sucursala SucursalA <<'SQL'
SELECT COLUMN_NAME FROM INFORMATION_SCHEMA.COLUMNS WHERE TABLE_NAME = 'customer_general' ORDER BY ORDINAL_POSITION;
SQL
  nota "Fragmentación mixta de stock: π balance (sucursal) ⋈ π min/max (Central)"
  corre central CadenaCentral <<'SQL'
SELECT sucursal, sku, balance, min_stock, max_stock, bajo_minimo FROM dbo.v_stock WHERE sku IN ('ABR-001','LAC-002') ORDER BY sku, sucursal;
SELECT sucursal, COUNT(*) AS productos, SUM(bajo_minimo) AS bajo_minimo, SUM(CASE WHEN balance IS NULL THEN 1 ELSE 0 END) AS sin_fragmento
FROM dbo.v_stock GROUP BY sucursal;
SQL
}

P06() {
  titulo "P-06 · Operaciones concurrentes sobre existencias limitadas (LAC-002)"
  nota "Estado inicial en Sucursal A: 1 unidad de LAC-002"
  corre sucursala SucursalA <<'SQL'
SELECT sku, balance, vendido, diferencia FROM dbo.v_auditoria_stock WHERE sku = 'LAC-002';
SQL
  nota "Caso 1 · procedimiento INGENUO (lee, espera 3 s, escribe): dos cajas venden 1 unidad al mismo tiempo"
  corre sucursala SucursalA > /tmp/p06_1.txt <<'SQL' &
EXEC dbo.sp_venta_ingenua 'cajero1.a', 'LAC-002', 1, 3000;
SQL
  sleep 0.5
  corre sucursala SucursalA > /tmp/p06_2.txt <<'SQL' &
EXEC dbo.sp_venta_ingenua 'cajero2.a', 'LAC-002', 1, 3000;
SQL
  wait; cat /tmp/p06_1.txt /tmp/p06_2.txt
  nota "Resultado: ambas ventas pasaron, se vendieron 2 unidades de 1 (actualización perdida)"
  corre sucursala SucursalA <<'SQL'
SELECT sku, balance, entradas, vendido, esperado, diferencia FROM dbo.v_auditoria_stock WHERE sku = 'LAC-002';
SQL
  nota "Se corrige con un reabasto de 1 unidad para repetir el escenario con el procedimiento correcto"
  corre sucursala SucursalA <<'SQL'
EXEC dbo.sp_reabastecer 'LAC-002', 1;
SELECT sku, balance FROM dbo.v_auditoria_stock WHERE sku = 'LAC-002';
SQL
  nota "Caso 2 · sp_registrar_venta (UPDATE condicionado con UPDLOCK): la primera mantiene la transacción 3 s"
  corre sucursala SucursalA > /tmp/p06_3.txt <<'SQL' &
EXEC dbo.sp_registrar_venta @username = 'cajero1.a', @items = N'[{"sku":"LAC-002","amount":1}]', @demora_ms = 3000;
SQL
  sleep 0.5
  corre sucursala SucursalA > /tmp/p06_4.txt <<'SQL' &
DECLARE @t0 DATETIME2 = SYSDATETIME();
BEGIN TRY
  EXEC dbo.sp_registrar_venta @username = 'cajero2.a', @items = N'[{"sku":"LAC-002","amount":1}]';
END TRY
BEGIN CATCH
  SELECT ERROR_NUMBER() AS error, ERROR_MESSAGE() AS mensaje, DATEDIFF(MILLISECOND, @t0, SYSDATETIME()) AS ms_esperando;
END CATCH
SQL
  wait; cat /tmp/p06_3.txt /tmp/p06_4.txt
  nota "Resultado: una venta, existencia 0; la segunda esperó el bloqueo y se rechazó"
  corre sucursala SucursalA <<'SQL'
SELECT sku, balance, entradas, vendido, esperado, diferencia FROM dbo.v_auditoria_stock WHERE sku = 'LAC-002';
SQL
  rm -f /tmp/p06_*.txt
}

P07() {
  titulo "P-07 · Interrumpir la comunicación entre nodos (Sucursal B aislada)"
  nota "Se desconecta el contenedor sucursalb de la red bdd-red (equivale a desconectar el cable/Wi-Fi del equipo de B)"
  echo "\$ podman network disconnect $RED sucursalb"; podman network disconnect "$RED" sucursalb && echo "desconectado $(date +%T)"
  nota "1) Central modifica el catálogo durante la partición"
  corre central CadenaCentral <<'SQL'
UPDATE dbo.product SET price = 30.00 WHERE sku = 'LAC-001';
SELECT sku, price FROM dbo.product WHERE sku = 'LAC-001';
SQL
  sleep 20
  nota "2) Sucursal A sí recibe el cambio; Sucursal B no"
  corre sucursala SucursalA <<'SQL'
SELECT sku, price FROM dbo.product WHERE sku = 'LAC-001';
SQL
  corre sucursalb SucursalB <<'SQL'
SELECT sku, price FROM dbo.product WHERE sku = 'LAC-001';
SQL
  nota "3) Comandos pendientes de entregar a cada suscriptor (en el distribuidor)"
  corre distribuidor distribution <<'SQL'
EXEC sp_replmonitorsubscriptionpendingcmds @publisher = N'CENTRAL', @publisher_db = N'CadenaCentral', @publication = N'pub_catalogo',
     @subscriber = N'SUCURSALA', @subscriber_db = N'SucursalA', @subscription_type = 0;
EXEC sp_replmonitorsubscriptionpendingcmds @publisher = N'CENTRAL', @publisher_db = N'CadenaCentral', @publication = N'pub_catalogo',
     @subscriber = N'SUCURSALB', @subscriber_db = N'SucursalB', @subscription_type = 0;
SELECT TOP 3 a.subscriber_db, h.time, LEFT(h.comments, 160) AS comments
FROM dbo.MSdistribution_history h JOIN dbo.MSdistribution_agents a ON a.id = h.agent_id
WHERE a.subscriber_db = 'SucursalB' ORDER BY h.time DESC;
SQL
  nota "4) Sucursal B sigue vendiendo (operación local) — con el precio ANTERIOR de LAC-001"
  corre sucursalb SucursalB <<'SQL'
DECLARE @id UNIQUEIDENTIFIER;
EXEC dbo.sp_registrar_venta @username = 'cajero2.b', @items = N'[{"sku":"LAC-001","amount":4}]', @sale_id = @id OUTPUT;
SELECT p.sku, d.amount, d.price AS precio_cobrado FROM dbo.sale_detail d JOIN dbo.product p ON p.product_id = d.product_id WHERE d.sale_id = @id;
SQL
  nota "5) Consultas de Central que dependen de B fallan"
  corre central CadenaCentral <<'SQL'
SELECT sucursal, SUM(ventas) AS ventas FROM dbo.v_reporte_ventas GROUP BY sucursal;
SQL
  nota "6) …pero si la consulta solo necesita a A, el CHECK del fragmento evita contactar a B"
  corre central CadenaCentral <<'SQL'
SELECT COUNT(*) AS ventas_A FROM dbo.v_sale WHERE store_id = '00000000-0000-0000-0000-00000000000A';
SQL
  nota "7) Consolidación: A se actualiza, B queda registrado como error; el reporte local sigue disponible (atrasado)"
  corre central CadenaCentral <<'SQL'
EXEC dbo.sp_consolidar_ventas;
SELECT COALESCE(sucursal, 'TOTAL') AS sucursal, SUM(ventas) AS ventas, SUM(importe) AS importe FROM dbo.v_reporte_ventas_local GROUP BY ROLLUP(sucursal);
SQL
  nota "8) Sucursal A sigue operando con normalidad"
  corre sucursala SucursalA <<'SQL'
EXEC dbo.sp_registrar_venta @username = 'cajero2.a', @items = N'[{"sku":"LAC-001","amount":1}]';
SQL
}

P08() {
  titulo "P-08 · Restablecer la comunicación"
  echo "\$ podman network connect $RED sucursalb"; podman network connect "$RED" sucursalb && echo "reconectado $(date +%T)"
  nota "Esperando a que el agente de distribución reintente (reintento cada 60 s)…"
  local i
  for i in $(seq 1 30); do
    sleep 10
    p=$(infra/sql.sh sucursalb -q "SET NOCOUNT ON; SELECT price FROM SucursalB.dbo.product WHERE sku='LAC-001'" | tail -1 | tr -d ' ')
    [[ $p == 30.00 ]] && { echo "sincronizado tras ~$((i*10)) s"; break; }
  done
  nota "1) El cambio de precio pendiente llegó a B sin intervención manual"
  corre sucursalb SucursalB <<'SQL'
SELECT sku, price FROM dbo.product WHERE sku = 'LAC-001';
SQL
  corre distribuidor distribution <<'SQL'
EXEC sp_replmonitorsubscriptionpendingcmds @publisher = N'CENTRAL', @publisher_db = N'CadenaCentral', @publication = N'pub_catalogo',
     @subscriber = N'SUCURSALB', @subscriber_db = N'SucursalB', @subscription_type = 0;
SELECT TOP 5 h.time, LEFT(h.comments, 160) AS comments
FROM dbo.MSdistribution_history h JOIN dbo.MSdistribution_agents a ON a.id = h.agent_id
WHERE a.subscriber_db = 'SucursalB' ORDER BY h.time DESC;
SQL
  nota "2) Consultas en vivo vuelven a funcionar; la consolidación recupera la venta hecha durante la partición"
  corre central CadenaCentral <<'SQL'
SELECT COALESCE(sucursal, 'TOTAL') AS sucursal, SUM(ventas) AS ventas, SUM(importe) AS importe FROM dbo.v_reporte_ventas GROUP BY ROLLUP(sucursal);
EXEC dbo.sp_consolidar_ventas;
SELECT COALESCE(sucursal, 'TOTAL') AS sucursal, SUM(ventas) AS ventas, SUM(importe) AS importe FROM dbo.v_reporte_ventas_local GROUP BY ROLLUP(sucursal);
SELECT TOP 6 cuando, sucursal, resultado FROM dbo.rep_bitacora ORDER BY id DESC;
SQL
  nota "3) Verificación de integridad: catálogo igual en los tres nodos (suma de verificación)"
  for n in "central CadenaCentral" "sucursala SucursalA" "sucursalb SucursalB"; do
    corre $n <<'SQL'
SELECT COUNT(*) AS productos, CHECKSUM_AGG(CHECKSUM(product_id, sku, name, supplier_id, price)) AS checksum_product,
       (SELECT CHECKSUM_AGG(CHECKSUM(*)) FROM dbo.customer_general) AS checksum_customer
FROM dbo.product;
SQL
  done
  nota "4) Validación oficial de replicación (filas y suma de verificación por artículo)"
  corre central CadenaCentral <<'SQL'
EXEC sp_publication_validation @publication = N'pub_catalogo', @rowcount_only = 2;
SQL
  sleep 20
  corre distribuidor distribution <<'SQL'
SELECT TOP 10 a.subscriber_db, LEFT(h.comments, 150) AS comments
FROM dbo.MSdistribution_history h JOIN dbo.MSdistribution_agents a ON a.id = h.agent_id
WHERE h.comments LIKE '%validat%' ORDER BY h.time DESC;
SQL
  nota "5) Auditoría de inventario en ambas sucursales (diferencias distintas de 0)"
  for n in "sucursala SucursalA" "sucursalb SucursalB"; do
    corre $n <<'SQL'
SELECT sku, balance, esperado, diferencia FROM dbo.v_auditoria_stock WHERE diferencia <> 0;
SQL
  done
}

P09() {
  titulo "P-09 · Venta con producto inexistente o existencias insuficientes"
  nota "Producto inexistente"
  corre sucursala SucursalA <<'SQL'
EXEC dbo.sp_registrar_venta @username = 'cajero1.a', @items = N'[{"sku":"ABR-001","amount":1},{"sku":"XXX-999","amount":1}]';
SQL
  nota "Existencias insuficientes en UNA partida: la venta completa se revierte (atomicidad)"
  corre sucursala SucursalA <<'SQL'
SELECT (SELECT COUNT(*) FROM dbo.sale) AS ventas_antes, (SELECT balance FROM dbo.stock s JOIN dbo.product p ON p.product_id = s.product_id WHERE p.sku = 'ABR-001') AS abr001_antes;
BEGIN TRY
  EXEC dbo.sp_registrar_venta @username = 'cajero1.a', @items = N'[{"sku":"ABR-001","amount":1},{"sku":"BEB-001","amount":9999}]';
END TRY BEGIN CATCH SELECT ERROR_NUMBER() AS error, ERROR_MESSAGE() AS mensaje; END CATCH
SELECT (SELECT COUNT(*) FROM dbo.sale) AS ventas_despues, (SELECT balance FROM dbo.stock s JOIN dbo.product p ON p.product_id = s.product_id WHERE p.sku = 'ABR-001') AS abr001_despues;
SQL
  nota "Cantidad inválida, usuario o cliente inexistente"
  corre sucursala SucursalA <<'SQL'
BEGIN TRY EXEC dbo.sp_registrar_venta 'cajero1.a', N'[{"sku":"ABR-001","amount":-2}]'; END TRY BEGIN CATCH SELECT ERROR_MESSAGE() AS cantidad_negativa; END CATCH
BEGIN TRY EXEC dbo.sp_registrar_venta 'nadie', N'[{"sku":"ABR-001","amount":1}]'; END TRY BEGIN CATCH SELECT ERROR_MESSAGE() AS usuario; END CATCH
BEGIN TRY EXEC dbo.sp_registrar_venta 'cajero1.a', N'[{"sku":"ABR-001","amount":1}]', 'XAXX010101000'; END TRY BEGIN CATCH SELECT ERROR_MESSAGE() AS cliente; END CATCH
SQL
  nota "Restricciones de la base aunque se salte el procedimiento"
  corre sucursala SucursalA <<'SQL'
-- FK: producto inexistente en el detalle
INSERT dbo.sale_detail (sale_id, product_id, amount, price)
SELECT TOP 1 sale_id, NEWID(), 1, 10 FROM dbo.sale;
SQL
  corre sucursala SucursalA <<'SQL'
-- CHECK: existencia negativa
UPDATE dbo.stock SET balance = -5 WHERE product_id = (SELECT product_id FROM dbo.product WHERE sku = 'ABR-001');
SQL
  corre sucursala SucursalA <<'SQL'
-- Devolver más de lo vendido
DECLARE @v UNIQUEIDENTIFIER = (SELECT TOP 1 d.sale_id FROM dbo.sale_detail d JOIN dbo.product p ON p.product_id = d.product_id WHERE p.sku = 'ABR-001' AND d.amount = 2);
BEGIN TRY EXEC dbo.sp_registrar_devolucion 'cajero1.a', @v, 'ABR-001', 5; END TRY BEGIN CATCH IF XACT_STATE() <> 0 ROLLBACK; SELECT ERROR_MESSAGE() AS devolucion_excesiva; END CATCH
EXEC dbo.sp_registrar_devolucion 'cajero1.a', @v, 'ABR-001', 1;   -- válida
SELECT sku, balance, devuelto, diferencia FROM dbo.v_auditoria_stock WHERE sku = 'ABR-001';
SQL
}

pruebas=("$@"); [[ ${#pruebas[@]} -eq 0 ]] && pruebas=(P-01 P-02 P-03 P-04 P-05 P-06 P-07 P-08 P-09)
for p in "${pruebas[@]}"; do
  echo "Ejecutando $p…"
  "${p/-/}" > "$EV/$p.txt" 2>&1
done
echo "Evidencias en $EV/"
