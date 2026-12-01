/* =====================================================================
   NODO 1 · CENTRAL (Instancia 1: Publisher) — base cadena_central
   Ejecutar conectado a la base postgres:
       psql -U postgres -d postgres -f sql/central/01_esquema.sql
   ===================================================================== */
\set ON_ERROR_STOP on
CREATE DATABASE cadena_central;
\connect cadena_central

\ir ../comun/01_catalogo.sql

/* El catálogo replicado NO se borra físicamente: en las sucursales hay ventas
   que lo referencian y la replicación aplica los cambios sin revisar las FK
   locales del suscriptor. Un producto se da de baja con active = false. */
CREATE FUNCTION impedir_borrado() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    RAISE EXCEPTION 'No se borran filas de %: el catálogo está replicado; use baja lógica (active = false)', TG_TABLE_NAME;
END $$;
CREATE TRIGGER no_borrar BEFORE DELETE ON supplier         FOR EACH ROW EXECUTE FUNCTION impedir_borrado();
CREATE TRIGGER no_borrar BEFORE DELETE ON store            FOR EACH ROW EXECUTE FUNCTION impedir_borrado();
CREATE TRIGGER no_borrar BEFORE DELETE ON product          FOR EACH ROW EXECUTE FUNCTION impedir_borrado();
CREATE TRIGGER no_borrar BEFORE DELETE ON customer_general FOR EACH ROW EXECUTE FUNCTION impedir_borrado();

-- Fragmento vertical "contacto" de customer (solo en Central)
CREATE TABLE customer_contact (
    customer_id  uuid PRIMARY KEY REFERENCES customer_general(customer_id) ON DELETE CASCADE,
    phone_number text,
    email        text
);

-- Reconstrucción: customer = customer_general ⟕ customer_contact (customer_id)
CREATE VIEW customer AS
SELECT g.customer_id, g.first_name, g.last_name, c.phone_number, c.email, g.rfc
FROM customer_general g
LEFT JOIN customer_contact c USING (customer_id);

/* Fragmentación MIXTA de stock(store_id, product_id, balance, min_stock, max_stock):
     sucursal X : π[store_id, product_id, balance] (σ store_id = X)
     Central    : π[store_id, product_id, min_stock, max_stock]
   Reconstrucción: (stock_A ∪ stock_B) ⋈ stock_plan  por (store_id, product_id) */
CREATE TABLE stock_plan (
    store_id   uuid NOT NULL REFERENCES store(store_id),
    product_id uuid NOT NULL REFERENCES product(product_id),
    min_stock  numeric(10,2) NOT NULL CHECK (min_stock >= 0),
    max_stock  numeric(10,2) NOT NULL,
    PRIMARY KEY (store_id, product_id),
    CHECK (max_stock > min_stock)
);

/* Tablas de reporte: copias de las ventas recibidas de las sucursales
   (las llena consolidar_ventas(); sirven aunque una sucursal esté caída). */
CREATE TABLE rep_sale (
    sale_id       uuid PRIMARY KEY,
    store_id      uuid NOT NULL REFERENCES store(store_id),
    customer_id   uuid,
    user_id       uuid NOT NULL,
    sale_when     timestamptz NOT NULL,
    received_when timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE rep_sale_detail (
    sale_detail_id uuid PRIMARY KEY,
    sale_id        uuid NOT NULL REFERENCES rep_sale(sale_id),
    product_id     uuid NOT NULL REFERENCES product(product_id),
    amount         numeric(10,2) NOT NULL,
    price          numeric(12,2) NOT NULL
);
CREATE TABLE rep_bitacora (
    id        bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    cuando    timestamptz NOT NULL DEFAULT now(),
    sucursal  char(1) NOT NULL,
    resultado text NOT NULL
);
