/* =====================================================================
   NODO 1 · CENTRAL (Instancia 1: Publisher)
   Base: CadenaCentral
   Contiene: catálogo maestro (se publica a las sucursales), fragmentos
   centrales (contacto de clientes, planeación de inventario) y tablas
   de reporte que reciben copias de las ventas de las sucursales.
   ===================================================================== */
IF DB_ID('CadenaCentral') IS NULL CREATE DATABASE CadenaCentral;
GO
ALTER DATABASE CadenaCentral SET RECOVERY FULL;   -- requerido para leer el log en replicación transaccional
GO
USE CadenaCentral;
GO

/* ---------- Catálogo maestro (artículos publicados) ---------- */
CREATE TABLE dbo.supplier (
    supplier_id   UNIQUEIDENTIFIER NOT NULL CONSTRAINT df_supplier_id DEFAULT NEWSEQUENTIALID()
                  CONSTRAINT pk_supplier PRIMARY KEY,
    name          NVARCHAR(120) NOT NULL,
    phone_number  NVARCHAR(20)  NULL,
    email         NVARCHAR(120) NULL,
    CONSTRAINT uq_supplier_name UNIQUE (name),
    CONSTRAINT ck_supplier_email CHECK (email IS NULL OR email LIKE '%_@_%._%')
);

CREATE TABLE dbo.store (
    store_id      UNIQUEIDENTIFIER NOT NULL CONSTRAINT pk_store PRIMARY KEY,
    code          CHAR(1)       NOT NULL,          -- 'A', 'B': prefijo legible de la sucursal
    name          NVARCHAR(120) NOT NULL,
    address       NVARCHAR(250) NOT NULL,
    phone_number  NVARCHAR(20)  NULL,
    email         NVARCHAR(120) NULL,
    CONSTRAINT uq_store_code UNIQUE (code)
);

CREATE TABLE dbo.product (
    product_id    UNIQUEIDENTIFIER NOT NULL CONSTRAINT df_product_id DEFAULT NEWSEQUENTIALID()
                  CONSTRAINT pk_product PRIMARY KEY,
    sku           VARCHAR(30)   NOT NULL,
    name          NVARCHAR(150) NOT NULL,
    supplier_id   UNIQUEIDENTIFIER NOT NULL
                  CONSTRAINT fk_product_supplier REFERENCES dbo.supplier(supplier_id),
    price         DECIMAL(12,2) NOT NULL CONSTRAINT ck_product_price CHECK (price > 0),
    CONSTRAINT uq_product_sku UNIQUE (sku)
);

/* ---------- Fragmentación VERTICAL de customer ----------
   customer = customer_general ⋈ customer_contact  (clave común customer_id)
   - customer_general : datos generales -> se replica a las sucursales
   - customer_contact : datos de contacto -> solo en Central            */
CREATE TABLE dbo.customer_general (
    customer_id   UNIQUEIDENTIFIER NOT NULL CONSTRAINT df_customer_id DEFAULT NEWSEQUENTIALID()
                  CONSTRAINT pk_customer_general PRIMARY KEY,
    first_name    NVARCHAR(80)  NOT NULL,
    last_name     NVARCHAR(80)  NOT NULL,
    rfc           VARCHAR(13)   NULL,
    CONSTRAINT ck_customer_rfc CHECK (rfc IS NULL OR LEN(rfc) IN (12, 13))
);
-- RFC único cuando existe (UNIQUE normal de SQL Server solo admite un NULL)
CREATE UNIQUE INDEX ux_customer_rfc ON dbo.customer_general(rfc) WHERE rfc IS NOT NULL;

CREATE TABLE dbo.customer_contact (
    customer_id   UNIQUEIDENTIFIER NOT NULL CONSTRAINT pk_customer_contact PRIMARY KEY
                  CONSTRAINT fk_contact_general REFERENCES dbo.customer_general(customer_id),
    phone_number  NVARCHAR(20)  NULL,
    email         NVARCHAR(120) NULL
);
GO
-- Reconstrucción de la entidad original
CREATE VIEW dbo.customer AS
SELECT g.customer_id, g.first_name, g.last_name, c.phone_number, c.email, g.rfc
FROM dbo.customer_general g
LEFT JOIN dbo.customer_contact c ON c.customer_id = g.customer_id;
GO

/* ---------- Fragmentación MIXTA de stock ----------
   stock(store_id, product_id, balance, min_stock, max_stock)
   - En cada sucursal:  π[store_id, product_id, balance]   (σ store_id = sucursal)
   - En Central:        π[store_id, product_id, min_stock, max_stock]  (ambas sucursales)
   Reconstrucción: (stock_A ∪ stock_B) ⋈ stock_plan  por (store_id, product_id) */
CREATE TABLE dbo.stock_plan (
    store_id      UNIQUEIDENTIFIER NOT NULL CONSTRAINT fk_plan_store REFERENCES dbo.store(store_id),
    product_id    UNIQUEIDENTIFIER NOT NULL CONSTRAINT fk_plan_product REFERENCES dbo.product(product_id),
    min_stock     DECIMAL(10,2) NOT NULL,
    max_stock     DECIMAL(10,2) NOT NULL,
    CONSTRAINT pk_stock_plan PRIMARY KEY (store_id, product_id),
    CONSTRAINT ck_stock_plan CHECK (min_stock >= 0 AND max_stock > min_stock)
);

/* ---------- Tablas de reporte (copias recibidas de las sucursales) ----------
   Se llenan con dbo.sp_consolidar_ventas a través de los servidores vinculados.
   Permiten reportar aunque una sucursal esté desconectada (datos posiblemente atrasados). */
CREATE TABLE dbo.rep_sale (
    sale_id       UNIQUEIDENTIFIER NOT NULL CONSTRAINT pk_rep_sale PRIMARY KEY,
    store_id      UNIQUEIDENTIFIER NOT NULL CONSTRAINT fk_rep_sale_store REFERENCES dbo.store(store_id),
    customer_id   UNIQUEIDENTIFIER NULL,
    user_id       UNIQUEIDENTIFIER NOT NULL,
    sale_when     DATETIMEOFFSET(0) NOT NULL,
    received_when DATETIMEOFFSET(0) NOT NULL CONSTRAINT df_rep_sale_recv DEFAULT SYSDATETIMEOFFSET()
);
CREATE TABLE dbo.rep_sale_detail (
    sale_detail_id UNIQUEIDENTIFIER NOT NULL CONSTRAINT pk_rep_sale_detail PRIMARY KEY,
    sale_id        UNIQUEIDENTIFIER NOT NULL CONSTRAINT fk_rep_detail_sale REFERENCES dbo.rep_sale(sale_id),
    product_id     UNIQUEIDENTIFIER NOT NULL CONSTRAINT fk_rep_detail_product REFERENCES dbo.product(product_id),
    amount         DECIMAL(10,2) NOT NULL,
    price          DECIMAL(12,2) NOT NULL
);
CREATE TABLE dbo.rep_bitacora (
    id         INT IDENTITY PRIMARY KEY,
    cuando     DATETIMEOFFSET(0) NOT NULL DEFAULT SYSDATETIMEOFFSET(),
    sucursal   CHAR(1) NOT NULL,
    resultado  NVARCHAR(400) NOT NULL
);
GO
