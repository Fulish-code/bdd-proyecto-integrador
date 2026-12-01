# Reporte técnico — Base de datos distribuida para una cadena de sucursales (SQL Server)

| | |
|---|---|
| **Asignatura** | Bases de Datos Distribuidas — Ingeniería de Software |
| **Proyecto** | Proyecto Integrador |
| **Integrantes** | _(completar)_ |
| **Grupo** | _(completar)_ |
| **Fecha** | 30 de noviembre de 2026 |
| **Tecnología** | SQL Server 2022 Developer: replicación transaccional, servidores vinculados, SSMS |

---

## 1. Resumen del problema y objetivos

Una cadena comercial registra todas sus operaciones en un servidor central. Al crecer, ese servidor
concentra la carga, mezcla consultas operativas con reportes y deja a las sucursales sin servicio cuando
falla la conexión con la oficina central.

La solución distribuye los datos en tres nodos físicos, con la arquitectura que pide el enunciado:

- **Nodo 1 (Central)**: una instancia de SQL Server como **Publisher** y otra instancia en la misma
  computadora como **Distributor**. Central es dueña del catálogo maestro y lo replica a las sucursales.
- **Nodo 2 y Nodo 3**: **suscriptores** de la Sucursal A y la Sucursal B. Cada sucursal guarda y procesa
  sus propias ventas, existencias, usuarios y reabastos, sin depender de nadie.
- Central consolida las ventas de ambas sucursales mediante **servidores vinculados** y una copia local
  para reportes.

**Objetivo general.** Diseñar e implementar la base de datos distribuida aplicando fragmentación,
replicación, procesamiento de consultas distribuidas y control de transacciones, y evaluar su
consistencia, disponibilidad y comportamiento ante fallos.

**Objetivos específicos** (todos cubiertos; ver la matriz de pruebas, sección 9): modelo de datos y
arquitectura de nodos · fragmentación horizontal, vertical y mixta · replicación comprobada con cambios
reales · consultas locales y consolidadas · transacción de venta y pruebas de concurrencia · simulación
de una interrupción de comunicación y su recuperación · documentación y scripts reproducibles.

## 2. Requerimientos y alcance

### 2.1 Requerimientos funcionales

| ID | Requerimiento | Implementación |
|---|---|---|
| RF-01 | Administrar sucursales, productos, clientes, ventas, detalle e inventario | Tablas del modelo (sección 4) y procedimientos `sp_registrar_venta`, `sp_registrar_devolucion`, `sp_reabastecer`, `sp_crear_usuario` |
| RF-02 | Registrar una venta y actualizar el inventario en una transacción coherente | `sp_registrar_venta` en cada sucursal (P-01, P-02, P-09) |
| RF-03 | Distribuir horizontalmente ventas e inventario por sucursal | `sale`, `sale_detail`, `stock`, `sale_return`, `resupply`, `user_account` por `store_id` (sección 5.1) |
| RF-04 | Fragmentación vertical con clave común | `customer` → `customer_general` + `customer_contact` (sección 5.2, P-05) |
| RF-05 | Fragmentación mixta | `stock` → `balance` en cada sucursal + `stock_plan` en Central (sección 5.3, P-05) |
| RF-06 | Replicación entre nodos del catálogo | Publicación transaccional `pub_catalogo` con distribuidor remoto (sección 6, P-04) |
| RF-07 | Consultar y consolidar las ventas de ambas sucursales | `v_sale`, `v_reporte_ventas`, `sp_consolidar_ventas` (sección 7, P-03) |
| RF-08 | Operaciones concurrentes sobre las mismas existencias | P-06 (tres casos) |
| RF-09 | Simular una interrupción de comunicación | P-07 |
| RF-10 | Comprobar integridad y documentar la recuperación | P-08 |

### 2.2 Requerimientos técnicos

| Requerimiento | Cómo se cumple |
|---|---|
| Claves primarias, foráneas y restricciones | Todas las tablas tienen PK; FK dentro de cada nodo; `CHECK` de cantidades, precios, existencias no negativas, RFC, correo y predicados de fragmentación |
| Evitar colisiones de identificadores entre sucursales | Todas las PK son `UNIQUEIDENTIFIER` generados con `NEWSEQUENTIALID()`/`NEWID()` en cada nodo, sin coordinación: no chocan al consolidar. Con `IDENTITY` cada sucursal generaría 1, 2, 3… y las ventas de A y B tendrían los mismos números. `NEWSEQUENTIALID()` además evita la fragmentación del índice agrupado |
| Documentar predicados, reconstrucción y replicación | Secciones 5 y 6 |
| Datos de prueba suficientes | 5 proveedores, 20 productos, 15 clientes, 2 sucursales, 3 usuarios y 30 ventas por sucursal, existencias iniciales registradas como reabastos |
| Separar operaciones locales de las que dependen de otros nodos | Tabla de la sección 7.3 |
| Scripts ordenados y reproducibles | Scripts SQL numerados por nodo y scripts de instalación para Windows (`windows/Instalar.ps1`) y Linux (`linux/instalar.sh`) que instalan dependencias, crean todo y ejecutan las pruebas |

