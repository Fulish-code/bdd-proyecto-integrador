/* NODO 1 · Instancia 2: DISTRIBUIDOR (distribuidor remoto del Publisher "central")
   Variables sqlcmd: SA_PASS, DIST_PASS
   Aquí viven la base "distribution", la carpeta de instantáneas y los
   agentes de Snapshot, Log Reader y Distribución (suscripciones push). */
USE master;
GO
-- 1. Declararse a sí mismo como distribuidor
EXEC sp_adddistributor @distributor = @@SERVERNAME, @password = N'$(DIST_PASS)';
GO
-- 2. Base de distribución (guarda los comandos pendientes de entregar)
EXEC sp_adddistributiondb @database = N'distribution',
     @min_distretention = 0, @max_distretention = 72,   -- horas que se conservan comandos
     @history_retention = 48, @security_mode = 1;
GO
-- Llave maestra para cifrar las contraseñas de los agentes (lo pide SQL Server 2022)
USE distribution;
IF NOT EXISTS (SELECT 1 FROM sys.symmetric_keys WHERE name = '##MS_DatabaseMasterKey##')
    CREATE MASTER KEY ENCRYPTION BY PASSWORD = N'$(DIST_PASS)';
USE master;
GO
-- 3. Autorizar al publicador "central" a usar este distribuidor
EXEC sp_adddistpublisher @publisher = N'central', @distribution_db = N'distribution',
     @security_mode = 0, @login = N'sa', @password = N'$(SA_PASS)',
     @working_directory = N'/var/opt/mssql/ReplData', @publisher_type = N'MSSQLSERVER';
GO
SELECT name, is_distributor FROM sys.servers WHERE name = 'repl_distributor';
EXEC sp_helpdistpublisher;
GO
