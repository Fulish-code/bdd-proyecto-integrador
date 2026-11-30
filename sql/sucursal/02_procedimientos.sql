/* NODOS 2 y 3 · SUCURSAL — operaciones transaccionales locales
   Variables sqlcmd: SUC = A | B
   Todas son LOCALES: no dependen de Central ni de la otra sucursal,
   por eso siguen funcionando durante una interrupción de comunicación. */
USE Sucursal$(SUC);
GO

/* Registra una venta completa como UNA transacción:
   encabezado + detalle + descuento de existencias.
   @items: JSON  [{"sku":"ABR-001","amount":2}, ...]
   @demora_ms: solo para pruebas de concurrencia; mantiene la transacción
               abierta (con los bloqueos tomados) antes del COMMIT.       */
CREATE OR ALTER PROCEDURE dbo.sp_registrar_venta
    @username    NVARCHAR(40),
    @items       NVARCHAR(MAX),
    @rfc         VARCHAR(13) = NULL,
    @demora_ms   INT = 0,
    @sale_id     UNIQUEIDENTIFIER = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;      -- cualquier error revierte toda la transacción

    DECLARE @store UNIQUEIDENTIFIER = '00000000-0000-0000-0000-00000000000$(SUC)';
    DECLARE @user UNIQUEIDENTIFIER = (SELECT user_id FROM dbo.user_account WHERE username = @username);
    DECLARE @customer UNIQUEIDENTIFIER = NULL;
    DECLARE @n INT;

    IF @user IS NULL THROW 50001, N'Usuario inexistente en esta sucursal.', 1;
    IF @rfc IS NOT NULL
    BEGIN
        SET @customer = (SELECT customer_id FROM dbo.customer_general WHERE rfc = @rfc);
        IF @customer IS NULL THROW 50002, N'Cliente inexistente (RFC no registrado).', 1;
    END
    IF ISJSON(@items) = 0 THROW 50003, N'La lista de artículos no es JSON válido.', 1;

    -- Partidas agrupadas por producto
    DECLARE @partidas TABLE (sku VARCHAR(30) PRIMARY KEY, amount DECIMAL(10,2), product_id UNIQUEIDENTIFIER, price DECIMAL(12,2));
    INSERT @partidas (sku, amount)
    SELECT sku, SUM(amount) FROM OPENJSON(@items) WITH (sku VARCHAR(30), amount DECIMAL(10,2)) GROUP BY sku;
    SET @n = @@ROWCOUNT;
    IF @n = 0 THROW 50003, N'La venta no tiene artículos.', 1;
    IF EXISTS (SELECT 1 FROM @partidas WHERE amount IS NULL OR amount <= 0)
        THROW 50004, N'Cantidad inválida: debe ser mayor que cero.', 1;

    UPDATE pa SET product_id = p.product_id, price = p.price
    FROM @partidas pa JOIN dbo.product p ON p.sku = pa.sku;
    IF EXISTS (SELECT 1 FROM @partidas WHERE product_id IS NULL)
    BEGIN
        DECLARE @falta NVARCHAR(200) = (SELECT STRING_AGG(sku, ', ') FROM @partidas WHERE product_id IS NULL);
        DECLARE @msg1 NVARCHAR(300) = CONCAT(N'Producto inexistente: ', @falta);
        THROW 50005, @msg1, 1;
    END

    BEGIN TRANSACTION;
        SET @sale_id = NEWID();
        INSERT dbo.sale (sale_id, customer_id, store_id, user_id) VALUES (@sale_id, @customer, @store, @user);

        /* Descuento atómico: la condición balance >= amount se evalúa con el
           bloqueo de actualización tomado sobre la fila, así dos ventas
           simultáneas no pueden vender la misma existencia. */
        UPDATE s SET balance = s.balance - pa.amount
        FROM dbo.stock s WITH (UPDLOCK, ROWLOCK)
        JOIN @partidas pa ON pa.product_id = s.product_id
        WHERE s.store_id = @store AND s.balance >= pa.amount;

        IF @@ROWCOUNT <> @n
        BEGIN
            ROLLBACK;
            THROW 50006, N'Existencias insuficientes: la venta se canceló completa.', 1;
        END

        INSERT dbo.sale_detail (sale_id, product_id, amount, price)
        SELECT @sale_id, product_id, amount, price FROM @partidas;

        IF @demora_ms > 0
        BEGIN
            DECLARE @t CHAR(12) = CONVERT(CHAR(12), DATEADD(MILLISECOND, @demora_ms, CAST('00:00' AS TIME)), 114);
            WAITFOR DELAY @t;
        END
    COMMIT;

    SELECT @sale_id AS sale_id, (SELECT SUM(amount * price) FROM @partidas) AS total;
