/* NODOS 2 y 3 · SUCURSAL — suscripción al catálogo desde el distribuidor
   Uso: psql -U postgres -d sucursal_a -v DIST_HOST=<IP del Nodo 1> -v DIST_PORT=5442 \
             -v REPL_PASS='…' -f sql/sucursal/04_suscripcion.sql
   En PostgreSQL las suscripciones son siempre tipo "pull": el suscriptor se
   conecta al distribuidor (equivalente a una suscripción de extracción). */
\set ON_ERROR_STOP on
SELECT 'sub_catalogo_' || lower(code) AS subname FROM local_node \gset
\set CONN 'host=' :DIST_HOST ' port=' :DIST_PORT ' dbname=distribucion user=replicador password=' :REPL_PASS ' connect_timeout=5'
CREATE SUBSCRIPTION :subname CONNECTION :'CONN' PUBLICATION pub_distribucion
    WITH (copy_data = true);
SELECT subname, subenabled FROM pg_subscription;
