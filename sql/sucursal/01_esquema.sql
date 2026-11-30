/* =====================================================================
   NODOS 2 y 3 · SUCURSAL (Suscriptor)
   Variables sqlcmd:  SUC = A | B
   En SSMS: menú Query > SQLCMD Mode y agregar al inicio, por ejemplo:
       :setvar SUC A
   Crea la base Sucursal$(SUC) con:
     - tablas del catálogo (las llena la replicación; solo lectura local)
     - fragmentos horizontales locales: stock, user_account, sale,
       sale_detail, sale_return, return_detail, resupply
   ===================================================================== */
IF DB_ID('Sucursal$(SUC)') IS NULL CREATE DATABASE Sucursal$(SUC);
GO
USE Sucursal$(SUC);
GO

/* ---------- Catálogo replicado desde Central ----------
   Misma estructura que en Central. Las FK entre tablas replicadas son
   NOT FOR REPLICATION: el agente de distribución aplica los cambios en el
   orden en que se confirmaron en Central. */
CREATE TABLE dbo.supplier (
    supplier_id   UNIQUEIDENTIFIER NOT NULL CONSTRAINT pk_supplier PRIMARY KEY,
    name          NVARCHAR(120) NOT NULL,
    phone_number  NVARCHAR(20)  NULL,
    email         NVARCHAR(120) NULL
);
CREATE TABLE dbo.store (
    store_id      UNIQUEIDENTIFIER NOT NULL CONSTRAINT pk_store PRIMARY KEY,
    code          CHAR(1)       NOT NULL,
    name          NVARCHAR(120) NOT NULL,
    address       NVARCHAR(250) NOT NULL,
    phone_number  NVARCHAR(20)  NULL,
    email         NVARCHAR(120) NULL
);
CREATE TABLE dbo.product (
    product_id    UNIQUEIDENTIFIER NOT NULL CONSTRAINT pk_product PRIMARY KEY,
    sku           VARCHAR(30)   NOT NULL,
    name          NVARCHAR(150) NOT NULL,
    supplier_id   UNIQUEIDENTIFIER NOT NULL
                  CONSTRAINT fk_product_supplier REFERENCES dbo.supplier(supplier_id) NOT FOR REPLICATION,
    price         DECIMAL(12,2) NOT NULL
);
-- Fragmento vertical "datos generales" de customer (el de contacto se queda en Central)
CREATE TABLE dbo.customer_general (
    customer_id   UNIQUEIDENTIFIER NOT NULL CONSTRAINT pk_customer_general PRIMARY KEY,
    first_name    NVARCHAR(80)  NOT NULL,
    last_name     NVARCHAR(80)  NOT NULL,
    rfc           VARCHAR(13)   NULL
);
GO
-- El catálogo solo se modifica en Central: cualquier cambio local se rechaza.
-- NOT FOR REPLICATION hace que el trigger no se dispare con el agente de replicación.
CREATE TRIGGER dbo.trg_supplier_ro ON dbo.supplier AFTER INSERT, UPDATE, DELETE NOT FOR REPLICATION
AS THROW 50010, N'El catálogo de proveedores es de solo lectura en la sucursal; se modifica en Central.', 1;
GO
CREATE TRIGGER dbo.trg_store_ro ON dbo.store AFTER INSERT, UPDATE, DELETE NOT FOR REPLICATION
AS THROW 50010, N'El catálogo de sucursales es de solo lectura en la sucursal; se modifica en Central.', 1;
GO
CREATE TRIGGER dbo.trg_product_ro ON dbo.product AFTER INSERT, UPDATE, DELETE NOT FOR REPLICATION
AS THROW 50010, N'El catálogo de productos es de solo lectura en la sucursal; se modifica en Central.', 1;
GO
CREATE TRIGGER dbo.trg_customer_ro ON dbo.customer_general AFTER INSERT, UPDATE, DELETE NOT FOR REPLICATION
AS THROW 50010, N'Los clientes se registran en Central.', 1;
GO

/* ---------- Fragmentos horizontales locales ----------
   Predicado: store_id = '00000000-0000-0000-0000-00000000000$(SUC)'
   Lo garantiza un CHECK en cada tabla (también permite que la vista
   particionada distribuida de Central descarte la sucursal que no aplica). */

-- Fragmento mixto de stock: σ(store_id = suc) y π(store_id, product_id, balance)
CREATE TABLE dbo.stock (
    store_id      UNIQUEIDENTIFIER NOT NULL
                  CONSTRAINT ck_stock_store CHECK (store_id = '00000000-0000-0000-0000-00000000000$(SUC)')
                  CONSTRAINT fk_stock_store REFERENCES dbo.store(store_id),
    product_id    UNIQUEIDENTIFIER NOT NULL CONSTRAINT fk_stock_product REFERENCES dbo.product(product_id),
    balance       DECIMAL(10,2) NOT NULL CONSTRAINT ck_stock_balance CHECK (balance >= 0),
    CONSTRAINT pk_stock PRIMARY KEY (store_id, product_id)
);