### 2.3 Alcance y fuera de alcance

Dentro: tres nodos (Central con dos instancias, Sucursal A, Sucursal B), modelo relacional completo, los
tres tipos de fragmentación, replicación transaccional probada con cambios reales, consultas
distribuidas, transacciones, concurrencia y análisis de una partición de red.

Fuera: interfaz gráfica (las operaciones se ejecutan desde SSMS o `sqlcmd`), nube, alta disponibilidad
automática, pagos o facturación, pruebas de carga a escala.

## 3. Arquitectura y descripción de los nodos

```mermaid
flowchart LR
  subgraph N1["Nodo 1 · Central (máquina principal)"]
    C[("Instancia 1 · Publisher<br/>CENTRAL<br/>CadenaCentral")]
    D[("Instancia 2 · Distributor<br/>DISTRIBUIDOR<br/>distribution + ReplData")]
  end
  subgraph N2["Nodo 2 · Sucursal A"]
    A[("Suscriptor A<br/>SucursalA")]
  end
  subgraph N3["Nodo 3 · Sucursal B"]
    B[("Suscriptor B<br/>SucursalB")]
  end
  C -- "Log Reader Agent<br/>lee el log de pub_catalogo" --> D
  D -- "Distribution Agent (push)" --> A
  D -- "Distribution Agent (push)" --> B
  C -. "servidor vinculado SUC_A<br/>consultas en vivo" .-> A
  C -. "servidor vinculado SUC_B<br/>consultas en vivo" .-> B
```

| Nodo | Instancia · base | Rol | Responsabilidad | Datos |
|---|---|---|---|---|
| Central | `CENTRAL` · `CadenaCentral` | Publisher | Administración del catálogo y análisis consolidado | Catálogo maestro (`supplier`, `store`, `product`, `customer_general`), `customer_contact`, `stock_plan`, copias de reporte `rep_sale`, `rep_sale_detail`, bitácora |
| Central | `DISTRIBUIDOR` · `distribution` | Distributor (remoto respecto del Publisher) | Guardar los comandos replicados, la instantánea y ejecutar los agentes | Comandos pendientes por suscriptor, historial de agentes, carpeta de instantáneas |
| Sucursal A | instancia de A · `SucursalA` | Suscriptor | Registrar y consultar operaciones locales | Catálogo replicado (solo lectura) + ventas, detalle, devoluciones, existencias, reabastos y usuarios de A |
| Sucursal B | instancia de B · `SucursalB` | Suscriptor | Igual que A | Igual que A, para B |

**Configuración real y separación lógica vs. física.** Publisher y Distributor son dos instancias de SQL
Server independientes (servicios, puertos, bases de sistema y Agente propios) en la misma computadora:
es una **separación lógica**; si esa computadora falla, fallan ambas. Las sucursales son equipos distintos:
**distribución física**. Los scripts permiten tres configuraciones con los mismos archivos SQL:

| Configuración | Uso | Cómo se aísla una sucursal en P-07 |
|---|---|---|
| Windows, modo `Simulacion` | Las 4 instancias en una PC (desarrollo) | Se detiene el punto de conexión TCP de la instancia de B |
| Windows/Linux, modo físico (`Nodo1` + `Sucursal`) | Presentación con tres equipos | Se desconecta el cable / Wi-Fi del equipo de B |
| Linux, simulación con contenedores | Pruebas automatizadas (evidencias de este reporte) | Se desconecta el contenedor de B de la red virtual |

Las evidencias de la sección 9 se obtuvieron con la tercera configuración: cuatro instancias de SQL Server
2022 en contenedores, cada una con su propio nombre de servidor y unidas por una red virtual.

**Conectividad necesaria.**

| Origen → destino | Para qué | Puerto |
|---|---|---|
| Distribuidor → Central | Log Reader Agent y Snapshot Agent leen la publicación | TCP de `CENTRAL` |
| Central → Distribuidor | El Publisher registra su distribuidor remoto | TCP de `DISTRIBUIDOR` |
| Distribuidor → Sucursal A/B | Distribution Agent (suscripción **push**) | 1433 de cada sucursal |
| Central → Sucursal A/B | Servidores vinculados | 1433 de cada sucursal |

Con suscripciones push las sucursales no inician ninguna conexión: basta con que acepten conexiones del
Nodo 1. La replicación exige referirse a cada servidor por su nombre real (`@@SERVERNAME`), no por IP; por
eso el instalador registra el nombre de cada sucursal en el archivo `hosts` del Nodo 1.

## 4. Modelo de datos y reglas de integridad

### 4.1 Modelo entidad-relación

