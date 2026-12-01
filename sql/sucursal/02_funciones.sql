/* NODOS 2 y 3 · SUCURSAL — operaciones transaccionales LOCALES
   Uso:  psql -U postgres -d sucursal_a -f sql/sucursal/02_funciones.sql
   Ninguna depende de Central ni de la otra sucursal: siguen funcionando
   durante una interrupción de comunicación.
   Códigos de error propios (SQLSTATE):
     VT001 usuario · VT002 cliente · VT003 formato · VT004 cantidad
     VT005 producto inexistente/inactivo · VT006 existencias insuficientes
     VT007 devolución inválida */
\set ON_ERROR_STOP on

/* Registra una venta completa como UNA transacción: encabezado, partidas
   y descuento de existencias. Si cualquier paso falla no queda nada.
   p_items: '[{"sku":"ABR-001","amount":2}, ...]'
   p_demora_ms: solo para pruebas de concurrencia (mantiene los bloqueos). */
CREATE OR REPLACE FUNCTION registrar_venta(
    p_username  text,
    p_items     jsonb,
    p_rfc       text DEFAULT NULL,
    p_demora_ms int  DEFAULT 0)
RETURNS TABLE (venta uuid, total numeric)
LANGUAGE plpgsql AS $$
DECLARE
    v_store uuid; v_user uuid; v_customer uuid; v_sale uuid;
    v_n int; v_upd int; v_faltan text;
BEGIN
    SELECT n.store_id INTO v_store FROM local_node n;
    SELECT u.user_id INTO v_user FROM user_account u WHERE u.username = p_username;
    IF v_user IS NULL THEN
        RAISE EXCEPTION 'Usuario inexistente en esta sucursal: %', p_username USING ERRCODE = 'VT001';
    END IF;
    IF p_rfc IS NOT NULL THEN
        SELECT c.customer_id INTO v_customer FROM customer_general c WHERE c.rfc = p_rfc;
        IF v_customer IS NULL THEN
            RAISE EXCEPTION 'Cliente inexistente (RFC % no registrado)', p_rfc USING ERRCODE = 'VT002';
        END IF;
    END IF;
    IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION 'La venta debe traer una lista de artículos' USING ERRCODE = 'VT003';
    END IF;

    -- Partidas agrupadas por SKU, con producto y precio vigente
    IF to_regclass('pg_temp.partidas') IS NOT NULL THEN DROP TABLE pg_temp.partidas; END IF;
    CREATE TEMP TABLE partidas ON COMMIT DROP AS
    SELECT i.sku, sum(i.amount)::numeric(10,2) AS amount, p.product_id, p.price, p.active
    FROM jsonb_to_recordset(p_items) AS i(sku text, amount numeric)
    LEFT JOIN product p ON p.sku = i.sku
    GROUP BY i.sku, p.product_id, p.price, p.active;
    GET DIAGNOSTICS v_n = ROW_COUNT;

    IF EXISTS (SELECT 1 FROM partidas WHERE amount IS NULL OR amount <= 0) THEN
        RAISE EXCEPTION 'Cantidad inválida: debe ser mayor que cero' USING ERRCODE = 'VT004';
    END IF;
    SELECT string_agg(sku, ', ') INTO v_faltan FROM partidas WHERE product_id IS NULL OR NOT active;
    IF v_faltan IS NOT NULL THEN
        RAISE EXCEPTION 'Producto inexistente o dado de baja: %', v_faltan USING ERRCODE = 'VT005';
    END IF;

    INSERT INTO sale (customer_id, store_id, user_id)
    VALUES (v_customer, v_store, v_user) RETURNING sale_id INTO v_sale;

    /* Bloqueo de las filas de existencias en orden fijo (evita interbloqueos
       entre dos ventas con los mismos productos en distinto orden) */
    PERFORM 1 FROM stock s JOIN partidas p USING (product_id)
    WHERE s.store_id = v_store ORDER BY s.product_id FOR UPDATE OF s;

    /* Descuento condicionado: solo se actualiza si alcanza la existencia.
       Con la fila ya bloqueada, dos ventas simultáneas no pueden vender
       la misma unidad: la segunda espera y vuelve a evaluar la condición. */
    WITH upd AS (
        UPDATE stock s SET balance = s.balance - p.amount
        FROM partidas p
        WHERE s.store_id = v_store AND s.product_id = p.product_id AND s.balance >= p.amount
        RETURNING 1)
    SELECT count(*) INTO v_upd FROM upd;
    IF v_upd <> v_n THEN
        RAISE EXCEPTION 'Existencias insuficientes: la venta se canceló completa' USING ERRCODE = 'VT006';
    END IF;

    INSERT INTO sale_detail (sale_id, product_id, amount, price)
    SELECT v_sale, p.product_id, p.amount, p.price FROM partidas p;

    IF p_demora_ms > 0 THEN PERFORM pg_sleep(p_demora_ms / 1000.0); END IF;

    RETURN QUERY SELECT v_sale, sum(p.amount * p.price) FROM partidas p;
