/* Deshace la instalación en el PUBLISHER (para reinstalar). No falla si algo no existe. */
USE master;
SET NOCOUNT ON;
IF DB_ID('CadenaCentral') IS NOT NULL
BEGIN
    BEGIN TRY
        EXEC CadenaCentral.dbo.sp_dropsubscription @publication = N'all', @article = N'all', @subscriber = N'all', @ignore_distributor = 1;
    END TRY BEGIN CATCH PRINT ERROR_MESSAGE(); END CATCH
    BEGIN TRY EXEC CadenaCentral.dbo.sp_droppublication @publication = N'all', @ignore_distributor = 1; END TRY BEGIN CATCH PRINT ERROR_MESSAGE(); END CATCH
    BEGIN TRY EXEC sp_removedbreplication @dbname = N'CadenaCentral'; END TRY BEGIN CATCH PRINT ERROR_MESSAGE(); END CATCH
    BEGIN TRY EXEC sp_replicationdboption @dbname = N'CadenaCentral', @optname = N'publish', @value = N'false', @ignore_distributor = 1; END TRY BEGIN CATCH PRINT ERROR_MESSAGE(); END CATCH
    ALTER DATABASE CadenaCentral SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
    DROP DATABASE CadenaCentral;
END
IF EXISTS (SELECT 1 FROM sys.servers WHERE name = 'SUC_A') EXEC sp_dropserver 'SUC_A', 'droplogins';
IF EXISTS (SELECT 1 FROM sys.servers WHERE name = 'SUC_B') EXEC sp_dropserver 'SUC_B', 'droplogins';
IF EXISTS (SELECT 1 FROM sys.servers WHERE is_distributor = 1)
    BEGIN TRY EXEC sp_dropdistributor @no_checks = 1, @ignore_distributor = 1; END TRY BEGIN CATCH PRINT ERROR_MESSAGE(); END CATCH
PRINT 'Central limpio';
