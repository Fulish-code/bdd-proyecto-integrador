/* Borra la base de una sucursal (para reinstalar). Variable sqlcmd: SUC = A | B */
USE master;
SET NOCOUNT ON;
IF DB_ID('Sucursal$(SUC)') IS NOT NULL
BEGIN
    BEGIN TRY EXEC sp_removedbreplication @dbname = N'Sucursal$(SUC)', @type = N'tran'; END TRY BEGIN CATCH PRINT ERROR_MESSAGE(); END CATCH
    ALTER DATABASE [Sucursal$(SUC)] SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
    DROP DATABASE [Sucursal$(SUC)];
END
PRINT 'Sucursal $(SUC) limpia';