END
GO

/* Versión INCORRECTA a propósito (prueba P-06): lee la existencia, espera
   y luego escribe el valor calculado. Sin bloqueo entre la lectura y la
   escritura, dos sesiones pueden vender la misma unidad (actualización perdida). */
CREATE OR ALTER PROCEDURE dbo.sp_venta_ingenua
    @username NVARCHAR(40), @sku VARCHAR(30), @amount DECIMAL(10,2), @demora_ms INT = 3000
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @store UNIQUEIDENTIFIER = '00000000-0000-0000-0000-00000000000$(SUC)';
    DECLARE @user UNIQUEIDENTIFIER = (SELECT user_id FROM dbo.user_account WHERE username = @username);
    DECLARE @prod UNIQUEIDENTIFIER, @price DECIMAL(12,2), @saldo DECIMAL(10,2);
    SELECT @prod = product_id, @price = price FROM dbo.product WHERE sku = @sku;
    SELECT @saldo = balance FROM dbo.stock WHERE store_id = @store AND product_id = @prod;   -- lectura sin bloqueo retenido
    IF @saldo < @amount THROW 50006, N'Existencias insuficientes.', 1;
    DECLARE @t CHAR(12) = CONVERT(CHAR(12), DATEADD(MILLISECOND, @demora_ms, CAST('00:00' AS TIME)), 114);
    WAITFOR DELAY @t;                                                                         -- "tiempo de captura"
    BEGIN TRANSACTION;
        DECLARE @sale UNIQUEIDENTIFIER = NEWID();
        INSERT dbo.sale (sale_id, store_id, user_id) VALUES (@sale, @store, @user);
        INSERT dbo.sale_detail (sale_id, product_id, amount, price) VALUES (@sale, @prod, @amount, @price);
        UPDATE dbo.stock SET balance = @saldo - @amount WHERE store_id = @store AND product_id = @prod;
    COMMIT;
    SELECT @sale AS sale_id, @saldo AS saldo_leido, @saldo - @amount AS saldo_escrito;
END
GO

/* Devolución: regresa existencias; no permite devolver más de lo vendido. */
CREATE OR ALTER PROCEDURE dbo.sp_registrar_devolucion
    @username NVARCHAR(40), @sale_id UNIQUEIDENTIFIER, @sku VARCHAR(30), @amount DECIMAL(10,2)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @user UNIQUEIDENTIFIER = (SELECT user_id FROM dbo.user_account WHERE username = @username);
    IF @user IS NULL THROW 50001, N'Usuario inexistente en esta sucursal.', 1;
    BEGIN TRANSACTION;
        DECLARE @det UNIQUEIDENTIFIER, @vendido DECIMAL(10,2), @prod UNIQUEIDENTIFIER, @store UNIQUEIDENTIFIER;
        SELECT @det = d.sale_detail_id, @vendido = d.amount, @prod = d.product_id, @store = s.store_id
        FROM dbo.sale_detail d WITH (UPDLOCK) JOIN dbo.sale s ON s.sale_id = d.sale_id
        JOIN dbo.product p ON p.product_id = d.product_id
        WHERE d.sale_id = @sale_id AND p.sku = @sku;
        IF @det IS NULL THROW 50007, N'Ese producto no está en la venta indicada.', 1;
        IF @amount > @vendido - ISNULL((SELECT SUM(amount) FROM dbo.return_detail WHERE sale_detail_id = @det), 0)
            THROW 50008, N'No se puede devolver más de lo vendido.', 1;
        DECLARE @ret UNIQUEIDENTIFIER = NEWID();
        INSERT dbo.sale_return (return_id, sale_id, user_id) VALUES (@ret, @sale_id, @user);
        INSERT dbo.return_detail (return_id, sale_detail_id, amount) VALUES (@ret, @det, @amount);
        UPDATE dbo.stock SET balance = balance + @amount WHERE store_id = @store AND product_id = @prod;
    COMMIT;
    SELECT @ret AS return_id;