```mermaid
erDiagram
  supplier ||--o{ product : surte
  supplier ||--o{ resupply : entrega
  store ||--o{ stock : tiene
  store ||--o{ sale : registra
  store ||--o{ user_account : emplea
  store ||--o{ resupply : recibe
  product ||--o{ stock : "existencia de"
  product ||--o{ sale_detail : "vendido en"
  product ||--o{ resupply : "reabastecido"
  customer ||--o{ sale : compra
  user_account ||--o{ sale : captura
  user_account ||--o{ sale_return : captura
  sale ||--|{ sale_detail : contiene
  sale ||--o{ sale_return : "se devuelve en"
  sale_return ||--|{ return_detail : contiene
  sale_detail ||--o{ return_detail : "devuelto en"
```

### 4.2 Esquema relacional (clave primaria en **negrita**)

- `supplier(`**supplier_id**`, name, phone_number, email)`
- `store(`**store_id**`, code, name, address, phone_number, email)`
- `product(`**product_id**`, sku, name, supplier_id → supplier, price)`
- `customer(`**customer_id**`, first_name, last_name, phone_number, email, rfc)` → fragmentada verticalmente
- `user_account(`**user_id**`, store_id → store, username, password_hash, password_salt)`
- `stock(`**store_id, product_id**`, balance)` → fragmentada de forma mixta junto con `min_stock, max_stock`
- `sale(`**sale_id**`, customer_id → customer, store_id → store, user_id → user_account, sale_when)`
- `sale_detail(`**sale_detail_id**`, sale_id → sale, product_id → product, amount, price)`
- `sale_return(`**return_id**`, sale_id → sale, user_id → user_account, return_when)`
- `return_detail(`**return_detail_id**`, return_id → sale_return, sale_detail_id → sale_detail, amount)`
- `resupply(`**resupply_id**`, store_id → store, product_id → product, supplier_id → supplier, resupply_when, amount)`

**Ajustes al diagrama base** (justificados):

| Diagrama | Implementación | Motivo |
|---|---|---|
| `uuid` | `UNIQUEIDENTIFIER` + `NEWSEQUENTIALID()` | Tipo equivalente en SQL Server; evita colisiones entre nodos |
| `text` | `NVARCHAR(n)` / `VARCHAR(n)` | Longitudes acotadas y Unicode para nombres con acentos |
| `numeric`, `money` | `DECIMAL(10,2)` / `DECIMAL(12,2)` | Un solo tipo exacto para cantidades y precios (`MONEY` redondea a 4 decimales en divisiones) |
| `timestamp with time zone` | `DATETIMEOFFSET(0)` | Conserva la zona horaria de cada sucursal |
| `address` (tipo propio) | `NVARCHAR(250)` | SQL Server no tiene tipos compuestos de columnas; un tipo CLR no se justifica |
| tabla `return` | `sale_return` | `RETURN` es palabra reservada de T-SQL |
| `return.sale_when` | `return_when` | Es la fecha de la devolución |
| `resupply.store` | `store_id` | Mismo nombre que en el resto del modelo |
| `user_account.password` | `password_hash` + `password_salt` | `HASHBYTES('SHA2_256', sal + contraseña)`; nunca texto plano |
| — | `store.code` ('A', 'B') | Etiqueta legible para reportes |
| — | `stock_plan(min_stock, max_stock)` | Columnas de planeación que dan sentido a la fragmentación mixta |

### 4.3 Reglas de integridad

- **Dominio:** cantidades `> 0`, precios `> 0`, `balance >= 0`, RFC de 12 o 13 caracteres (único cuando
  existe, con índice filtrado), correo con formato válido, `min_stock < max_stock`.
- **Entidad:** PK en todas las tablas; `sku`, `supplier.name`, `store.code` y `username` únicos.
- **Referencial:** FK dentro de cada nodo. Entre nodos SQL Server no permite FK; la integridad entre nodos la
  sostiene la replicación del catálogo. En las sucursales, las FK entre tablas replicadas son
  `NOT FOR REPLICATION` (el agente aplica los cambios en el orden en que se confirmaron en Central).
- **Predicados de fragmentación como `CHECK`:** en cada sucursal `CHECK (store_id = '<id de la sucursal>')`
  en `sale`, `stock`, `user_account` y `resupply` (P-02, P-09).
- **Catálogo de solo lectura en sucursal:** triggers `AFTER INSERT, UPDATE, DELETE NOT FOR REPLICATION` que
  rechazan cambios locales. `NOT FOR REPLICATION` hace que el agente de distribución no los dispare, así que
  los cambios de Central sí se aplican (P-04).
- **Reglas de negocio en transacción:** no vender sin existencia, no devolver más de lo vendido (P-09).

## 5. Fragmentación

Identificadores fijos de sucursal: A = `00000000-0000-0000-0000-00000000000A`, B = `…00B`.

