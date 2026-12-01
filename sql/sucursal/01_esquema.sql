/* =====================================================================
   NODOS 2 y 3 · SUCURSAL (Suscriptor) — base sucursal_a / sucursal_b
   Uso (conectado a la base postgres):
       psql -U postgres -d postgres -v SUC=a -f sql/sucursal/01_esquema.sql
   Crea:
     - catálogo replicado (lo llena la suscripción; solo lectura local)
     - fragmentos horizontales locales: stock, user_account, sale,
       sale_detail, return, return_detail, resupply
   ===================================================================== */
\set ON_ERROR_STOP on
\set DB sucursal_ :SUC
SELECT upper(:'SUC') AS code, ('00000000-0000-0000-0000-00000000000' || lower(:'SUC'))::uuid AS store_id \gset
CREATE DATABASE :"DB";
\connect :DB
CREATE EXTENSION pgcrypto;          -- hash de contraseñas

\ir ../comun/01_catalogo.sql

/* El catálogo solo se modifica en Central. Los triggers normales NO se
   disparan cuando escribe el proceso de replicación lógica (corre con
   session_replication_role = replica), así que bloquean solo cambios locales. */
CREATE FUNCTION catalogo_solo_lectura() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    RAISE EXCEPTION 'La tabla % es de solo lectura en la sucursal; se modifica en Central', TG_TABLE_NAME
          USING ERRCODE = 'insufficient_privilege';
END $$;
CREATE TRIGGER solo_lectura BEFORE INSERT OR UPDATE OR DELETE ON supplier         FOR EACH ROW EXECUTE FUNCTION catalogo_solo_lectura();
CREATE TRIGGER solo_lectura BEFORE INSERT OR UPDATE OR DELETE ON store            FOR EACH ROW EXECUTE FUNCTION catalogo_solo_lectura();
CREATE TRIGGER solo_lectura BEFORE INSERT OR UPDATE OR DELETE ON product          FOR EACH ROW EXECUTE FUNCTION catalogo_solo_lectura();
CREATE TRIGGER solo_lectura BEFORE INSERT OR UPDATE OR DELETE ON customer_general FOR EACH ROW EXECUTE FUNCTION catalogo_solo_lectura();

-- Identidad del nodo (una sola fila): la usan las funciones de operación
CREATE TABLE local_node (
    id       boolean PRIMARY KEY DEFAULT true CHECK (id),
    store_id uuid NOT NULL,
    code     char(1) NOT NULL
);
INSERT INTO local_node (store_id, code) VALUES (:'store_id', :'code');

/* ---------- Fragmentos horizontales ----------
   Predicado de la sucursal:  store_id = :'store_id'
   Se declara como CHECK en cada tabla: ninguna fila de otra sucursal puede
   entrar, y Central lo usa para podar particiones remotas. */

-- Fragmento de la fragmentación MIXTA de stock: σ(store_id = X) y π(store_id, product_id, balance)
CREATE TABLE stock (
    store_id   uuid NOT NULL CHECK (store_id = :'store_id'),
    product_id uuid NOT NULL REFERENCES product(product_id),
    balance    numeric(10,2) NOT NULL CHECK (balance >= 0),
    PRIMARY KEY (store_id, product_id)
);

CREATE TABLE user_account (
    user_id       uuid PRIMARY KEY DEFAULT uuidv7(),
    store_id      uuid NOT NULL CHECK (store_id = :'store_id'),
    username      text NOT NULL UNIQUE,
    password_hash text NOT NULL          -- crypt() con bcrypt; nunca texto plano
);

CREATE TABLE sale (
    sale_id     uuid PRIMARY KEY DEFAULT uuidv7(),
    customer_id uuid REFERENCES customer_general(customer_id),
    store_id    uuid NOT NULL CHECK (store_id = :'store_id'),
    user_id     uuid NOT NULL REFERENCES user_account(user_id),
    sale_when   timestamptz NOT NULL DEFAULT now()
);

-- Fragmentación horizontal DERIVADA: sale_detail ⋉ sale (cada partida vive con su venta)
CREATE TABLE sale_detail (
    sale_detail_id uuid PRIMARY KEY DEFAULT uuidv7(),
    sale_id        uuid NOT NULL REFERENCES sale(sale_id),
    product_id     uuid NOT NULL REFERENCES product(product_id),
    amount         numeric(10,2) NOT NULL CHECK (amount > 0),
    price          numeric(12,2) NOT NULL CHECK (price >= 0),   -- precio vigente al vender
    UNIQUE (sale_id, product_id)
);

CREATE TABLE "return" (
    return_id   uuid PRIMARY KEY DEFAULT uuidv7(),
    sale_id     uuid NOT NULL REFERENCES sale(sale_id),
    user_id     uuid NOT NULL REFERENCES user_account(user_id),
    return_when timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE return_detail (
    return_detail_id uuid PRIMARY KEY DEFAULT uuidv7(),
    return_id        uuid NOT NULL REFERENCES "return"(return_id),
    sale_detail_id   uuid NOT NULL REFERENCES sale_detail(sale_detail_id),
    amount           numeric(10,2) NOT NULL CHECK (amount > 0)
);

CREATE TABLE resupply (
    resupply_id   uuid PRIMARY KEY DEFAULT uuidv7(),
    store_id      uuid NOT NULL CHECK (store_id = :'store_id'),
    product_id    uuid NOT NULL REFERENCES product(product_id),
    supplier_id   uuid NOT NULL REFERENCES supplier(supplier_id),
    resupply_when timestamptz NOT NULL DEFAULT now(),
    amount        numeric(10,2) NOT NULL CHECK (amount > 0)
);

CREATE INDEX ON sale_detail (product_id);
CREATE INDEX ON return_detail (sale_detail_id);
CREATE INDEX ON resupply (product_id);