END
GO

/* Reabasto: entrada de mercancía del proveedor del producto. */
CREATE OR ALTER PROCEDURE dbo.sp_reabastecer @sku VARCHAR(30), @amount DECIMAL(10,2)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @store UNIQUEIDENTIFIER = '00000000-0000-0000-0000-00000000000$(SUC)';
    DECLARE @prod UNIQUEIDENTIFIER, @sup UNIQUEIDENTIFIER;
    SELECT @prod = product_id, @sup = supplier_id FROM dbo.product WHERE sku = @sku;
    IF @prod IS NULL THROW 50005, N'Producto inexistente.', 1;
    BEGIN TRANSACTION;
        INSERT dbo.resupply (store_id, product_id, supplier_id, amount) VALUES (@store, @prod, @sup, @amount);
        UPDATE dbo.stock SET balance = balance + @amount WHERE store_id = @store AND product_id = @prod;
        IF @@ROWCOUNT = 0
            INSERT dbo.stock (store_id, product_id, balance) VALUES (@store, @prod, @amount);
    COMMIT;
END
GO

/* Usuarios: la contraseña se guarda como hash con sal. */
CREATE OR ALTER PROCEDURE dbo.sp_crear_usuario @username NVARCHAR(40), @password NVARCHAR(100)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @salt VARBINARY(16) = CRYPT_GEN_RANDOM(16);
    INSERT dbo.user_account (store_id, username, password_hash, password_salt)
    VALUES ('00000000-0000-0000-0000-00000000000$(SUC)', @username,
            HASHBYTES('SHA2_256', @salt + CAST(@password AS VARBINARY(200))), @salt);
END
GO

-- Vista de consulta local: ventas con total
CREATE OR ALTER VIEW dbo.v_venta_total AS
SELECT s.sale_id, s.store_id, s.sale_when, u.username,
       COALESCE(c.first_name + N' ' + c.last_name, N'Público en general') AS cliente,
       SUM(d.amount * d.price) AS total, COUNT(*) AS partidas
FROM dbo.sale s
JOIN dbo.user_account u ON u.user_id = s.user_id
JOIN dbo.sale_detail d ON d.sale_id = s.sale_id
LEFT JOIN dbo.customer_general c ON c.customer_id = s.customer_id
GROUP BY s.sale_id, s.store_id, s.sale_when, u.username, c.first_name, c.last_name;
GO

/* Auditoría de inventario: la existencia debe ser igual a
   entradas (reabastos) - ventas + devoluciones. diferencia <> 0 indica
   una inconsistencia (por ejemplo, una actualización perdida). */
CREATE OR ALTER VIEW dbo.v_auditoria_stock AS
SELECT p.sku, s.balance,
       ISNULL(r.entradas, 0) AS entradas, ISNULL(v.vendido, 0) AS vendido, ISNULL(dv.devuelto, 0) AS devuelto,
       ISNULL(r.entradas, 0) - ISNULL(v.vendido, 0) + ISNULL(dv.devuelto, 0) AS esperado,
       s.balance - (ISNULL(r.entradas, 0) - ISNULL(v.vendido, 0) + ISNULL(dv.devuelto, 0)) AS diferencia
FROM dbo.stock s
JOIN dbo.product p ON p.product_id = s.product_id
OUTER APPLY (SELECT SUM(amount) entradas FROM dbo.resupply x WHERE x.product_id = s.product_id) r
OUTER APPLY (SELECT SUM(amount) vendido FROM dbo.sale_detail x WHERE x.product_id = s.product_id) v
OUTER APPLY (SELECT SUM(rd.amount) devuelto FROM dbo.return_detail rd
             JOIN dbo.sale_detail sd ON sd.sale_detail_id = rd.sale_detail_id
             WHERE sd.product_id = s.product_id) dv;
GO