### 5.1 Horizontal (primaria y derivada)

| Relación | Predicado | Fragmentos | Ubicación |
|---|---|---|---|
| `sale` | `store_id = A` / `store_id = B` | `sale_A`, `sale_B` | Sucursal A / B |
| `stock` (parte operativa) | `store_id = A` / `= B` | `stock_A`, `stock_B` | Sucursal A / B |
| `user_account` | `store_id = A` / `= B` | | Sucursal A / B |
| `resupply` | `store_id = A` / `= B` | | Sucursal A / B |
| `sale_detail` | **derivada**: `sale_detail ⋉ sale_X` | `sale_detail_A`, `sale_detail_B` | Con su venta |
| `sale_return`, `return_detail` | **derivada** de `sale` / `sale_detail` | | Con su venta |

Los fragmentos son **completos** (toda venta pertenece a una sucursal), **disjuntos** (los `CHECK` impiden
que una fila esté en dos fragmentos) y se **reconstruyen** con unión: `sale = sale_A ∪ sale_B`.

En Central la reconstrucción es una **vista particionada distribuida**:

```sql
CREATE VIEW dbo.v_sale AS
SELECT sale_id, customer_id, store_id, user_id, sale_when FROM SUC_A.SucursalA.dbo.sale
UNION ALL
SELECT sale_id, customer_id, store_id, user_id, sale_when FROM SUC_B.SucursalB.dbo.sale;
```

Gracias a los `CHECK` de cada fragmento, cuando se filtra por `store_id` el optimizador envía la consulta
solo al servidor que corresponde (P-03 muestra un único `Remote Query` hacia `SUC_A`). `sale_detail` se
reconstruye igual con `UNION ALL`.

### 5.2 Vertical: `customer`

| Fragmento | Columnas | Ubicación |
|---|---|---|
| `customer_general` | **customer_id**, first_name, last_name, rfc | Central (maestro), replicado a las sucursales |
| `customer_contact` | **customer_id**, phone_number, email | Solo Central |

Reconstrucción por la clave común: `customer = customer_general ⟕ customer_contact` (vista `dbo.customer`,
P-05). La caja necesita nombre y RFC para asociar la venta; teléfono y correo son datos personales que solo
usa la administración y no deben copiarse a cada sucursal.

### 5.3 Mixta: `stock`

Relación global: `stock(store_id, product_id, balance, min_stock, max_stock)`.

| Fragmento | Definición | Ubicación |
|---|---|---|
| `stock_A` | `π[store_id, product_id, balance](σ[store_id = A](stock))` | Sucursal A |
| `stock_B` | `π[store_id, product_id, balance](σ[store_id = B](stock))` | Sucursal B |
| `stock_plan` | `π[store_id, product_id, min_stock, max_stock](stock)` | Central |

Reconstrucción: `stock = (stock_A ∪ stock_B) ⋈ stock_plan` por `(store_id, product_id)` — vista `v_stock` en
Central (P-05), que además marca los productos bajo el mínimo. La existencia cambia con cada venta y debe
ser local; los niveles mínimo y máximo los decide la administración central.

### 5.4 Tabla de ubicación

| Entidad / fragmento | Central | Distribuidor | Sucursal A | Sucursal B | Mecanismo |
|---|:-:|:-:|:-:|:-:|---|
| supplier, store, product | maestro | comandos | réplica | réplica | Replicación transaccional |
| customer_general | maestro | comandos | réplica | réplica | Replicación transaccional (fragmento vertical) |
| customer_contact | ✔ | | | | Solo Central |
| stock_plan | ✔ | | | | Solo Central (fragmento mixto) |
| stock (balance) | consulta remota | | `σ A` | `σ B` | Fragmento horizontal / mixto |
| sale, sale_detail, sale_return, return_detail | consulta remota + copia `rep_*` | | `σ A` | `σ B` | Horizontal (+ derivada) |
| user_account, resupply | consulta remota | | `σ A` | `σ B` | Horizontal |

## 6. Estrategia de replicación

### 6.1 Tipo y topología

**Replicación transaccional** con **distribuidor remoto** y **suscripciones push**, en una sola dirección
(Central → sucursales), del catálogo maestro: `supplier`, `store`, `product` y `customer_general`.

- **Por qué transaccional:** los cambios de precio deben llegar en segundos y en el mismo orden en que se
  confirmaron. La replicación de instantáneas reenviaría todo el catálogo cada vez; la de mezcla está pensada
  para varios escritores y aquí el catálogo tiene un único dueño.
- **Por qué distribuidor remoto:** lo pide el enunciado y descarga al Publisher: los agentes Log Reader,
  Snapshot y Distribution corren en la instancia distribuidora.
