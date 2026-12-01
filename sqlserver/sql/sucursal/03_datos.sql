/* NODOS 2 y 3 · SUCURSAL — datos de prueba locales
   Variables sqlcmd: SUC = A | B
   Ejecutar DESPUÉS de que la replicación haya entregado el catálogo. */
USE Sucursal$(SUC);
GO
SET NOCOUNT ON;
IF (SELECT COUNT(*) FROM dbo.product) = 0
    THROW 50100, N'El catálogo aún no llega por replicación; espera a que termine la instantánea.', 1;

DECLARE @store UNIQUEIDENTIFIER = '00000000-0000-0000-0000-00000000000$(SUC)';
DECLARE @s CHAR(1) = '$(SUC)';

-- Usuarios de la sucursal (contraseña con hash + sal)
DECLARE @u1 NVARCHAR(40) = 'cajero1.' + LOWER(@s), @u2 NVARCHAR(40) = 'cajero2.' + LOWER(@s), @u3 NVARCHAR(40) = 'gerente.' + LOWER(@s);
EXEC dbo.sp_crear_usuario @u1, N'Caja#2026';
EXEC dbo.sp_crear_usuario @u2, N'Caja#2026';
EXEC dbo.sp_crear_usuario @u3, N'Gerencia#2026';

-- Existencias iniciales (distintas por sucursal) registradas como reabasto
DECLARE @sku VARCHAR(30), @cant DECIMAL(10,2);
DECLARE c CURSOR LOCAL FAST_FORWARD FOR
    SELECT sku, CASE WHEN sku = 'LAC-002' THEN 1 ELSE 40 + (ABS(CHECKSUM(sku + @s)) % 41) END
    FROM dbo.product ORDER BY sku;
OPEN c; FETCH c INTO @sku, @cant;
WHILE @@FETCH_STATUS = 0
BEGIN
    EXEC dbo.sp_reabastecer @sku, @cant;
    FETCH c INTO @sku, @cant;
END
CLOSE c; DEALLOCATE c;
-- LAC-002 entra con 1 sola unidad: producto de existencia limitada para P-06

-- 30 ventas generadas con el mismo procedimiento que usa la operación real
DECLARE @i INT = 1, @items NVARCHAR(MAX), @rfc VARCHAR(13), @user NVARCHAR(40), @id UNIQUEIDENTIFIER;
DECLARE @r TABLE (sale_id UNIQUEIDENTIFIER, total DECIMAL(12,2));
WHILE @i <= 30
BEGIN
    SELECT @items = (
        SELECT TOP (1 + ABS(CHECKSUM(NEWID())) % 4) sku, CAST(1 + ABS(CHECKSUM(NEWID())) % 3 AS DECIMAL(10,2)) AS amount
        FROM dbo.product WHERE sku <> 'LAC-002' ORDER BY NEWID() FOR JSON PATH);
    SET @rfc = CASE WHEN @i % 3 = 0 THEN NULL
                    ELSE (SELECT TOP 1 rfc FROM dbo.customer_general WHERE rfc IS NOT NULL ORDER BY NEWID()) END;
    SET @user = CASE @i % 2 WHEN 0 THEN @u1 ELSE @u2 END;
    INSERT @r EXEC dbo.sp_registrar_venta @username = @user, @items = @items, @rfc = @rfc, @sale_id = @id OUTPUT;
    -- Repartir las ventas de prueba en los últimos 30 días
    UPDATE dbo.sale SET sale_when = DATEADD(MINUTE, -ABS(CHECKSUM(NEWID())) % (30 * 24 * 60), sale_when) WHERE sale_id = @id;
    SET @i += 1;
END

SELECT 'user_account' tabla, COUNT(*) filas FROM dbo.user_account UNION ALL
SELECT 'stock', COUNT(*) FROM dbo.stock UNION ALL
SELECT 'resupply', COUNT(*) FROM dbo.resupply UNION ALL
SELECT 'sale', COUNT(*) FROM dbo.sale UNION ALL
SELECT 'sale_detail', COUNT(*) FROM dbo.sale_detail;
GO
