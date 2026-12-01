# Versión SQL Server (como la pide el enunciado)

Misma base de datos distribuida que la versión PostgreSQL de la raíz del repositorio, implementada con la
arquitectura del documento del proyecto:

- **Nodo 1**: instancia `CENTRAL` (**Publisher**) e instancia `DISTRIBUIDOR` (**Distributor**) en la misma PC.
- **Nodo 2 / Nodo 3**: **suscriptores** de la Sucursal A y la Sucursal B.
- Replicación **transaccional** del catálogo con suscripciones **push**, servidores vinculados para las
  consultas consolidadas y SSMS como interfaz.

Reporte técnico: [`docs/REPORTE_TECNICO.md`](docs/REPORTE_TECNICO.md).

## Instalar en Windows

Requisitos: Windows 10/11 o Server de 64 bits, permisos de administrador, internet y ~8 GB libres.
El script instala lo que falte: **SQL Server 2022 Developer** (descarga desatendida), **sqlcmd**, y con
`-ConSSMS` también SQL Server Management Studio.

```powershell
cd sqlserver\windows
.\instalar.cmd -Modo Simulacion            # las 4 instancias en esta PC + pruebas + PDF
```

Con tres equipos:

```powershell
.\instalar.cmd -Modo Sucursal -Sucursal A  # en el equipo de la Sucursal A (y B en el suyo)
.\instalar.cmd -Modo Nodo1 -IpSucursalA 192.168.1.20 -IpSucursalB 192.168.1.30   # en la máquina principal
.\pruebas.cmd                               # repetir la matriz de pruebas
```

| Opción | Efecto |
|---|---|
| `-Reinstalar` | Borra bases y replicación existentes y empieza de cero |
| `-SinPruebas` / `-SinPdf` | Omite las pruebas o el PDF |
| `-ConSSMS` | Instala también SQL Server Management Studio |

Las instancias quedan con puertos fijos (`config.psd1`): CENTRAL 14330, DISTRIBUIDOR 14331, SUCURSALA 14332,
SUCURSALB 14333; en un equipo de sucursal, 1433. En SSMS: servidor `127.0.0.1,14330`, autenticación de SQL
Server, usuario `sa`.

## Instalar en Linux

Requisitos: x86_64 y ~6 GB de RAM libres. El script instala **podman** si no hay podman ni docker.

```bash
cd sqlserver
linux/instalar.sh                 # las 4 instancias en contenedores + pruebas + PDF
linux/pruebas.sh                  # repetir las pruebas (o: linux/pruebas.sh P-06 P-07)
```

Con tres equipos: `linux/instalar-sucursal.sh A` en cada sucursal y en la máquina principal
`IP_SUCURSAL_A=… IP_SUCURSAL_B=… SUB_A=<nombre A> SUB_B=<nombre B> linux/instalar.sh`.

Conexión: `localhost,1433` (central), `1434` (distribuidor), `14331` y `14332` (sucursales), usuario `sa`.

## Qué hacen los instaladores para no fallar

- Verifican sistema operativo, arquitectura, permisos, memoria, disco y puertos antes de empezar.
- Instalan las dependencias que falten y comprueban que quedaron en el PATH.
- Reintentan descargas e instalaciones; esperan a que cada servicio responda antes de usarlo.
- Cada script SQL se ejecuta con `sqlcmd -b`: el primer error detiene la instalación con el archivo y el servidor que falló.
- Detectan lo que ya está hecho (bases, distribuidor, publicación) y no lo repiten: se pueden volver a ejecutar.
- Guardan un registro completo (`%TEMP%\bdd-instalar-*.log` en Windows).
- Las pruebas de corte de red siempre restablecen la conexión, aunque se interrumpan.

## Estructura

| Carpeta | Contenido |
|---|---|
| `sql/` | Scripts por nodo (`central`, `distribuidor`, `sucursal`) y `limpiar/` para reinstalar |
| `pruebas/` | Matriz P-01 … P-09 en formato `.pasos` (ver `pruebas/LEEME.md`) |
| `evidencias/` | Resultado de la última ejecución de las pruebas |
| `windows/` | `Instalar.ps1`, `Ejecutar-Pruebas.ps1`, `Comun.psm1`, `config.psd1` y los `.cmd` |
| `linux/` | `instalar.sh`, `instalar-sucursal.sh`, `pruebas.sh`, `lib.sh`, `config.env` |
| `docs/` | Reporte técnico |