- **Por qué push:** los agentes viven en el Nodo 1; las sucursales solo necesitan aceptar conexiones.
- **Qué NO se replica:** ventas e inventario. Se escriben en cada sucursal; replicarlos hacia Central exigiría
  que cada sucursal fuera Publisher (más distribuidores) o replicación de mezcla con resolución de conflictos.
  Central los lee con servidores vinculados y guarda copias para reportes.

### 6.2 Configuración

| Paso | Dónde | Script |
|---|---|---|
| `sp_adddistributor` (a sí mismo), `sp_adddistributiondb`, `sp_adddistpublisher` (autoriza a CENTRAL), carpeta de instantáneas, perfil del agente | DISTRIBUIDOR | `sql/distribuidor/01_distribuidor.sql` |
| `sp_adddistributor` (apunta al distribuidor remoto), `sp_replicationdboption` | CENTRAL | `sql/central/03_replicacion.sql` |
| `sp_addlogreader_agent`, `sp_addpublication`, `sp_addpublication_snapshot`, `sp_addarticle` ×4 | CENTRAL | ídem |
| `sp_addsubscription` + `sp_addpushsubscription_agent` (continuo) por sucursal, `sp_startpublication_snapshot` | CENTRAL | ídem |

Decisiones de configuración:

- Las tablas del catálogo **ya existen** en las sucursales (las crea `sql/sucursal/01_esquema.sql` con sus
  triggers de solo lectura); por eso los artículos usan `@pre_creation_cmd = 'delete'` (vacía, no borra) y
  `@schema_option = 0x02` (solo genera los procedimientos `sp_MSins/upd/del`).
- Agente de distribución **continuo** (`@frequency_type = 64`).
- **Perfil de agente propio** (`BDD distribucion`, `QueryTimeout = 60`, `LoginTimeout = 15`) para que el
  agente detecte antes una conexión muerta con una sucursal.
- Retención de la base de distribución: 72 h (`@max_distretention`). Si una sucursal pasa más tiempo
  desconectada, su suscripción expira y hay que reinicializarla con una nueva instantánea.

### 6.3 Evidencia (P-04)

Un `UPDATE` de precio y un `INSERT` de producto en Central llegaron a ambas sucursales en menos de un
segundo. El token de seguimiento (`sp_posttracertoken`) midió la latencia por tramo
Publisher → Distributor → Suscriptor, y el historial del Distribution Agent muestra las transacciones entregadas.
Una modificación local del catálogo en la sucursal es rechazada por el trigger.

## 7. Consultas distribuidas y transacciones

### 7.1 Consultas distribuidas (Central)

| Objeto | Qué hace |
|---|---|
| `SUC_A`, `SUC_B` | Servidores vinculados (proveedor MSOLEDBSQL) con `connect timeout = 5 s`, `query timeout = 30 s`, `lazy schema validation` y `rpc out` |
| `v_sale`, `v_sale_detail` | Reconstrucción horizontal (vista particionada distribuida / `UNION ALL`) |
| `v_stock` | Reconstrucción de la fragmentación mixta |
| `v_reporte_ventas` | **Reporte consolidado en vivo** por sucursal y día |
| `sp_consolidar_ventas` | Copia a `rep_sale`/`rep_sale_detail` lo nuevo de cada sucursal; cada sucursal en su propio `TRY…CATCH` con SQL dinámico: si una falla se registra en `rep_bitacora` y la otra se consolida igual |
| `v_reporte_ventas_local` | Reporte consolidado sobre las copias: **disponible aunque una sucursal esté caída**, posiblemente atrasado |

`sp_consolidar_ventas` **no** usa transacciones distribuidas (MSDTC): lee de la sucursal hacia tablas
temporales y escribe solo en Central dentro de una transacción local. Si se repite no duplica (`NOT EXISTS`).

### 7.2 Transacción de venta (`sp_registrar_venta`, en cada sucursal)

1. Valida usuario, cliente (RFC opcional), formato JSON de las partidas y cantidades.
2. Agrupa las partidas por SKU y obtiene producto y **precio vigente**; rechaza productos inexistentes.
3. `BEGIN TRANSACTION` (con `SET XACT_ABORT ON`): inserta `sale`.
4. Descuenta con un único `UPDATE … WITH (UPDLOCK, ROWLOCK) … WHERE balance >= amount`. La condición se evalúa
   con el bloqueo tomado sobre la fila; si alguna partida no alcanzó (`@@ROWCOUNT` distinto del número de
   partidas) hace `ROLLBACK` y lanza el error 50006: **toda** la venta se revierte.
5. Inserta `sale_detail` con el precio del momento y confirma.

### 7.3 Operaciones locales vs. dependientes de otros nodos