CREATE TABLE dbo.user_account (
    user_id       UNIQUEIDENTIFIER NOT NULL CONSTRAINT df_user_id DEFAULT NEWSEQUENTIALID()
                  CONSTRAINT pk_user_account PRIMARY KEY,
    store_id      UNIQUEIDENTIFIER NOT NULL
                  CONSTRAINT ck_user_store CHECK (store_id = '00000000-0000-0000-0000-00000000000$(SUC)')
                  CONSTRAINT fk_user_store REFERENCES dbo.store(store_id),
    username      NVARCHAR(40)  NOT NULL CONSTRAINT uq_user_username UNIQUE,
    password_hash VARBINARY(32) NOT NULL,   -- SHA2_256(sal + contraseña); nunca texto plano
    password_salt VARBINARY(16) NOT NULL
);

CREATE TABLE dbo.sale (
    sale_id       UNIQUEIDENTIFIER NOT NULL CONSTRAINT df_sale_id DEFAULT NEWSEQUENTIALID()
                  CONSTRAINT pk_sale PRIMARY KEY,
    customer_id   UNIQUEIDENTIFIER NULL CONSTRAINT fk_sale_customer REFERENCES dbo.customer_general(customer_id),
    store_id      UNIQUEIDENTIFIER NOT NULL
                  CONSTRAINT ck_sale_store CHECK (store_id = '00000000-0000-0000-0000-00000000000$(SUC)')
                  CONSTRAINT fk_sale_store REFERENCES dbo.store(store_id),
    user_id       UNIQUEIDENTIFIER NOT NULL CONSTRAINT fk_sale_user REFERENCES dbo.user_account(user_id),
    sale_when     DATETIMEOFFSET(0) NOT NULL CONSTRAINT df_sale_when DEFAULT SYSDATETIMEOFFSET()
);

-- Fragmentación horizontal DERIVADA: sale_detail ⋉ sale (sigue a su venta)
CREATE TABLE dbo.sale_detail (
    sale_detail_id UNIQUEIDENTIFIER NOT NULL CONSTRAINT df_sale_detail_id DEFAULT NEWSEQUENTIALID()
                   CONSTRAINT pk_sale_detail PRIMARY KEY,
    sale_id        UNIQUEIDENTIFIER NOT NULL CONSTRAINT fk_detail_sale REFERENCES dbo.sale(sale_id),
    product_id     UNIQUEIDENTIFIER NOT NULL CONSTRAINT fk_detail_product REFERENCES dbo.product(product_id),
    amount         DECIMAL(10,2) NOT NULL CONSTRAINT ck_detail_amount CHECK (amount > 0),
    price          DECIMAL(12,2) NOT NULL CONSTRAINT ck_detail_price CHECK (price >= 0),  -- precio al momento de la venta
    CONSTRAINT uq_detail_sale_product UNIQUE (sale_id, product_id)
);

-- "return" es palabra reservada en T-SQL: la tabla se llama sale_return
CREATE TABLE dbo.sale_return (
    return_id     UNIQUEIDENTIFIER NOT NULL CONSTRAINT df_return_id DEFAULT NEWSEQUENTIALID()
                  CONSTRAINT pk_sale_return PRIMARY KEY,
    sale_id       UNIQUEIDENTIFIER NOT NULL CONSTRAINT fk_return_sale REFERENCES dbo.sale(sale_id),
    user_id       UNIQUEIDENTIFIER NOT NULL CONSTRAINT fk_return_user REFERENCES dbo.user_account(user_id),
    return_when   DATETIMEOFFSET(0) NOT NULL CONSTRAINT df_return_when DEFAULT SYSDATETIMEOFFSET()
);
CREATE TABLE dbo.return_detail (
    return_detail_id UNIQUEIDENTIFIER NOT NULL CONSTRAINT df_return_detail_id DEFAULT NEWSEQUENTIALID()
                     CONSTRAINT pk_return_detail PRIMARY KEY,
    return_id        UNIQUEIDENTIFIER NOT NULL CONSTRAINT fk_rdetail_return REFERENCES dbo.sale_return(return_id),
    sale_detail_id   UNIQUEIDENTIFIER NOT NULL CONSTRAINT fk_rdetail_detail REFERENCES dbo.sale_detail(sale_detail_id),
    amount           DECIMAL(10,2) NOT NULL CONSTRAINT ck_rdetail_amount CHECK (amount > 0)
);

CREATE TABLE dbo.resupply (
    resupply_id   UNIQUEIDENTIFIER NOT NULL CONSTRAINT df_resupply_id DEFAULT NEWSEQUENTIALID()
                  CONSTRAINT pk_resupply PRIMARY KEY,
    store_id      UNIQUEIDENTIFIER NOT NULL
                  CONSTRAINT ck_resupply_store CHECK (store_id = '00000000-0000-0000-0000-00000000000$(SUC)')
                  CONSTRAINT fk_resupply_store REFERENCES dbo.store(store_id),
    product_id    UNIQUEIDENTIFIER NOT NULL CONSTRAINT fk_resupply_product REFERENCES dbo.product(product_id),
    supplier_id   UNIQUEIDENTIFIER NOT NULL CONSTRAINT fk_resupply_supplier REFERENCES dbo.supplier(supplier_id),
    resupply_when DATETIMEOFFSET(0) NOT NULL CONSTRAINT df_resupply_when DEFAULT SYSDATETIMEOFFSET(),
    amount        DECIMAL(10,2) NOT NULL CONSTRAINT ck_resupply_amount CHECK (amount > 0)
);
GO
