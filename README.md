# Proyecto Integrador · Bases de Datos Distribuidas

Base de datos distribuida para una cadena de sucursales con SQL Server 2022:
Central (Publisher + Distributor en dos instancias) y Sucursales A y B (suscriptores).

- `infra/` — levantar instancias (podman), instalar todo desde cero, ejecutar SQL.
- `sql/central`, `sql/distribuidor`, `sql/sucursal` — scripts por nodo, en orden.
- `pruebas/ejecutar.sh` — matriz de pruebas P-01 … P-09; resultados en `evidencias/`.

```bash
infra/instalar.sh          # crea los 4 nodos (simulación local) con datos
pruebas/ejecutar.sh        # corre todas las pruebas
```

---
Desarrollado con ayuda de Claude (Anthropic).
