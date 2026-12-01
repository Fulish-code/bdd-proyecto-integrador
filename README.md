# Proyecto Integrador · Bases de Datos Distribuidas

Base de datos distribuida para una cadena de sucursales con **PostgreSQL 18**:

- **Central** — Publisher (catálogo maestro) y Distributor en dos instancias de la misma máquina.
- **Sucursal A y Sucursal B** — suscriptores; cada una es dueña de sus ventas, inventario y usuarios.

Incluye fragmentación horizontal (y derivada), vertical y mixta; replicación lógica en cascada
Central → Distribuidor → Sucursales; consultas distribuidas con `postgres_fdw` y particiones remotas;
una transacción de venta segura ante concurrencia; y pruebas de partición de red y recuperación.

```bash
infra/instalar.sh          # crea los 4 nodos en contenedores (podman), replica y carga datos
pruebas/ejecutar.sh        # matriz de pruebas P-01 … P-09 → evidencias/
```

> **Versión SQL Server.** La carpeta [`sqlserver/`](sqlserver/README.md) tiene la misma solución con la
> arquitectura exacta del enunciado (Publisher y Distributor en dos instancias de SQL Server 2022, suscriptores
> push, servidores vinculados, SSMS) e instaladores para **Windows** y **Linux** que instalan sus dependencias.

| Carpeta | Contenido |
|---|---|
| [`docs/REPORTE_TECNICO.md`](docs/REPORTE_TECNICO.md) | Reporte técnico completo (diseño, pruebas, CAP, conclusiones) |
| [`docs/AVANCE_1.md`](docs/AVANCE_1.md) | Entregables del primer avance |
| [`docs/DESPLIEGUE.md`](docs/DESPLIEGUE.md) | Instalación en tres equipos físicos |
| `sql/comun`, `sql/central`, `sql/distribuidor`, `sql/sucursal` | Scripts por nodo, numerados en orden |
| `infra/` | Levantar instancias, instalar todo, ejecutar SQL |
| `pruebas/`, `evidencias/` | Pruebas automatizadas y su salida |

Conexión: `localhost:5441` central · `5442` distribuidor · `5443` sucursal A · `5444` sucursal B (usuario `postgres`,
contraseñas de laboratorio en `infra/config.env`).

---
Desarrollado con ayuda de Claude (Anthropic).
