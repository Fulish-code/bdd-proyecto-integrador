/* NODO 1 · CENTRAL — servidores vinculados y consultas distribuidas
   Variables sqlcmd: SA_PASS, SRC_A, SRC_B (servidor o IP,puerto de cada sucursal)
   Mecanismo: servidores vinculados (linked servers). NO es replicación:
   cada consulta se ejecuta en vivo contra la sucursal y falla si no hay
   comunicación. */
USE master;
GO
IF EXISTS (SELECT 1 FROM sys.servers WHERE name = 'SUC_A') EXEC sp_dropserver 'SUC_A', 'droplogins';
IF EXISTS (SELECT 1 FROM sys.servers WHERE name = 'SUC_B') EXEC sp_dropserver 'SUC_B', 'droplogins';
EXEC sp_addlinkedserver @server = N'SUC_A', @srvproduct = N'', @provider = N'MSOLEDBSQL',
     @datasrc = N'$(SRC_A)', @catalog = N'SucursalA', @provstr = N'Encrypt=yes;TrustServerCertificate=yes';
EXEC sp_addlinkedserver @server = N'SUC_B', @srvproduct = N'', @provider = N'MSOLEDBSQL',
     @datasrc = N'$(SRC_B)', @catalog = N'SucursalB', @provstr = N'Encrypt=yes;TrustServerCertificate=yes';
EXEC sp_addlinkedsrvlogin @rmtsrvname = N'SUC_A', @useself = N'false', @rmtuser = N'sa', @rmtpassword = N'$(SA_PASS)';
EXEC sp_addlinkedsrvlogin @rmtsrvname = N'SUC_B', @useself = N'false', @rmtuser = N'sa', @rmtpassword = N'$(SA_PASS)';
-- rpc out: permite ejecutar procedimientos remotos; lazy schema validation: no valida el
-- esquema remoto hasta ejecutar (la vista se puede crear aunque una sucursal esté caída)
EXEC sp_serveroption 'SUC_A', 'rpc out', 'true';
EXEC sp_serveroption 'SUC_B', 'rpc out', 'true';
EXEC sp_serveroption 'SUC_A', 'lazy schema validation', 'true';
EXEC sp_serveroption 'SUC_B', 'lazy schema validation', 'true';
EXEC sp_serveroption 'SUC_A', 'connect timeout', '5';
EXEC sp_serveroption 'SUC_B', 'connect timeout', '5';
-- query timeout: sin él, una consulta que reutiliza una conexión abierta hacia una sucursal
-- que se desconectó espera el 'remote query timeout' del servidor (600 s por omisión)
EXEC sp_serveroption 'SUC_A', 'query timeout', '30';
EXEC sp_serveroption 'SUC_B', 'query timeout', '30';
GO
USE CadenaCentral;
GO
/* Vista particionada distribuida: reconstruye la relación global sale
   como unión de los fragmentos horizontales  sale = sale_A ∪ sale_B.
   Los CHECK (store_id = ...) de cada fragmento permiten al optimizador
   consultar solo la sucursal que corresponde cuando se filtra por store_id. */
CREATE OR ALTER VIEW dbo.v_sale AS
SELECT sale_id, customer_id, store_id, user_id, sale_when FROM SUC_A.SucursalA.dbo.sale
UNION ALL
SELECT sale_id, customer_id, store_id, user_id, sale_when FROM SUC_B.SucursalB.dbo.sale;
GO
CREATE OR ALTER VIEW dbo.v_sale_detail AS
SELECT d.sale_detail_id, d.sale_id, d.product_id, d.amount, d.price, 'A' AS sucursal FROM SUC_A.SucursalA.dbo.sale_detail d
UNION ALL
SELECT d.sale_detail_id, d.sale_id, d.product_id, d.amount, d.price, 'B' FROM SUC_B.SucursalB.dbo.sale_detail d;
GO
/* Reconstrucción de la fragmentación MIXTA de stock:
   (π balance de A ∪ π balance de B) ⋈ stock_plan  por (store_id, product_id) */
CREATE OR ALTER VIEW dbo.v_stock AS
SELECT pl.store_id, st.code AS sucursal, p.sku, p.name AS producto,
       f.balance, pl.min_stock, pl.max_stock,
       CASE WHEN f.balance < pl.min_stock THEN 1 ELSE 0 END AS bajo_minimo