| Operación | Nodo | ¿Depende de otro nodo? |
|---|---|---|
| Registrar venta, devolución, reabasto; consultar existencias y ventas propias | Sucursal | **No**: sigue funcionando sin red |
| Consultar el catálogo | Sucursal | No (copia local), pero puede estar **desactualizado** durante una partición |
| Modificar catálogo, clientes, niveles mín/máx | Central | No para escribir; la propagación depende del distribuidor y de la red |
| `v_reporte_ventas`, `v_stock`, `v_sale` | Central | **Sí**, de ambas sucursales (incluso filtrando por una, ver 10.1) |
| Consultas directas `SUC_A.SucursalA.dbo.…` | Central | Solo de esa sucursal |
| `sp_consolidar_ventas` | Central | Sí, pero tolera la falta de una sucursal |
| Reporte sobre copias (`v_reporte_ventas_local`) | Central | No |

## 8. Pruebas de concurrencia (P-06)

Producto `LAC-002` con **1 unidad** en la Sucursal A; dos cajas venden 1 unidad con medio segundo de diferencia.

| Caso | Mecanismo | Resultado |
|---|---|---|
| 1 | `sp_venta_ingenua`: lee la existencia sin bloquearla, espera 3 s y escribe `balance = leído − 1` (READ COMMITTED) | **Las dos ventas pasan**: 2 unidades vendidas de 1. Actualización perdida. La vista `v_auditoria_stock` (entradas − vendido + devuelto) la detecta con `diferencia = 1` |
| 2 | `sp_registrar_venta`: `UPDATE` condicionado con `UPDLOCK` | La segunda caja **espera ~2.5 s** el bloqueo, re-evalúa la condición y se rechaza con el error 50006. Una sola venta |
| 3 | `sp_venta_ingenua` dentro de transacciones **SERIALIZABLE** | Ambas toman bloqueos compartidos de rango al leer y se bloquean mutuamente al escribir: SQL Server detecta el **interbloqueo** (error 1205), elige una víctima y la otra venta termina. No hay sobreventa, pero la aplicación debe reintentar |

Conclusión: una transacción por sí sola no protege el inventario; hay que bloquear lo que se lee para decidir
(caso 2) o subir el aislamiento y manejar los reintentos (caso 3). Se eligió el caso 2.

## 9. Plan, resultados y evidencias de pruebas

Las pruebas están descritas en `pruebas/P-0N.pasos` y las ejecutan igual `linux/pruebas.sh` y
`windows/Ejecutar-Pruebas.ps1`. Cada archivo de `evidencias/` contiene el nodo, la consulta, la hora y el resultado.

| ID | Escenario | Resultado esperado | Resultado obtenido | Evidencia |
|---|---|---|---|---|
| P-01 | Venta en Sucursal A | Aparece en el fragmento de A y el inventario se actualiza | ✔ Venta de 2 partidas; existencias descontadas; auditoría con diferencia 0 | [P-01](../evidencias/P-01.txt) |
| P-02 | Venta en Sucursal B | Se registra en B sin confundirse con A | ✔ En B solo hay ventas de B; insertar una venta de A en B viola el `CHECK`; Central la ve en la rama de B | [P-02](../evidencias/P-02.txt) |
| P-03 | Ventas consolidadas | Integra ambas sin duplicados | ✔ Totales en vivo = suma de los locales; filas = `sale_id` distintos; el plan con filtro consulta un solo servidor | [P-03](../evidencias/P-03.txt) |
| P-04 | Modificar un producto en Central | Se propaga al suscriptor | ✔ En ambas sucursales en < 1 s; token de seguimiento e historial del agente; la sucursal no puede modificar el catálogo | [P-04](../evidencias/P-04.txt) |
| P-05 | Reconstruir entidad vertical | El JOIN por la clave común recupera los atributos | ✔ 15 + 15 = 15 clientes completos; en sucursal no existe `customer_contact`; `v_stock` reconstruye la mixta | [P-05](../evidencias/P-05.txt) |
| P-06 | Concurrencia con existencia limitada | Se evita o identifica la inconsistencia | ✔ Identificada (caso 1) y evitada (casos 2 y 3) | [P-06](../evidencias/P-06.txt) |
| P-07 | Interrumpir la comunicación | Se documenta qué falla, continúa o queda pendiente | ✔ B sigue vendiendo con el precio viejo; 1 comando pendiente en el distribuidor; reportes en vivo fallan a los 30 s (ver 10.1) | [P-07](../evidencias/P-07.txt) |
| P-08 | Restablecer la comunicación | Sincronización o intervención documentada | ✔ Sincronización automática en ~83 s; checksums iguales en los 3 nodos; `sp_publication_validation` aprobada en ambos suscriptores (ver 10.2) | [P-08](../evidencias/P-08.txt) |
| P-09 | Producto inexistente / sin existencias | Las validaciones impiden la operación | ✔ Producto inexistente, cantidad inválida, usuario/cliente inexistente, FK, `CHECK` de existencia y de fragmento, devolución excesiva: todos rechazados; nada parcial queda escrito | [P-09](../evidencias/P-09.txt) |

### Bitácora de errores y correcciones

