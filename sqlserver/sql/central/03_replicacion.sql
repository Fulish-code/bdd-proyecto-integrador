/* NODO 1 · Instancia 1: PUBLISHER (central)
   Replicación transaccional del catálogo maestro hacia las sucursales.
   Variables sqlcmd: SA_PASS, DIST_PASS, DISTRIBUTOR, SUB_A, SUB_B
     DISTRIBUTOR = @@SERVERNAME de la instancia distribuidora
     SUB_A / SUB_B = nombre de servidor de cada suscriptor (sucursala / sucursalb
     en la simulación; en los equipos reales, su @@SERVERNAME).
   Requiere haber ejecutado antes distribuidor/01_distribuidor.sql. */
USE master;
GO
-- 1. Indicar al publicador cuál es su distribuidor remoto
EXEC sp_adddistributor @distributor = N'$(DISTRIBUTOR)', @password = N'$(DIST_PASS)';
GO
-- 2. Habilitar la base para publicación transaccional
EXEC sp_replicationdboption @dbname = N'CadenaCentral', @optname = N'publish', @value = N'true';
GO
USE CadenaCentral;
GO
-- 3. Agente lector del log (corre en el distribuidor y se conecta a central)
EXEC sp_addlogreader_agent @job_login = NULL, @job_password = NULL,
     @publisher_security_mode = 0, @publisher_login = N'sa', @publisher_password = N'$(SA_PASS)';
GO
-- 4. Publicación
EXEC sp_addpublication @publication = N'pub_catalogo',
     @description = N'Catálogo maestro: proveedores, sucursales, productos y datos generales de clientes',
     @repl_freq = N'continuous', @status = N'active', @sync_method = N'concurrent',
     @allow_push = N'true', @allow_pull = N'false', @independent_agent = N'true',
     @immediate_sync = N'true', @retention = 0;
EXEC sp_addpublication_snapshot @publication = N'pub_catalogo',
     @frequency_type = 1,                -- una vez (instantánea inicial)
     @job_login = NULL, @job_password = NULL,
     @publisher_security_mode = 0, @publisher_login = N'sa', @publisher_password = N'$(SA_PASS)';
GO
/* 5. Artículos. Las tablas ya existen en las sucursales (las crea
      sucursal/01_esquema.sql con sus triggers de solo lectura), por eso:
        @pre_creation_cmd = 'delete'  -> no las borra, solo vacía sus filas
        @schema_option    = 0x02      -> solo genera los procedimientos sp_MSins/upd/del
      El orden importa: primero los padres (supplier) y luego los hijos (product). */
EXEC sp_addarticle @publication = N'pub_catalogo', @article = N'supplier', @source_object = N'supplier',
     @type = N'logbased', @pre_creation_cmd = N'delete', @schema_option = 0x02;
EXEC sp_addarticle @publication = N'pub_catalogo', @article = N'store', @source_object = N'store',
     @type = N'logbased', @pre_creation_cmd = N'delete', @schema_option = 0x02;
EXEC sp_addarticle @publication = N'pub_catalogo', @article = N'product', @source_object = N'product',
     @type = N'logbased', @pre_creation_cmd = N'delete', @schema_option = 0x02;
EXEC sp_addarticle @publication = N'pub_catalogo', @article = N'customer_general', @source_object = N'customer_general',
     @type = N'logbased', @pre_creation_cmd = N'delete', @schema_option = 0x02;
GO
-- 6. Suscripciones PUSH: el agente de distribución corre en el distribuidor
EXEC sp_addsubscription @publication = N'pub_catalogo', @subscriber = N'$(SUB_A)',
     @destination_db = N'SucursalA', @subscription_type = N'Push', @sync_type = N'automatic',
     @article = N'all', @update_mode = N'read only', @subscriber_type = 0;
EXEC sp_addpushsubscription_agent @publication = N'pub_catalogo', @subscriber = N'$(SUB_A)',
     @subscriber_db = N'SucursalA', @job_login = NULL, @job_password = NULL,
     @subscriber_security_mode = 0, @subscriber_login = N'sa', @subscriber_password = N'$(SA_PASS)',
     @frequency_type = 64;               -- continuo
EXEC sp_addsubscription @publication = N'pub_catalogo', @subscriber = N'$(SUB_B)',
     @destination_db = N'SucursalB', @subscription_type = N'Push', @sync_type = N'automatic',
     @article = N'all', @update_mode = N'read only', @subscriber_type = 0;
EXEC sp_addpushsubscription_agent @publication = N'pub_catalogo', @subscriber = N'$(SUB_B)',
     @subscriber_db = N'SucursalB', @job_login = NULL, @job_password = NULL,
     @subscriber_security_mode = 0, @subscriber_login = N'sa', @subscriber_password = N'$(SA_PASS)',
     @frequency_type = 64;
GO
-- 7. Generar la instantánea inicial
EXEC sp_startpublication_snapshot @publication = N'pub_catalogo';
GO
