/* =====================================================================
   CATÁLOGO COMPARTIDO — misma estructura en los cuatro nodos
   (central, distribuidor, sucursal A, sucursal B).
   La replicación lógica de PostgreSQL NO crea tablas: copia filas hacia
   tablas que ya existen con el mismo nombre y columnas compatibles.
   ===================================================================== */

-- Tipo compuesto "address" del diagrama base (columna store.address)
CREATE TYPE address AS (
    street       text,
    ext_number   text,
    neighborhood text,
    city         text,
    state        text,
    zip_code     text
);

CREATE TABLE supplier (
    supplier_id  uuid PRIMARY KEY DEFAULT uuidv7(),
    name         text NOT NULL UNIQUE,
    phone_number text,
    email        text CHECK (email IS NULL OR email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$')
);

CREATE TABLE store (
    store_id     uuid PRIMARY KEY,
    code         char(1) NOT NULL UNIQUE,      -- 'A', 'B': prefijo legible de la sucursal
    name         text NOT NULL,
    address      address NOT NULL,
    phone_number text,
    email        text
);

CREATE TABLE product (
    product_id   uuid PRIMARY KEY DEFAULT uuidv7(),
    sku          text NOT NULL UNIQUE,
    name         text NOT NULL,
    supplier_id  uuid NOT NULL REFERENCES supplier(supplier_id),
    price        numeric(12,2) NOT NULL CHECK (price > 0),
    active       boolean NOT NULL DEFAULT true   -- baja lógica (ver nota en central/01_esquema.sql)
);

/* Fragmento VERTICAL "datos generales" de customer.
   El fragmento "contacto" (customer_contact) existe solo en Central. */
CREATE TABLE customer_general (
    customer_id  uuid PRIMARY KEY DEFAULT uuidv7(),
    first_name   text NOT NULL,
    last_name    text NOT NULL,
    rfc          text UNIQUE CHECK (rfc IS NULL OR length(rfc) IN (12, 13))
);