END $$;

/* Versión INCORRECTA a propósito (prueba P-06): lee la existencia sin
   bloquearla, espera ("tiempo de captura") y escribe el valor calculado.
   Dos sesiones simultáneas venden la misma unidad: actualización perdida. */
CREATE OR REPLACE FUNCTION venta_ingenua(p_username text, p_sku text, p_amount numeric, p_demora_ms int DEFAULT 3000)
RETURNS TABLE (venta uuid, saldo_leido numeric, saldo_escrito numeric)
LANGUAGE plpgsql AS $$
DECLARE v_store uuid; v_user uuid; v_prod uuid; v_price numeric; v_saldo numeric; v_sale uuid;
BEGIN
    SELECT n.store_id INTO v_store FROM local_node n;
    SELECT u.user_id INTO v_user FROM user_account u WHERE u.username = p_username;
    SELECT p.product_id, p.price INTO v_prod, v_price FROM product p WHERE p.sku = p_sku;
    SELECT s.balance INTO v_saldo FROM stock s WHERE s.store_id = v_store AND s.product_id = v_prod;  -- sin FOR UPDATE
    IF v_saldo < p_amount THEN RAISE EXCEPTION 'Existencias insuficientes' USING ERRCODE = 'VT006'; END IF;
    PERFORM pg_sleep(p_demora_ms / 1000.0);
    INSERT INTO sale (store_id, user_id) VALUES (v_store, v_user) RETURNING sale_id INTO v_sale;
    INSERT INTO sale_detail (sale_id, product_id, amount, price) VALUES (v_sale, v_prod, p_amount, v_price);
    UPDATE stock s SET balance = v_saldo - p_amount WHERE s.store_id = v_store AND s.product_id = v_prod;
    RETURN QUERY SELECT v_sale, v_saldo, v_saldo - p_amount;
END $$;

/* Devolución: regresa existencias; no permite devolver más de lo vendido. */
CREATE OR REPLACE FUNCTION registrar_devolucion(p_username text, p_sale uuid, p_sku text, p_amount numeric)
RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE v_user uuid; v_det uuid; v_vendido numeric; v_prod uuid; v_store uuid; v_devuelto numeric; v_ret uuid;
BEGIN
    SELECT u.user_id INTO v_user FROM user_account u WHERE u.username = p_username;
    IF v_user IS NULL THEN RAISE EXCEPTION 'Usuario inexistente en esta sucursal' USING ERRCODE = 'VT001'; END IF;
    SELECT d.sale_detail_id, d.amount, d.product_id, s.store_id INTO v_det, v_vendido, v_prod, v_store
    FROM sale_detail d JOIN sale s USING (sale_id) JOIN product p USING (product_id)
    WHERE d.sale_id = p_sale AND p.sku = p_sku
    FOR UPDATE OF d;                                   -- serializa devoluciones de la misma partida
    IF v_det IS NULL THEN RAISE EXCEPTION 'Ese producto no está en la venta indicada' USING ERRCODE = 'VT007'; END IF;
    SELECT coalesce(sum(r.amount), 0) INTO v_devuelto FROM return_detail r WHERE r.sale_detail_id = v_det;
    IF p_amount <= 0 OR p_amount > v_vendido - v_devuelto THEN
        RAISE EXCEPTION 'No se puede devolver % (vendido %, ya devuelto %)', p_amount, v_vendido, v_devuelto USING ERRCODE = 'VT007';
    END IF;
    INSERT INTO "return" (sale_id, user_id) VALUES (p_sale, v_user) RETURNING return_id INTO v_ret;
    INSERT INTO return_detail (return_id, sale_detail_id, amount) VALUES (v_ret, v_det, p_amount);
    UPDATE stock SET balance = balance + p_amount WHERE store_id = v_store AND product_id = v_prod;
    RETURN v_ret;
