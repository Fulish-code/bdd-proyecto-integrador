/* NODO 1 · CENTRAL — acceso remoto a las sucursales y consultas distribuidas
   Uso: psql -U postgres -d cadena_central \
          -v A_HOST=sucursala -v A_PORT=5432 -v B_HOST=sucursalb -v B_PORT=5432 \
          -v FDW_PASS='…' -f sql/central/04_consultas_distribuidas.sql
   Mecanismo: postgres_fdw (tablas foráneas). NO es replicación: cada consulta
   se ejecuta en vivo en la sucursal y falla si no hay comunicación. */
\set ON_ERROR_STOP on
CREATE EXTENSION postgres_fdw;

CREATE SERVER suc_a FOREIGN DATA WRAPPER postgres_fdw
    OPTIONS (host :'A_HOST', port :'A_PORT', dbname 'sucursal_a', connect_timeout '5');
CREATE SERVER suc_b FOREIGN DATA WRAPPER postgres_fdw
    OPTIONS (host :'B_HOST', port :'B_PORT', dbname 'sucursal_b', connect_timeout '5');
CREATE USER MAPPING FOR CURRENT_USER SERVER suc_a OPTIONS (user 'central_lector', password :'FDW_PASS');
CREATE USER MAPPING FOR CURRENT_USER SERVER suc_b OPTIONS (user 'central_lector', password :'FDW_PASS');

-- Un esquema por sucursal con sus fragmentos como tablas foráneas
CREATE SCHEMA suc_a;
CREATE SCHEMA suc_b;
IMPORT FOREIGN SCHEMA public LIMIT TO (sale, sale_detail, stock, user_account, "return", return_detail, resupply)
    FROM SERVER suc_a INTO suc_a;
IMPORT FOREIGN SCHEMA public LIMIT TO (sale, sale_detail, stock, user_account, "return", return_detail, resupply)
    FROM SERVER suc_b INTO suc_b;

/* ---------- Relaciones globales (reconstrucción de fragmentos horizontales) ----------
   global.sale es una tabla PARTICIONADA cuyas particiones son las tablas
   foráneas de cada sucursal:   sale = sale_A ∪ sale_B
   La condición de cada partición es el predicado de fragmentación, así el
   planificador solo contacta la sucursal necesaria (poda de particiones). */
CREATE SCHEMA global;

CREATE TABLE global.sale (
    sale_id uuid NOT NULL, customer_id uuid, store_id uuid NOT NULL, user_id uuid NOT NULL, sale_when timestamptz NOT NULL
) PARTITION BY LIST (store_id);
CREATE FOREIGN TABLE global.sale_a PARTITION OF global.sale
    FOR VALUES IN ('00000000-0000-0000-0000-00000000000a') SERVER suc_a OPTIONS (schema_name 'public', table_name 'sale');
CREATE FOREIGN TABLE global.sale_b PARTITION OF global.sale
    FOR VALUES IN ('00000000-0000-0000-0000-00000000000b') SERVER suc_b OPTIONS (schema_name 'public', table_name 'sale');

CREATE TABLE global.stock (
    store_id uuid NOT NULL, product_id uuid NOT NULL, balance numeric(10,2) NOT NULL
) PARTITION BY LIST (store_id);
CREATE FOREIGN TABLE global.stock_a PARTITION OF global.stock
    FOR VALUES IN ('00000000-0000-0000-0000-00000000000a') SERVER suc_a OPTIONS (schema_name 'public', table_name 'stock');
CREATE FOREIGN TABLE global.stock_b PARTITION OF global.stock
    FOR VALUES IN ('00000000-0000-0000-0000-00000000000b') SERVER suc_b OPTIONS (schema_name 'public', table_name 'stock');

-- sale_detail no tiene store_id (fragmentación derivada): se reconstruye con UNION ALL
CREATE VIEW global.sale_detail AS
SELECT d.*, 'A'::char(1) AS sucursal FROM suc_a.sale_detail d
UNION ALL
SELECT d.*, 'B'::char(1) FROM suc_b.sale_detail d;

/* Reconstrucción de la fragmentación MIXTA de stock:
   (π balance de A ∪ π balance de B) ⋈ stock_plan  por (store_id, product_id) */
CREATE VIEW v_stock AS
SELECT st.code AS sucursal, p.sku, p.name AS producto, f.balance, pl.min_stock, pl.max_stock,
       f.balance < pl.min_stock AS bajo_minimo
FROM stock_plan pl
JOIN store st USING (store_id)
JOIN product p USING (product_id)
LEFT JOIN global.stock f USING (store_id, product_id);

-- Reporte consolidado EN VIVO (necesita ambas sucursales)
CREATE VIEW v_reporte_ventas AS
SELECT st.code AS sucursal, s.sale_when::date AS dia,
       count(DISTINCT s.sale_id) AS ventas, sum(d.amount) AS unidades, sum(d.amount * d.price) AS importe
FROM global.sale s
JOIN global.sale_detail d USING (sale_id)
JOIN store st USING (store_id)
GROUP BY st.code, s.sale_when::date;

/* Consolidación: copia a rep_sale / rep_sale_detail lo que aún no se ha
   recibido de cada sucursal. Cada sucursal va en su propio bloque con
   EXCEPTION (subtransacción): si una no responde se registra el error y la
   otra se consolida de todos modos. No requiere transacción distribuida:
   solo lee remoto y escribe local. */
CREATE FUNCTION consolidar_ventas()
RETURNS TABLE (sucursal char(1), resultado text)
LANGUAGE plpgsql AS $$
DECLARE s char(1); v int; d int; msg text;
BEGIN
    FOREACH s IN ARRAY ARRAY['A', 'B'] LOOP
        BEGIN
            EXECUTE format($q$
                INSERT INTO rep_sale (sale_id, store_id, customer_id, user_id, sale_when)
                SELECT sale_id, store_id, customer_id, user_id, sale_when FROM %I.sale
                ON CONFLICT (sale_id) DO NOTHING $q$, 'suc_' || lower(s));
            GET DIAGNOSTICS v = ROW_COUNT;
            EXECUTE format($q$
                INSERT INTO rep_sale_detail (sale_detail_id, sale_id, product_id, amount, price)
                SELECT sale_detail_id, sale_id, product_id, amount, price FROM %I.sale_detail
                ON CONFLICT (sale_detail_id) DO NOTHING $q$, 'suc_' || lower(s));
            GET DIAGNOSTICS d = ROW_COUNT;
            msg := format('OK: %s ventas y %s partidas nuevas', v, d);
        EXCEPTION WHEN OTHERS THEN
            msg := 'ERROR ' || SQLSTATE || ': ' || split_part(SQLERRM, E'\n', 1);
        END;
        INSERT INTO rep_bitacora (sucursal, resultado) VALUES (s, msg);
        sucursal := s; resultado := msg; RETURN NEXT;
    END LOOP;
END $$;

-- Reporte consolidado desde las copias locales (disponible sin conexión; puede estar atrasado)
CREATE VIEW v_reporte_ventas_local AS
SELECT st.code AS sucursal, s.sale_when::date AS dia,
       count(DISTINCT s.sale_id) AS ventas, sum(d.amount) AS unidades, sum(d.amount * d.price) AS importe
FROM rep_sale s
JOIN rep_sale_detail d USING (sale_id)
JOIN store st USING (store_id)
GROUP BY st.code, s.sale_when::date;