| Problema encontrado | Corrección |
|---|---|
| SQL Server 2022 advierte que la base `distribution` no tiene llave maestra para cifrar las contraseñas de los agentes | `CREATE MASTER KEY` en `distribution` al configurar el distribuidor |
| El servidor vinculado falló con `Invalid value specified for connection string attribute 'Encrypt'` | Cadena del proveedor `Encrypt=yes;TrustServerCertificate=yes` |
| `RETURN` es palabra reservada | La tabla `return` del diagrama se llama `sale_return` |
| La instantánea habría intentado recrear tablas que ya tienen triggers y FK locales | Artículos con `@pre_creation_cmd = 'delete'` y `@schema_option = 0x02` |
| Primera versión de la venta: leer existencia y luego escribir → sobreventa bajo concurrencia | `UPDATE` condicionado con `UPDLOCK` (P-06) |
| Una sucursal caída abortaba toda la consolidación (errores de conexión no se atrapan en el mismo ámbito) | Consulta remota en SQL dinámico dentro de `TRY…CATCH`, con registro en `rep_bitacora` |
| Con la sucursal B desconectada, una consulta que reutilizaba la conexión abierta del servidor vinculado se quedó esperando 10 min (`remote query timeout` = 600 s) | `sp_serveroption … 'query timeout', 30` |
| Tras reconectar a B con una IP distinta, el Distribution Agent siguió esperando en la conexión vieja y no entregó los cambios hasta reiniciar su trabajo | Perfil de agente con `QueryTimeout` corto; en la simulación se reconecta con la misma IP (como al volver a enchufar el cable). Si ocurre, la intervención es reiniciar el trabajo del agente desde el Monitor de replicación |
| Una prueba que salió con error dejaba la transacción abierta y la siguiente instrucción fallaba con el error 3930 | `IF XACT_STATE() <> 0 ROLLBACK` en los `CATCH` |

## 10. Análisis de disponibilidad, consistencia, concurrencia y CAP

### 10.1 Qué pasó durante la partición (P-07: Sucursal B aislada)

| Operación | Resultado |
|---|---|
| Central cambia el precio de LAC-001 (28.50 → 30.00) | ✔ Se confirma en Central |
| Sucursal A recibe el cambio | ✔ En segundos |
| Sucursal B recibe el cambio | ✘ **Queda pendiente** en la base `distribution` (`sp_replmonitorsubscriptionpendingcmds`) |
| Sucursal B registra una venta | ✔ **Sigue operando**, pero cobra el **precio anterior** (28.50) |
| Sucursal A registra una venta | ✔ Con el precio nuevo |
| Central: reporte consolidado en vivo | ✘ Falla: el servidor vinculado `SUC_B` no responde |
| Central: `v_sale` filtrando por la sucursal A | ✘ **También falla**: la vista particionada distribuida abre la conexión con todos sus servidores miembro antes de descartar ramas |
| Central: consulta directa `SUC_A.SucursalA.dbo.sale` | ✔ Funciona |
| Central: `sp_consolidar_ventas` | A ✔, B registrado como error en la bitácora |
| Central: reporte sobre copias | ✔ Disponible, con B **atrasado** |

### 10.2 Recuperación (P-08)

Al restablecer la red, el Distribution Agent de B detectó que su conexión había sido cerrada
(`An existing connection was forcibly closed by the remote host`), esperó su intervalo de reintento de un minuto,
se reinició solo y entregó el comando pendiente: el precio nuevo llegó a B **~83 s** después de reconectar, **sin
intervención manual**, y `sp_replmonitorsubscriptionpendingcmds` volvió a 0. La siguiente consolidación trajo la
venta hecha por B durante la partición. Las sumas de verificación del catálogo coinciden en los tres nodos y
`sp_publication_validation` confirmó filas y checksum de cada artículo en los suscriptores.

Se requiere intervención en dos casos documentados: si la partición supera la retención de la base de
distribución (72 h) hay que **reinicializar** la suscripción con una nueva instantánea; y si el agente quedó
esperando en una conexión que ya no existe (cambio de IP del suscriptor) hay que **reiniciar su trabajo** en
el Monitor de replicación.

### 10.3 Teorema CAP

Ante una partición (P) no se puede tener a la vez consistencia (C) y disponibilidad (A). La decisión fue
distinta según el dato:

- **Ventas e inventario: consistencia local sin conflicto.** Cada fragmento tiene un único dueño (su sucursal),
  así que la sucursal sigue escribiendo con consistencia total sobre sus propios datos.
- **Catálogo en la sucursal → AP.** La sucursal sigue vendiendo con su copia aunque esté atrasada: se sacrifica
  consistencia temporal (B cobró 28.50 cuando el precio ya era 30.00) para no detener la caja. La consistencia
  es **eventual**: al volver la red, la copia converge sola.
