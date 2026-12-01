/* NODOS 2 y 3 · SUCURSAL — datos de prueba locales
   Ejecutar DESPUÉS de que la suscripción haya copiado el catálogo. */
\set ON_ERROR_STOP on
DO $$ BEGIN
    IF (SELECT count(*) FROM product) = 0 THEN
        RAISE EXCEPTION 'El catálogo aún no llega por replicación; espera a que termine la sincronización inicial';
    END IF;
END $$;

-- Usuarios de la sucursal
SELECT 3 * count(*) AS usuarios_creados FROM (
SELECT crear_usuario('cajero1.' || lower(code), 'Caja#2026'),
       crear_usuario('cajero2.' || lower(code), 'Caja#2026'),
       crear_usuario('gerente.' || lower(code), 'Gerencia#2026')
FROM local_node) x;

-- Existencias iniciales como reabasto (distintas por sucursal).
-- LAC-002 entra con 1 sola unidad: producto de existencia limitada para P-06.
SELECT count(reabastecer(sku, CASE WHEN sku = 'LAC-002' THEN 1
                                   ELSE 40 + abs(hashtext(sku || code)) % 41 END)) AS productos_reabastecidos
FROM product CROSS JOIN local_node;

-- 30 ventas generadas con la misma función que usa la operación real
DO $$
DECLARE i int; v_items jsonb; v_rfc text; v_user text; v_sale uuid; v_code text;
BEGIN
    SELECT lower(code) INTO v_code FROM local_node;
    PERFORM setseed(CASE v_code WHEN 'a' THEN 0.11 ELSE 0.22 END);   -- datos reproducibles
    FOR i IN 1..30 LOOP
        SELECT jsonb_agg(jsonb_build_object('sku', sku, 'amount', 1 + floor(random() * 3)))
        INTO v_items
        FROM (SELECT sku FROM product WHERE sku <> 'LAC-002' ORDER BY random()
              LIMIT 1 + floor(random() * 4)::int) x;
        v_rfc := CASE WHEN i % 3 = 0 THEN NULL
                      ELSE (SELECT rfc FROM customer_general WHERE rfc IS NOT NULL ORDER BY random() LIMIT 1) END;
        v_user := CASE WHEN i % 2 = 0 THEN 'cajero1.' ELSE 'cajero2.' END || v_code;
        SELECT venta INTO v_sale FROM registrar_venta(v_user, v_items, v_rfc);
        -- repartir las ventas de prueba en los últimos 30 días
        UPDATE sale SET sale_when = now() - random() * interval '30 days' WHERE sale_id = v_sale;
    END LOOP;
END $$;

SELECT 'user_account' AS tabla, count(*) AS filas FROM user_account UNION ALL
SELECT 'stock', count(*) FROM stock UNION ALL
SELECT 'resupply', count(*) FROM resupply UNION ALL
SELECT 'sale', count(*) FROM sale UNION ALL
SELECT 'sale_detail', count(*) FROM sale_detail;