END $$;

/* Reabasto: entrada de mercancía del proveedor del producto. */
CREATE OR REPLACE FUNCTION reabastecer(p_sku text, p_amount numeric)
RETURNS void LANGUAGE plpgsql AS $$
DECLARE v_store uuid; v_prod uuid; v_sup uuid;
BEGIN
    SELECT n.store_id INTO v_store FROM local_node n;
    SELECT p.product_id, p.supplier_id INTO v_prod, v_sup FROM product p WHERE p.sku = p_sku;
    IF v_prod IS NULL THEN RAISE EXCEPTION 'Producto inexistente: %', p_sku USING ERRCODE = 'VT005'; END IF;
    INSERT INTO resupply (store_id, product_id, supplier_id, amount) VALUES (v_store, v_prod, v_sup, p_amount);
    INSERT INTO stock (store_id, product_id, balance) VALUES (v_store, v_prod, p_amount)
    ON CONFLICT (store_id, product_id) DO UPDATE SET balance = stock.balance + EXCLUDED.balance;
END $$;

-- Usuarios: contraseña con bcrypt (pgcrypto)
CREATE OR REPLACE FUNCTION crear_usuario(p_username text, p_password text)
RETURNS uuid LANGUAGE sql AS $$
    INSERT INTO user_account (store_id, username, password_hash)
    SELECT store_id, p_username, crypt(p_password, gen_salt('bf')) FROM local_node
    RETURNING user_id;
$$;
CREATE OR REPLACE FUNCTION validar_usuario(p_username text, p_password text)
RETURNS boolean LANGUAGE sql AS $$
    SELECT coalesce((SELECT password_hash = crypt(p_password, password_hash)
                     FROM user_account WHERE username = p_username), false);
$$;

-- Consulta local: ventas con total
CREATE OR REPLACE VIEW v_venta_total AS
SELECT s.sale_id, s.store_id, s.sale_when, u.username,
       coalesce(c.first_name || ' ' || c.last_name, 'Público en general') AS cliente,
       sum(d.amount * d.price) AS total, count(*) AS partidas
FROM sale s
JOIN user_account u USING (user_id)
JOIN sale_detail d USING (sale_id)
LEFT JOIN customer_general c USING (customer_id)
GROUP BY s.sale_id, s.store_id, s.sale_when, u.username, c.first_name, c.last_name;

/* Auditoría de inventario: existencia = entradas - vendido + devuelto.
   diferencia <> 0 delata una inconsistencia (p. ej. actualización perdida). */
CREATE OR REPLACE VIEW v_auditoria_stock AS
SELECT p.sku, s.balance,
       coalesce(r.entradas, 0) AS entradas, coalesce(v.vendido, 0) AS vendido, coalesce(dv.devuelto, 0) AS devuelto,
       coalesce(r.entradas, 0) - coalesce(v.vendido, 0) + coalesce(dv.devuelto, 0) AS esperado,
       s.balance - (coalesce(r.entradas, 0) - coalesce(v.vendido, 0) + coalesce(dv.devuelto, 0)) AS diferencia
FROM stock s
JOIN product p USING (product_id)
LEFT JOIN LATERAL (SELECT sum(amount) AS entradas FROM resupply x WHERE x.product_id = s.product_id) r ON true
LEFT JOIN LATERAL (SELECT sum(amount) AS vendido FROM sale_detail x WHERE x.product_id = s.product_id) v ON true
LEFT JOIN LATERAL (SELECT sum(rd.amount) AS devuelto FROM return_detail rd
                   JOIN sale_detail sd USING (sale_detail_id) WHERE sd.product_id = s.product_id) dv ON true;

/* Rol de solo lectura con el que Central consulta esta sucursal (postgres_fdw) */
DO $$ BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'central_lector') THEN
        CREATE ROLE central_lector LOGIN;
    END IF;
END $$;
GRANT USAGE ON SCHEMA public TO central_lector;
GRANT SELECT ON ALL TABLES IN SCHEMA public TO central_lector;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT ON TABLES TO central_lector;
\if :{?FDW_PASS}
ALTER ROLE central_lector PASSWORD :'FDW_PASS';
\endif