- **Reporte en vivo de Central → CP.** Prefiere fallar a mostrar un total incompleto.
- **Reporte sobre copias → AP.** Siempre responde, pero puede estar atrasado; la bitácora indica desde cuándo.

La replicación transaccional es **asíncrona**: Central confirma sin esperar a las sucursales. Con un esquema
síncrono (transacciones distribuidas con MSDTC) el catálogo sería siempre consistente, pero una sucursal caída
bloquearía cualquier cambio de precio en Central.

### 10.4 Concurrencia

Ver la sección 8. Las transacciones son locales a cada sucursal; no se usan transacciones distribuidas, así
que no hay *two-phase commit* ni transacciones en duda.

## 11. Limitaciones, conclusiones y posibles mejoras

**Limitaciones**

- Publisher y Distributor comparten computadora: si el Nodo 1 cae, se detienen la replicación y los reportes
  (las sucursales siguen vendiendo).
- Durante una partición la sucursal vende con precios posiblemente desactualizados.
- Los clientes se registran solo en Central; una sucursal desconectada vende como "público en general".
- `sp_consolidar_ventas` se ejecuta a mano (podría programarse como trabajo del Agente).
- La vista particionada distribuida necesita a todos sus miembros aunque el filtro descarte alguno.
- Contraseñas de laboratorio en los archivos de configuración.

**Conclusiones**

- Fragmentar por dueño del dato (cada sucursal dueña de sus ventas e inventario, Central dueña del catálogo)
  eliminó los conflictos de escritura y permitió que las sucursales operen sin red.
- Usar los predicados de fragmentación como `CHECK` dio integridad (no entran filas ajenas) y permitió al
  optimizador consultar solo el servidor necesario mientras ambos están disponibles.
- Replicación, servidores vinculados y transacciones son mecanismos distintos con garantías distintas: la
  replicación entrega el catálogo de forma eventual, los servidores vinculados dan datos frescos solo si hay
  red, y la transacción de venta garantiza atomicidad solo dentro de la sucursal.
- Los tiempos de espera por omisión (consultas remotas de 10 min, agente de distribución de 30 min) no están
  pensados para una red que se corta: hubo que ajustarlos para que el sistema falle rápido y se recupere solo.

**Posibles mejoras**

- Programar `sp_consolidar_ventas` como trabajo del Agente cada pocos minutos.
- Publicar las ventas de cada sucursal hacia Central (cada sucursal como Publisher de sus fragmentos).
- Traspasos de mercancía entre sucursales con transacciones distribuidas (MSDTC).
- Alertas del Monitor de replicación cuando la latencia o los comandos pendientes superen un umbral.

## 12. Anexos

### Scripts (orden de ejecución)

| # | Nodo | Script |
|---|---|---|
| 1 | Central | `sql/central/01_esquema.sql`, `sql/central/02_datos.sql` |
| 2 | Sucursales | `sql/sucursal/01_esquema.sql`, `sql/sucursal/02_procedimientos.sql` (variable `SUC` = A o B) |
| 3 | Distribuidor | `sql/distribuidor/01_distribuidor.sql` |
| 4 | Central | `sql/central/03_replicacion.sql` |
| 5 | Sucursales | `sql/sucursal/03_datos.sql` (cuando ya llegó la instantánea) |
| 6 | Central | `sql/central/04_consultas_distribuidas.sql` |
| — | Todos | `sql/limpiar/*.sql` (deshacer para reinstalar) |

Para ejecutarlos a mano en SSMS: menú *Consulta > Modo SQLCMD* y definir las variables al inicio
(`:setvar SUC A`, `:setvar PUBLISHER <servidor>`…). Los instaladores las pasan automáticamente.

### Reproducir la solución

**Windows** (PowerShell como administrador, en la carpeta `sqlserver\windows`):

```powershell
.\Instalar.ps1 -Modo Simulacion                 # las 4 instancias en una PC, con pruebas y PDF
# o con tres equipos:
.\Instalar.ps1 -Modo Sucursal -Sucursal A       # en el equipo de A (y B en el suyo)
.\Instalar.ps1 -Modo Nodo1 -IpSucursalA 192.168.1.20 -IpSucursalB 192.168.1.30
.\Ejecutar-Pruebas.ps1                          # repetir las pruebas
```

**Linux** (en la carpeta `sqlserver`):

```bash
linux/instalar.sh                               # 4 instancias en contenedores, con pruebas y PDF
linux/instalar-sucursal.sh A                    # en el equipo de A (modo físico)
IP_SUCURSAL_A=… IP_SUCURSAL_B=… SUB_A=… SUB_B=… linux/instalar.sh
linux/pruebas.sh                                # repetir las pruebas
```

Los instaladores instalan lo que falte (SQL Server 2022 Developer, sqlcmd, podman, y opcionalmente SSMS),
verifican cada paso, se pueden volver a ejecutar sin perder lo hecho y con `-Reinstalar` / por omisión en
Linux empiezan de cero.