FROM dbo.stock_plan pl
JOIN dbo.store st ON st.store_id = pl.store_id
JOIN dbo.product p ON p.product_id = pl.product_id
LEFT JOIN (SELECT store_id, product_id, balance FROM SUC_A.SucursalA.dbo.stock
           UNION ALL
           SELECT store_id, product_id, balance FROM SUC_B.SucursalB.dbo.stock) f
       ON f.store_id = pl.store_id AND f.product_id = pl.product_id;
GO
/* Reporte consolidado de ventas EN VIVO (requiere ambas sucursales) */
CREATE OR ALTER VIEW dbo.v_reporte_ventas AS
SELECT st.code AS sucursal, CAST(s.sale_when AS DATE) AS dia,
       COUNT(DISTINCT s.sale_id) AS ventas, SUM(d.amount) AS unidades, SUM(d.amount * d.price) AS importe
FROM dbo.v_sale s
JOIN dbo.v_sale_detail d ON d.sale_id = s.sale_id
JOIN dbo.store st ON st.store_id = s.store_id
GROUP BY st.code, CAST(s.sale_when AS DATE);
GO
/* Consolidación a tablas locales de reporte (rep_sale / rep_sale_detail).
   Copia de cada sucursal solo lo que aún no se ha recibido. Si una
   sucursal no responde, se registra en rep_bitacora y se continúa con la
   otra: el reporte queda disponible pero posiblemente atrasado. */
CREATE OR ALTER PROCEDURE dbo.sp_consolidar_ventas
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @suc CHAR(1), @sql NVARCHAR(MAX), @v INT, @d INT, @msg NVARCHAR(400);
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT 'A' UNION ALL SELECT 'B';
    OPEN c; FETCH c INTO @suc;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        BEGIN TRY
            SET @sql = N'
            SELECT sale_id, store_id, customer_id, user_id, sale_when INTO #s
            FROM SUC_' + @suc + N'.Sucursal' + @suc + N'.dbo.sale;
            SELECT sale_detail_id, sale_id, product_id, amount, price INTO #d
            FROM SUC_' + @suc + N'.Sucursal' + @suc + N'.dbo.sale_detail;
            BEGIN TRANSACTION;
              INSERT dbo.rep_sale (sale_id, store_id, customer_id, user_id, sale_when)
              SELECT s.sale_id, s.store_id, s.customer_id, s.user_id, s.sale_when FROM #s s
              WHERE NOT EXISTS (SELECT 1 FROM dbo.rep_sale r WHERE r.sale_id = s.sale_id);
              SET @v = @@ROWCOUNT;
              INSERT dbo.rep_sale_detail (sale_detail_id, sale_id, product_id, amount, price)
              SELECT d.sale_detail_id, d.sale_id, d.product_id, d.amount, d.price FROM #d d
              WHERE NOT EXISTS (SELECT 1 FROM dbo.rep_sale_detail r WHERE r.sale_detail_id = d.sale_detail_id);
              SET @d = @@ROWCOUNT;
            COMMIT;';
            EXEC sp_executesql @sql, N'@v INT OUTPUT, @d INT OUTPUT', @v OUTPUT, @d OUTPUT;
            SET @msg = CONCAT(N'OK: ', @v, N' ventas y ', @d, N' partidas nuevas');
        END TRY
        BEGIN CATCH
            IF @@TRANCOUNT > 0 ROLLBACK;
            SET @msg = LEFT(CONCAT(N'ERROR ', ERROR_NUMBER(), N': ', ERROR_MESSAGE()), 400);
        END CATCH
        INSERT dbo.rep_bitacora (sucursal, resultado) VALUES (@suc, @msg);
        SELECT @suc AS sucursal, @msg AS resultado;
        FETCH c INTO @suc;
    END
    CLOSE c; DEALLOCATE c;
END
GO
/* Reporte consolidado desde las copias locales (disponible sin conexión) */
CREATE OR ALTER VIEW dbo.v_reporte_ventas_local AS
SELECT st.code AS sucursal, CAST(s.sale_when AS DATE) AS dia,
       COUNT(DISTINCT s.sale_id) AS ventas, SUM(d.amount) AS unidades, SUM(d.amount * d.price) AS importe
FROM dbo.rep_sale s
JOIN dbo.rep_sale_detail d ON d.sale_id = s.sale_id
JOIN dbo.store st ON st.store_id = s.store_id
GROUP BY st.code, CAST(s.sale_when AS DATE);
GO
