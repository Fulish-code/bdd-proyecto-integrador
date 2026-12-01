/* NODO 1 · CENTRAL (Instancia 1: Publisher) — publicación del catálogo maestro
   Uso: psql -U postgres -d cadena_central -v REPL_PASS='…' -f sql/central/03_publicacion.sql
   Requiere wal_level = logical (ver infra/levantar.sh). */
\set ON_ERROR_STOP on
SHOW wal_level;

-- Rol que usan las suscripciones para leer el flujo de cambios
CREATE ROLE replicador WITH LOGIN REPLICATION PASSWORD :'REPL_PASS';
GRANT SELECT ON supplier, store, product, customer_general TO replicador;

/* Publicación: qué tablas y qué operaciones se envían.
   customer_general es el fragmento vertical "general": las columnas de contacto
   (customer_contact) nunca salen de Central. */
CREATE PUBLICATION pub_catalogo
    FOR TABLE supplier, store, product, customer_general
    WITH (publish = 'insert, update, delete, truncate');

SELECT * FROM pg_publication_tables WHERE pubname = 'pub_catalogo';
