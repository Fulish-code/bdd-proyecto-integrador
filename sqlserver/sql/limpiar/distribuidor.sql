/* Deshace la configuración del DISTRIBUIDOR (para reinstalar). No falla si algo no existe. */
USE master;
SET NOCOUNT ON;
IF EXISTS (SELECT 1 FROM sys.servers WHERE is_distributor = 1)
BEGIN
    -- detener los trabajos de replicación antes de borrar
    DECLARE @j SYSNAME;
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR
        SELECT j.name FROM msdb.dbo.sysjobs j JOIN msdb.dbo.syscategories k ON k.category_id = j.category_id
        WHERE k.name LIKE 'REPL-%';
    OPEN c; FETCH c INTO @j;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        BEGIN TRY EXEC msdb.dbo.sp_stop_job @job_name = @j; END TRY BEGIN CATCH END CATCH
        FETCH c INTO @j;
    END
    CLOSE c; DEALLOCATE c;
    WAITFOR DELAY '00:00:03';
    BEGIN TRY EXEC sp_dropdistributor @no_checks = 1; END TRY BEGIN CATCH PRINT ERROR_MESSAGE(); END CATCH
END
IF DB_ID('distribution') IS NOT NULL
BEGIN
    ALTER DATABASE distribution SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
    DROP DATABASE distribution;
END
IF EXISTS (SELECT 1 FROM msdb.dbo.MSagent_profiles WHERE profile_name = N'BDD distribucion')
BEGIN
    DECLARE @p INT = (SELECT profile_id FROM msdb.dbo.MSagent_profiles WHERE profile_name = N'BDD distribucion');
    BEGIN TRY EXEC sp_drop_agent_profile @profile_id = @p; END TRY BEGIN CATCH PRINT ERROR_MESSAGE(); END CATCH
END
PRINT 'Distribuidor limpio';
