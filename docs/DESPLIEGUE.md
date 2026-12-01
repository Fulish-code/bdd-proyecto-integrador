# Despliegue en los tres equipos físicos

En desarrollo los cuatro servidores corren en la máquina principal (`infra/instalar.sh`). Para la
demostración con tres computadoras se ejecutan **los mismos scripts** en cada equipo; solo cambian las
direcciones.

| Equipo | Qué corre | Puerto que debe aceptar conexiones |
|---|---|---|
| Nodo 1 (máquina principal) | contenedores `central` y `distribuidor` | 5442 (distribuidor) desde las sucursales |
| Nodo 2 | PostgreSQL 18 con la base `sucursal_a` | 5432 desde el Nodo 1 |
| Nodo 3 | PostgreSQL 18 con la base `sucursal_b` | 5432 desde el Nodo 1 |

Las sucursales pueden instalar PostgreSQL 18 de forma nativa (instalador de Windows, paquete de Linux) o
usar el contenedor con `infra/levantar.sh sucursala`. Ejemplo con IPs `192.168.1.10` (Nodo 1),
`192.168.1.20` (A) y `192.168.1.30` (B).

## 1. Sucursales (Nodos 2 y 3)

1. Aceptar conexiones de red: en `postgresql.conf` → `listen_addresses = '*'`; en `pg_hba.conf` añadir
   `host  sucursal_a  central_lector  192.168.1.10/32  scram-sha-256` (en B, `sucursal_b`). Reiniciar.
2. Abrir el puerto 5432 en el firewall (Windows: *Firewall de Windows → Reglas de entrada → Puerto TCP 5432*).
3. Crear la base y las funciones (desde la carpeta del repositorio):
   ```bash
   psql -U postgres -d postgres   -v SUC=a -f sql/sucursal/01_esquema.sql
   psql -U postgres -d sucursal_a -v FDW_PASS='Fdw#Proyecto2026' -f sql/sucursal/02_funciones.sql
   ```

## 2. Nodo 1 (máquina principal)

```bash
infra/levantar.sh                                   # central + distribuidor
S=infra/sql.sh
$S central postgres sql/central/01_esquema.sql
$S central cadena_central sql/central/02_datos.sql
$S central cadena_central sql/central/03_publicacion.sql "REPL_PASS=Repl#Proyecto2026"
$S distribuidor postgres sql/distribuidor/01_distribuidor.sql \
   CENTRAL_HOST=central CENTRAL_PORT=5432 "REPL_PASS=Repl#Proyecto2026"
```

Abrir el puerto 5442 del Nodo 1 en su firewall para las sucursales.

## 3. Suscribir cada sucursal al distribuidor

```bash
psql -U postgres -d sucursal_a -v DIST_HOST=192.168.1.10 -v DIST_PORT=5442 \
     -v REPL_PASS='Repl#Proyecto2026' -f sql/sucursal/04_suscripcion.sql
# esperar a que llegue el catálogo:  SELECT count(*) FROM product;   -> 20
psql -U postgres -d sucursal_a -f sql/sucursal/03_datos.sql
```

(En B: `sucursal_b`.)

## 4. Consultas distribuidas desde Central

```bash
infra/sql.sh central cadena_central sql/central/04_consultas_distribuidas.sql \
   A_HOST=192.168.1.20 A_PORT=5432 B_HOST=192.168.1.30 B_PORT=5432 "FDW_PASS=Fdw#Proyecto2026"
infra/sql.sh central cadena_central -c "SELECT * FROM consolidar_ventas()"
```

## 5. Pruebas en físico

Las consultas de `pruebas/ejecutar.sh` son las mismas. Para P-07 se desconecta el cable o el Wi-Fi del
equipo de la Sucursal B (en lugar de `podman network disconnect`) y para P-08 se vuelve a conectar.

## Problemas frecuentes

| Síntoma | Causa |
|---|---|
| `could not connect to server "suc_a"` | Firewall o `listen_addresses`/`pg_hba.conf` de la sucursal |
| La suscripción se crea pero no llegan datos | La sucursal no alcanza el puerto 5442 del Nodo 1; revisar `pg_stat_subscription` y el log |
| `logical decoding requires wal_level >= logical` | Central/distribuidor sin `-c wal_level=logical` (lo pone `infra/levantar.sh`) |
