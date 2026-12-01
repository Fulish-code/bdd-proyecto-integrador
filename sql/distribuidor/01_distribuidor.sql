/* NODO 1 · Instancia 2: DISTRIBUIDOR — base distribucion
   PostgreSQL no tiene un rol "Distributor" como SQL Server; se implementa
   como replicación lógica EN CASCADA:
       central (pub_catalogo) ──► distribuidor (sub_central)
       distribuidor (pub_distribucion) ──► sucursal_a, sucursal_b
   El distribuidor guarda una copia del catálogo y mantiene un slot de
   replicación por sucursal: ahí se acumulan los cambios pendientes de una
   sucursal desconectada (equivalente a la base "distribution").
   Uso: psql -U postgres -d postgres -v CENTRAL_HOST=central -v CENTRAL_PORT=5432 \
             -v REPL_PASS='…' -f sql/distribuidor/01_distribuidor.sql */
\set ON_ERROR_STOP on
CREATE DATABASE distribucion;
\connect distribucion

\ir ../comun/01_catalogo.sql

CREATE ROLE replicador WITH LOGIN REPLICATION PASSWORD :'REPL_PASS';
GRANT SELECT ON supplier, store, product, customer_general TO replicador;

-- 1. Suscribirse al publicador (copia inicial + cambios continuos)
\set CONN 'host=' :CENTRAL_HOST ' port=' :CENTRAL_PORT ' dbname=cadena_central user=replicador password=' :REPL_PASS ' connect_timeout=5'
CREATE SUBSCRIPTION sub_central CONNECTION :'CONN' PUBLICATION pub_catalogo
    WITH (copy_data = true, origin = any);

-- 2. Re-publicar hacia las sucursales
CREATE PUBLICATION pub_distribucion
    FOR TABLE supplier, store, product, customer_general;

SELECT subname, subenabled FROM pg_subscription;
