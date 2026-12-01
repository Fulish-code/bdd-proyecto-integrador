/* NODO 1 · Instancia 2: DISTRIBUIDOR (distribuidor remoto del Publisher "central")
   Variables sqlcmd: SA_PASS, DIST_PASS, PUBLISHER (nombre @@SERVERNAME del publicador),
                     SNAPSHOT_DIR (carpeta de instantáneas en el distribuidor)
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
EXEC sp_adddistpublisher @publisher = N'$(PUBLISHER)', @distribution_db = N'distribution',
     @security_mode = 0, @login = N'sa', @password = N'$(SA_PASS)',
     @working_directory = N'$(SNAPSHOT_DIR)', @publisher_type = N'MSSQLSERVER';
GO
/* 4. Perfil del agente de distribución: si la conexión con un suscriptor se
      corta sin aviso (cable desconectado), el agente detecta la conexión muerta
      a los 60 s en lugar de esperar el valor por omisión de 1800 s, y vuelve a
      intentar. Se marca como perfil por omisión para los agentes nuevos. */
USE msdb;
DECLARE @perfil INT;
SELECT @perfil = profile_id FROM msdb.dbo.MSagent_profiles WHERE profile_name = N'BDD distribucion';
IF @perfil IS NULL
BEGIN
    EXEC sp_add_agent_profile @profile_id = @perfil OUTPUT, @profile_name = N'BDD distribucion',
         @agent_type = 3, @profile_type = 1, @description = N'Timeouts cortos para detectar particiones de red', @default = 1;
    EXEC sp_add_agent_parameter @profile_id = @perfil, @parameter_name = N'QueryTimeout', @parameter_value = N'60';
    EXEC sp_add_agent_parameter @profile_id = @perfil, @parameter_name = N'LoginTimeout', @parameter_value = N'15';
END
USE master;
GO
SELECT name, is_distributor FROM sys.servers WHERE name = 'repl_distributor';
EXEC sp_helpdistpublisher;
GO
