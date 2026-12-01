# Reporte técnico — Base de datos distribuida para una cadena de sucursales

| | |
|---|---|
| **Asignatura** | Bases de Datos Distribuidas — Ingeniería de Software |
| **Proyecto** | Proyecto Integrador |
| **Integrantes** | _(completar)_ |
| **Grupo** | _(completar)_ |
| **Fecha** | 30 de noviembre de 2026 |
| **Tecnología** | PostgreSQL 18 (replicación lógica + `postgres_fdw`), contenedores podman |

---

## 1. Resumen del problema y objetivos

Una cadena comercial registra todas sus operaciones en un servidor central. Al crecer, ese servidor
concentra la carga, mezcla consultas operativas con reportes y deja a las sucursales sin servicio cuando
falla la conexión con la oficina central.

La solución distribuye los datos en tres nodos físicos:

- cada **sucursal** guarda y procesa sus propias ventas, existencias, usuarios y reabastos, sin depender de nadie;
- **Central** es dueña del catálogo maestro (productos, proveedores, sucursales, clientes) y lo **replica** a las
  sucursales mediante un **distribuidor**;
- Central consolida las ventas de ambas sucursales mediante **consultas distribuidas** y una copia local para reportes.

**Objetivo general.** Diseñar e implementar la base de datos distribuida aplicando fragmentación,
replicación, procesamiento de consultas distribuidas y control de transacciones, y evaluar su
consistencia, disponibilidad y comportamiento ante fallos.

**Objetivos específicos** (todos cubiertos; ver la matriz de pruebas en la sección 9):
modelo de datos y arquitectura de nodos · fragmentación horizontal, vertical y mixta · replicación
comprobada · consultas locales y consolidadas · transacción de venta y pruebas de concurrencia ·
simulación de una interrupción de comunicación y su recuperación · documentación y scripts reproducibles.

## 2. Requerimientos y alcance

### 2.1 Requerimientos funcionales

| ID | Requerimiento | Implementación |
|---|---|---|
| RF-01 | Administrar sucursales, productos, clientes, ventas, detalle e inventario | Tablas del modelo (sección 4), funciones `registrar_venta`, `registrar_devolucion`, `reabastecer`, `crear_usuario` |
| RF-02 | Registrar una venta y actualizar el inventario en una transacción coherente | `registrar_venta()` en cada sucursal (P-01, P-02, P-09) |
| RF-03 | Distribuir horizontalmente ventas e inventario por sucursal | `sale`, `sale_detail`, `stock`, `return`, `resupply`, `user_account` por `store_id` (sección 5.1) |
| RF-04 | Fragmentación vertical con clave común | `customer` → `customer_general` + `customer_contact` (sección 5.2, P-05) |
| RF-05 | Fragmentación mixta | `stock` → `balance` por sucursal + `stock_plan` en Central (sección 5.3, P-05) |
| RF-06 | Replicación entre nodos del catálogo | Publicación `pub_catalogo` → distribuidor → sucursales (sección 6, P-04) |
| RF-07 | Consultar y consolidar ventas de ambas sucursales | `global.sale`, `v_reporte_ventas`, `consolidar_ventas()` (sección 7, P-03) |
| RF-08 | Operaciones concurrentes sobre las mismas existencias | P-06 (tres casos) |
| RF-09 | Simular una interrupción de comunicación | P-07 |
| RF-10 | Comprobar integridad y documentar la recuperación | P-08 |

### 2.2 Requerimientos técnicos

| Requerimiento | Cómo se cumple |
|---|---|
| Claves primarias, foráneas y restricciones | Todas las tablas tienen PK; FK entre tablas del mismo nodo; `CHECK` de cantidades, precios, existencias no negativas, RFC, correo y predicados de fragmentación |
| Evitar colisiones de identificadores entre sucursales | Todas las PK son **UUID v7** (`uuidv7()`), generadas en cada nodo sin coordinación. 122 bits aleatorios/tiempo hacen la colisión prácticamente imposible, y al estar ordenados por tiempo mantienen los índices compactos. Con `serial` cada sucursal generaría 1, 2, 3… y chocarían al consolidar |
| Documentar predicados, reconstrucción y replicación | Secciones 5 y 6 |
| Datos de prueba suficientes | 5 proveedores, 20 productos, 15 clientes, 2 sucursales, 3 usuarios y 30 ventas por sucursal, existencias iniciales |
| Separar operaciones locales de las que dependen de otros nodos | Tabla de la sección 7.3 |
| Scripts ordenados y reproducibles | `infra/instalar.sh` recrea todo desde cero; `pruebas/ejecutar.sh` reproduce las pruebas |

### 2.3 Alcance y fuera de alcance

Dentro: tres nodos (Central con dos instancias, Sucursal A, Sucursal B), modelo relacional completo,
los tres tipos de fragmentación, una estrategia de replicación probada, consultas distribuidas, transacciones,
concurrencia y análisis de una partición de red.

Fuera: interfaz gráfica (las operaciones se ejecutan con `psql`/pgAdmin), nube, alta disponibilidad
automática, pagos o facturación, pruebas de carga a escala.

> **Nota sobre la plataforma.** El enunciado propone SQL Server/SSMS; el equipo implementó la solución en
> **PostgreSQL 18**, que es en lo que está modelado el diagrama base (tipos `uuid`, `text`, `money`,
> `timestamp with time zone` y el tipo compuesto `address`). La sección 6.1 muestra la equivalencia de
> cada pieza de la arquitectura pedida.

## 3. Arquitectura y descripción de los nodos

```mermaid
flowchart LR
  subgraph N1["Nodo 1 · Central (máquina principal)"]
    C[("Instancia 1 · Publisher<br/>cadena_central<br/>:5441")]
    D[("Instancia 2 · Distributor<br/>distribucion<br/>:5442")]
  end
  subgraph N2["Nodo 2 · Sucursal A"]
    A[("Suscriptor A<br/>sucursal_a")]
  end
  subgraph N3["Nodo 3 · Sucursal B"]
    B[("Suscriptor B<br/>sucursal_b")]
  end
  C -- "replicación lógica<br/>pub_catalogo" --> D
  D -- "pub_distribucion<br/>(slot sub_catalogo_a)" --> A
  D -- "pub_distribucion<br/>(slot sub_catalogo_b)" --> B
  C -. "postgres_fdw<br/>consultas en vivo" .-> A
  C -. "postgres_fdw<br/>consultas en vivo" .-> B
```

| Nodo | Instancia / base | Rol | Responsabilidad | Datos |
|---|---|---|---|---|
| Central | `central` · `cadena_central` | Publisher | Administración del catálogo y análisis consolidado | Catálogo maestro (`supplier`, `store`, `product`, `customer_general`), `customer_contact`, `stock_plan`, copias de reporte `rep_sale`, `rep_sale_detail`, bitácora |
| Central | `distribuidor` · `distribucion` | Distributor | Recibir los cambios de Central y repartirlos a cada sucursal, guardando lo pendiente de una sucursal desconectada | Copia del catálogo + un slot de replicación por sucursal |
| Sucursal A | `sucursala` · `sucursal_a` | Suscriptor | Registrar y consultar operaciones locales | Catálogo replicado (solo lectura) + ventas, detalle, devoluciones, existencias, reabastos y usuarios de A |
| Sucursal B | `sucursalb` · `sucursal_b` | Suscriptor | Igual que A | Igual que A, para B |

**Separación lógica vs. distribución física.** Publisher y Distributor son dos instancias independientes
(procesos, puertos y almacenamiento distintos) en la **misma computadora**: separación lógica. Las sucursales
son equipos distintos: distribución física. Para desarrollar y probar, los cuatro servidores corren como
contenedores en la máquina principal unidos por una red virtual (`bdd-red`); desconectar un contenedor de esa
red equivale a desconectar el cable del equipo. El procedimiento para los equipos reales está en
[`DESPLIEGUE.md`](DESPLIEGUE.md).

**Conectividad necesaria.**

| Origen → destino | Para qué | Puerto |
|---|---|---|
| Distribuidor → Central | Suscripción `sub_central` | 5441 (5432 dentro de la red) |
| Sucursal A/B → Distribuidor | Suscripción `sub_catalogo_a/b` (en PostgreSQL el suscriptor inicia la conexión) | 5442 |
| Central → Sucursal A/B | Consultas distribuidas (`postgres_fdw`) | 5432 de cada sucursal |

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
  user_account ||--o{ return : captura
  sale ||--|{ sale_detail : contiene
  sale ||--o{ return : "se devuelve en"
  return ||--|{ return_detail : contiene
  sale_detail ||--o{ return_detail : "devuelto en"
```

### 4.2 Esquema relacional (PK subrayada en el texto como **negrita**)

- `supplier(`**supplier_id**`, name, phone_number, email)`
- `store(`**store_id**`, code, name, address: address, phone_number, email)` — `address` es un tipo compuesto (calle, número, colonia, ciudad, estado, CP)
- `product(`**product_id**`, sku, name, supplier_id → supplier, price, active)`
- `customer(`**customer_id**`, first_name, last_name, phone_number, email, rfc)` → fragmentada verticalmente
- `user_account(`**user_id**`, store_id → store, username, password_hash)`
- `stock(`**store_id, product_id**`, balance)` → fragmentada de forma mixta junto con `min_stock, max_stock`
- `sale(`**sale_id**`, customer_id → customer, store_id → store, user_id → user_account, sale_when)`
- `sale_detail(`**sale_detail_id**`, sale_id → sale, product_id → product, amount, price)`
- `return(`**return_id**`, sale_id → sale, user_id → user_account, return_when)`
- `return_detail(`**return_detail_id**`, return_id → return, sale_detail_id → sale_detail, amount)`
- `resupply(`**resupply_id**`, store_id → store, product_id → product, supplier_id → supplier, resupply_when, amount)`

**Ajustes al diagrama base** (justificados):

| Diagrama | Implementación | Motivo |
|---|---|---|
| `price numeric` / `price money` | `numeric(12,2)` en ambos | `money` depende de la configuración regional (`lc_monetary`) y no se combina bien con `numeric`; un solo tipo evita conversiones al multiplicar `amount * price` |
| `user_account.password text` | `password_hash text` (bcrypt con `pgcrypto`) | Nunca guardar contraseñas en claro |
| `resupply.store` | `resupply.store_id` | Mismo nombre de columna que en el resto del modelo |
| `return.sale_when` | `return.return_when` | Es la fecha de la devolución, no de la venta |
| — | `store.code` (`'A'`, `'B'`) | Etiqueta legible para reportes |
| — | `product.active` | Baja lógica: el catálogo replicado no se borra físicamente (ver 4.3) |
| — | `stock_plan(min_stock, max_stock)` | Columnas de planeación que dan sentido a la fragmentación mixta |
| uuid | `uuidv7()` | Evita colisiones entre nodos (sección 2.2) |

### 4.3 Reglas de integridad

- **Dominio:** cantidades `> 0`, precios `> 0`, `balance >= 0`, RFC de 12 o 13 caracteres, correo con formato válido, `min_stock < max_stock`.
- **Entidad:** PK en todas las tablas; `sku`, `supplier.name`, `store.code`, `username` y `rfc` únicos.
- **Referencial:** FK dentro de cada nodo (p. ej. `sale_detail.product_id → product`). Entre nodos no existen FK
  (PostgreSQL no las permite entre bases); la integridad entre nodos la sostienen la replicación del catálogo y la
  regla de **no borrar** el catálogo: en Central un trigger impide `DELETE` sobre `supplier`, `store`, `product`
  y `customer_general`, y un producto se da de baja con `active = false`. Sin esa regla, borrar en Central un
  producto ya vendido dejaría huérfanas las ventas de la sucursal, porque la replicación aplica los cambios sin
  revisar las FK locales del suscriptor.
- **Predicados de fragmentación como `CHECK`:** en cada sucursal `CHECK (store_id = '<id de la sucursal>')` en
  `sale`, `stock`, `user_account` y `resupply` (P-02, P-09).
- **Catálogo de solo lectura en sucursal:** triggers `solo_lectura` rechazan `INSERT/UPDATE/DELETE` locales. El
  proceso de replicación lógica trabaja con `session_replication_role = replica`, que no dispara triggers
  ordinarios, así que los cambios que llegan de Central sí se aplican (P-04).
- **Reglas de negocio en transacción:** no vender sin existencia, no vender productos dados de baja, no devolver
  más de lo vendido (P-09).

## 5. Fragmentación

Identificadores fijos de sucursal: A = `00000000-0000-0000-0000-00000000000a`, B = `…00b`.

### 5.1 Horizontal (primaria y derivada)

| Relación | Predicado | Fragmentos | Ubicación |
|---|---|---|---|
| `sale` | `store_id = A` / `store_id = B` | `sale_A`, `sale_B` | Sucursal A / B |
| `stock` (parte operativa) | `store_id = A` / `= B` | `stock_A`, `stock_B` | Sucursal A / B |
| `user_account` | `store_id = A` / `= B` | | Sucursal A / B |
| `resupply` | `store_id = A` / `= B` | | Sucursal A / B |
| `sale_detail` | **derivada**: `sale_detail ⋉ sale_X` | `sale_detail_A`, `sale_detail_B` | Con su venta |
| `return`, `return_detail` | **derivada** de `sale` / `sale_detail` | | Con su venta |

Los fragmentos son **completos** (toda venta pertenece a una sucursal), **disjuntos** (los `CHECK` impiden que una
fila esté en dos fragmentos) y se **reconstruyen** con unión: `sale = sale_A ∪ sale_B`.

En Central la reconstrucción es una **tabla particionada cuyas particiones son tablas foráneas**:

```sql
CREATE TABLE global.sale (...) PARTITION BY LIST (store_id);
CREATE FOREIGN TABLE global.sale_a PARTITION OF global.sale
    FOR VALUES IN ('00000000-0000-0000-0000-00000000000a') SERVER suc_a OPTIONS (table_name 'sale');
CREATE FOREIGN TABLE global.sale_b PARTITION OF global.sale
    FOR VALUES IN ('00000000-0000-0000-0000-00000000000b') SERVER suc_b OPTIONS (table_name 'sale');
```

La condición de cada partición es el predicado de fragmentación, por eso el planificador **poda** los fragmentos
que no necesita: `WHERE store_id = A` solo consulta la Sucursal A (P-03) y sigue funcionando aunque B esté caída (P-07).
`sale_detail` no tiene `store_id` (fragmentación derivada), así que se reconstruye con una vista `UNION ALL`.

### 5.2 Vertical: `customer`

| Fragmento | Columnas | Ubicación |
|---|---|---|
| `customer_general` | **customer_id**, first_name, last_name, rfc | Central (maestro) y replicado a sucursales |
| `customer_contact` | **customer_id**, phone_number, email | Solo Central |

Reconstrucción por la clave común: `customer = customer_general ⟕ customer_contact` (vista `customer`, P-05).
Justificación: la caja necesita nombre y RFC para asociar la venta; el teléfono y el correo son datos personales que
solo usa la administración y no deben copiarse a cada sucursal.

### 5.3 Mixta: `stock`

Relación global: `stock(store_id, product_id, balance, min_stock, max_stock)`.

| Fragmento | Definición | Ubicación |
|---|---|---|
| `stock_A` | `π[store_id, product_id, balance](σ[store_id = A](stock))` | Sucursal A |
| `stock_B` | `π[store_id, product_id, balance](σ[store_id = B](stock))` | Sucursal B |
| `stock_plan` | `π[store_id, product_id, min_stock, max_stock](stock)` | Central |

Reconstrucción: `stock = (stock_A ∪ stock_B) ⋈ stock_plan` por `(store_id, product_id)` — vista `v_stock` en Central
(P-05), que además marca los productos bajo el mínimo. La existencia cambia en cada venta y debe ser local; los
niveles mínimo y máximo los define la administración central.

### 5.4 Tabla de ubicación

| Entidad / fragmento | Central | Distribuidor | Sucursal A | Sucursal B | Mecanismo |
|---|:-:|:-:|:-:|:-:|---|
| supplier, store, product | maestro | réplica | réplica | réplica | Replicación lógica en cascada |
| customer_general | maestro | réplica | réplica | réplica | Replicación lógica (fragmento vertical) |
| customer_contact | ✔ | | | | Solo Central |
| stock_plan | ✔ | | | | Solo Central (fragmento mixto) |
| stock (balance) | consulta remota | | `σ A` | `σ B` | Fragmento horizontal/mixto |
| sale, sale_detail, return, return_detail | consulta remota + copia `rep_*` | | `σ A` | `σ B` | Horizontal (+ derivada) |
| user_account, resupply | consulta remota | | `σ A` | `σ B` | Horizontal |

## 6. Estrategia de replicación

### 6.1 Equivalencia con la arquitectura pedida

| Enunciado (SQL Server) | Implementación (PostgreSQL) |
|---|---|
| Publisher | `pub_catalogo` en `cadena_central` (`CREATE PUBLICATION`) |
| Distributor en otra instancia | Instancia `distribuidor`: se suscribe a Central (`sub_central`) y **re-publica** (`pub_distribucion`) — replicación lógica en cascada |
| Base `distribution` con comandos pendientes | Un **slot de replicación** por sucursal en el distribuidor: retiene el WAL que esa sucursal no ha confirmado |
| Suscriptor | `sub_catalogo_a`, `sub_catalogo_b` en cada sucursal |
| Instantánea inicial | `copy_data = true` al crear la suscripción |
| Log Reader + Distribution Agent | Procesos *walsender* (emisor) y *logical replication apply worker* (aplicador) |
| Servidores vinculados | `postgres_fdw` (servidores `suc_a`, `suc_b`) |

Diferencia real: en PostgreSQL las suscripciones son siempre de **extracción (pull)**: el suscriptor abre la conexión
hacia el distribuidor. Por eso cada sucursal necesita llegar al puerto del distribuidor.

### 6.2 Configuración

```sql
-- Central (wal_level = logical)
CREATE ROLE replicador WITH LOGIN REPLICATION PASSWORD '…';
CREATE PUBLICATION pub_catalogo FOR TABLE supplier, store, product, customer_general;

-- Distribuidor
CREATE SUBSCRIPTION sub_central CONNECTION 'host=central … user=replicador' PUBLICATION pub_catalogo;
CREATE PUBLICATION pub_distribucion FOR TABLE supplier, store, product, customer_general;

-- Cada sucursal
CREATE SUBSCRIPTION sub_catalogo_a CONNECTION 'host=distribuidor … dbname=distribucion' PUBLICATION pub_distribucion;
```

Decisiones:

- **Transaccional y continua**, en una sola dirección (Central → sucursales). El catálogo tiene un único dueño, así
  que no puede haber conflictos de escritura; las sucursales no lo modifican (triggers de solo lectura).
- **Tablas creadas antes** en cada nodo con el mismo script (`sql/comun/01_catalogo.sql`): la replicación lógica copia
  filas, no estructura.
- **Qué NO se replica:** ventas e inventario. Son datos que se escriben en cada sucursal; replicarlos hacia Central en
  dos sentidos traería conflictos. Central los lee en vivo (`postgres_fdw`) y guarda copias para reportes.
- **Límite de retención:** `max_slot_wal_keep_size = 2GB`. Si una sucursal pasa tanto tiempo desconectada que su slot
  supera ese tamaño, el slot se invalida y la sucursal debe re-sincronizarse (recrear la suscripción). Sin el límite,
  una sucursal caída podría llenar el disco del distribuidor.

### 6.3 Evidencia (P-04)

Un `UPDATE` de precio y un `INSERT` de producto en Central aparecieron en el distribuidor y en ambas sucursales en
**~0.7 s**. `pg_stat_replication` en el distribuidor muestra un emisor por sucursal en estado `streaming` con
`replay_lag` de milisegundos. Una modificación local del catálogo en la sucursal es rechazada.

## 7. Consultas distribuidas y transacciones

### 7.1 Consultas distribuidas (Central)

| Objeto | Qué hace |
|---|---|
| `suc_a.*`, `suc_b.*` | Tablas foráneas importadas de cada sucursal (`IMPORT FOREIGN SCHEMA`) con el rol de solo lectura `central_lector` |
| `global.sale`, `global.stock` | Relaciones globales particionadas por sucursal (reconstrucción horizontal con poda) |
| `global.sale_detail` | Reconstrucción derivada (`UNION ALL`) |
| `v_stock` | Reconstrucción de la fragmentación mixta |
| `v_reporte_ventas` | **Reporte consolidado en vivo** por sucursal y día |
| `consolidar_ventas()` | Copia a `rep_sale`/`rep_sale_detail` lo nuevo de cada sucursal; cada sucursal en su propia subtransacción: si una falla se registra en `rep_bitacora` y la otra se consolida igual |
| `v_reporte_ventas_local` | Reporte consolidado sobre las copias: **disponible aunque una sucursal esté caída**, posiblemente atrasado |

`postgres_fdw` envía los filtros a la sucursal (*push-down*): en P-03 el plan muestra
`Remote SQL: SELECT NULL FROM public.sale WHERE ((store_id = '…a'))` y un solo `Foreign Scan`.

`consolidar_ventas()` **no** es una transacción distribuida: lee de las sucursales y escribe solo en Central, por
lo que no necesita *two-phase commit*. Si se repite, `ON CONFLICT DO NOTHING` evita duplicados (P-03, P-08).

### 7.2 Transacción de venta (`registrar_venta`, en cada sucursal)

1. Valida usuario, cliente (RFC opcional), formato y cantidades.
2. Agrupa las partidas por SKU y obtiene producto y **precio vigente**; rechaza productos inexistentes o dados de baja.
3. Inserta `sale`.
4. Bloquea las filas de `stock` de esos productos **en orden de `product_id`** (`SELECT … FOR UPDATE`) para que dos
   ventas con los mismos productos no se interbloqueen.
5. Descuenta con un `UPDATE` **condicionado** (`WHERE balance >= amount`); si alguna partida no alcanzó, lanza
   `VT006` y **toda** la venta se revierte.
6. Inserta `sale_detail` con el precio del momento.

Todo ocurre dentro de una sola transacción local: o queda la venta completa con sus existencias descontadas, o no
queda nada (P-09: ventas y existencias iguales antes y después de un intento fallido).

### 7.3 Operaciones locales vs. dependientes de otros nodos

| Operación | Nodo | ¿Depende de otro nodo? |
|---|---|---|
| Registrar venta, devolución, reabasto; consultar existencias y ventas propias; validar usuario | Sucursal | **No** — sigue funcionando sin red |
| Consultar el catálogo | Sucursal | No (copia local), pero puede estar **desactualizado** durante una partición |
| Modificar catálogo, clientes, niveles mín/máx | Central | No para escribir; la propagación depende del distribuidor y la red |
| Reporte consolidado en vivo, `v_stock`, `global.*` sin filtro | Central | **Sí**, de ambas sucursales |
| Consultas `global.*` filtradas por una sucursal | Central | Solo de esa sucursal |
| `consolidar_ventas()` | Central | Sí, pero tolera la falta de una sucursal |
| Reporte sobre copias (`v_reporte_ventas_local`) | Central | No |

## 8. Pruebas de concurrencia (P-06)

Producto `LAC-002` con **1 unidad**; dos cajas venden 1 unidad con medio segundo de diferencia.

| Caso | Mecanismo | Resultado |
|---|---|---|
| 1 | `venta_ingenua`: lee la existencia sin bloqueo, espera 3 s y escribe `balance = leído − 1` (READ COMMITTED) | **Ambas ventas pasan**: 2 unidades vendidas de 1. Actualización perdida. La vista `v_auditoria_stock` (entradas − vendido + devuelto) la detecta con `diferencia = 1` |
| 2 | `registrar_venta`: `FOR UPDATE` + `UPDATE … WHERE balance >= amount` | La segunda caja **espera ~2.6 s** el bloqueo, re-evalúa la condición sobre el valor ya confirmado y se rechaza (`Existencias insuficientes`). Una sola venta |
| 3 | `venta_ingenua` dentro de transacciones **SERIALIZABLE** | PostgreSQL (SSI) detecta la dependencia y aborta la segunda con `could not serialize access`; la aplicación debería reintentar |

Conclusión: la consistencia del inventario no se obtiene "gratis" con transacciones; requiere bloquear lo que se lee
para decidir (caso 2) o un nivel de aislamiento que detecte el conflicto (caso 3). El caso 2 es el elegido porque no
obliga a reintentar.

## 9. Plan, resultados y evidencias de pruebas

Ejecutar: `infra/instalar.sh && pruebas/ejecutar.sh`. Cada archivo de `evidencias/` contiene el nodo, la consulta,
la hora y el resultado.

| ID | Escenario | Resultado esperado | Resultado obtenido | Evidencia |
|---|---|---|---|---|
| P-01 | Venta en Sucursal A | Aparece en el fragmento de A y el inventario se actualiza | ✔ Venta de 2 partidas; ABR-001 56→54, BEB-002 38→35; auditoría con diferencia 0 | [P-01](../evidencias/P-01.txt) |
| P-02 | Venta en Sucursal B | Se registra en B sin confundirse con A | ✔ En B solo hay ventas de B; insertar una venta de A en B viola el `CHECK`; en Central cada venta está en su partición | [P-02](../evidencias/P-02.txt) |
| P-03 | Ventas consolidadas | Integra ambas sin duplicados | ✔ Totales en vivo = suma de los locales; 62 filas = 62 `sale_id` distintos; poda de particiones visible en el plan | [P-03](../evidencias/P-03.txt) |
| P-04 | Modificar un producto en Central | Se propaga al suscriptor | ✔ Cambio visible en distribuidor y ambas sucursales en ~0.7 s; la sucursal no puede modificar el catálogo | [P-04](../evidencias/P-04.txt) |
| P-05 | Reconstruir entidad vertical | El JOIN por la clave común recupera los atributos | ✔ 15 generales + 15 contactos = 15 clientes completos; en sucursal no existe `customer_contact`; `v_stock` reconstruye la mixta | [P-05](../evidencias/P-05.txt) |
| P-06 | Concurrencia con existencia limitada | Se evita o identifica la inconsistencia | ✔ Identificada (caso 1) y evitada (casos 2 y 3) | [P-06](../evidencias/P-06.txt) |
| P-07 | Interrumpir la comunicación | Se documenta qué falla, continúa o queda pendiente | ✔ Ver sección 10 | [P-07](../evidencias/P-07.txt) |
| P-08 | Restablecer la comunicación | Sincronización o intervención documentada | ✔ Sincronización **automática** en ~14 s; catálogo idéntico (MD5) en los 4 nodos; copias = fragmentos | [P-08](../evidencias/P-08.txt) |
| P-09 | Producto inexistente / sin existencias | Las validaciones impiden la operación | ✔ Producto inexistente, dado de baja, cantidad inválida, usuario/cliente inexistente, FK, `CHECK` de existencia y de fragmento, devolución excesiva: todos rechazados; nada parcial queda escrito | [P-09](../evidencias/P-09.txt) |

### Bitácora de errores y correcciones

| Problema encontrado | Corrección |
|---|---|
| La replicación lógica no crea tablas; la primera suscripción no tenía dónde copiar | Script común del catálogo (`sql/comun/01_catalogo.sql`) ejecutado en los 4 nodos antes de suscribir |
| Los includes `\ir` de psql no funcionan si el script llega por la entrada estándar | `infra/sql.sh` copia la carpeta `sql/` al contenedor y ejecuta con `-f` |
| Borrar en Central un producto vendido dejaría ventas huérfanas en la sucursal (la replicación no revisa FK del suscriptor) | Trigger que prohíbe `DELETE` en el catálogo de Central + baja lógica `active` |
| Primera versión de la venta: leer existencia y luego escribir → sobreventa bajo concurrencia | `FOR UPDATE` en orden fijo + `UPDATE` condicionado (P-06) |
| Una sucursal caída abortaba toda la consolidación | Cada sucursal en su propio bloque `BEGIN … EXCEPTION` con registro en `rep_bitacora` |
| (Versión previa en SQL Server) el agente de distribución quedó colgado tras reconectar y hubo que reiniciarlo a mano | En PostgreSQL `wal_receiver_timeout`/`wal_sender_timeout = 30s` detectan la conexión muerta y el aplicador se reconecta solo (P-08) |

## 10. Análisis de disponibilidad, consistencia, concurrencia y CAP

### 10.1 Qué pasó durante la partición (P-07: Sucursal B aislada)

| Operación | Resultado |
|---|---|
| Central cambia el precio de LAC-001 (28.50 → 30.00) | ✔ Se confirma en Central |
| Distribuidor y Sucursal A reciben el cambio | ✔ En segundos |
| Sucursal B recibe el cambio | ✘ **Queda pendiente**: el slot `sub_catalogo_b` del distribuidor retiene 264 bytes sin entregar |
| Sucursal B registra una venta | ✔ **Sigue operando**, pero cobra el **precio anterior** (28.50) |
| Sucursal A registra una venta | ✔ Con el precio nuevo |
| Central: reporte consolidado en vivo | ✘ Falla en ~35 ms: `could not connect to server "suc_b"` |
| Central: ventas de A (`global.sale WHERE store_id = A`) | ✔ La poda evita contactar a B |
| Central: `consolidar_ventas()` | A ✔, B registrado como `ERROR 08001` en la bitácora |
| Central: reporte sobre copias | ✔ Disponible, con B **atrasado** |

### 10.2 Recuperación (P-08)

Al reconectar, el aplicador de B se reconectó por su cuenta y recibió el cambio pendiente en ~14 s; los slots
volvieron a 0 bytes pendientes. La siguiente consolidación trajo la venta hecha por B durante la partición. Las
huellas MD5 del catálogo son idénticas en los cuatro nodos y las copias de Central coinciden con los fragmentos.
**No hizo falta intervención manual.** La intervención sí sería necesaria si la partición excede la retención del
slot (`max_slot_wal_keep_size`): habría que recrear la suscripción de esa sucursal.

### 10.3 Teorema CAP

Ante una partición (P) no se puede tener a la vez consistencia (C) y disponibilidad (A). Las decisiones fueron
distintas según el dato:

- **Ventas e inventario → CP local, sin conflicto.** Cada fragmento tiene un único dueño (su sucursal), así que la
  sucursal puede seguir escribiendo con consistencia total sobre sus propios datos: la partición no le afecta.
- **Catálogo en la sucursal → AP.** La sucursal sigue vendiendo con su copia aunque esté atrasada. Se sacrifica
  consistencia temporal (B cobró 28.50 cuando el precio ya era 30.00) a cambio de no detener la caja. La
  consistencia es **eventual**: al volver la red, la copia converge sola. Para el negocio es preferible vender a un
  precio viejo unos minutos que no vender.
- **Reporte en vivo de Central → CP.** Prefiere fallar a mostrar un total incompleto.
- **Reporte sobre copias → AP.** Siempre responde, pero puede estar atrasado; la bitácora indica desde cuándo.

La replicación aquí es **asíncrona**: Central confirma sin esperar a las sucursales. Una replicación síncrona
habría dado consistencia fuerte del catálogo, pero cualquier sucursal caída habría bloqueado los cambios en Central.

### 10.4 Concurrencia

Ver sección 8. Las transacciones son locales a cada sucursal; no se usan transacciones distribuidas, así que no
hay *two-phase commit* ni riesgo de transacciones en duda.

## 11. Limitaciones, conclusiones y posibles mejoras

**Limitaciones**

- Las pruebas se hicieron con los cuatro servidores en una máquina y una red virtual; la latencia real entre
  ciudades será mayor (los mecanismos son los mismos, ver `DESPLIEGUE.md`).
- Durante una partición, la sucursal vende con precios posiblemente desactualizados.
- Los clientes solo se dan de alta en Central; una sucursal desconectada no puede registrar clientes nuevos (vende como "público en general").
- `consolidar_ventas()` se ejecuta a mano; no hay programación automática.
- No hay transacciones distribuidas: una operación que debiera modificar dos nodos a la vez (p. ej. un traspaso de
  mercancía entre sucursales) no está implementada.
- Contraseñas del laboratorio en `infra/config.env`.

**Conclusiones**

- Fragmentar por dueño del dato (cada sucursal dueña de sus ventas e inventario, Central dueña del catálogo) eliminó
  los conflictos de escritura y permitió que las sucursales operen sin red.
- Usar los predicados de fragmentación como `CHECK` y como límites de partición dio a la vez integridad (no entran
  filas ajenas) y eficiencia (Central solo consulta el nodo necesario, incluso con otro nodo caído).
- Replicación, consultas remotas y transacciones son mecanismos distintos con garantías distintas: la replicación
  entrega el catálogo de forma eventual, `postgres_fdw` da datos frescos pero solo si hay red, y la transacción de
  venta garantiza atomicidad solo dentro de la sucursal.
- La concurrencia mostró que una transacción no basta para proteger el inventario: hay que bloquear lo que se lee.

**Posibles mejoras**

- Programar `consolidar_ventas()` con `pg_cron`, o replicar las ventas de cada sucursal hacia Central con otra
  publicación (cada sucursal publica sus fragmentos, sin conflictos porque los UUID no chocan).
- Traspasos entre sucursales con transacciones distribuidas (`PREPARE TRANSACTION`) o con un patrón saga.
- Registro de clientes en sucursal con replicación hacia Central.
- Alertas cuando el slot de una sucursal crezca demasiado.

## 12. Anexos

### Scripts (orden de ejecución)

| # | Nodo | Script |
|---|---|---|
| 1 | Todos | `infra/levantar.sh` (contenedores) |
| 2 | Central | `sql/central/01_esquema.sql` (incluye `sql/comun/01_catalogo.sql`) |
| 3 | Central | `sql/central/02_datos.sql` |
| 4 | Sucursales | `sql/sucursal/01_esquema.sql` (`-v SUC=a|b`), `sql/sucursal/02_funciones.sql` |
| 5 | Central | `sql/central/03_publicacion.sql` |
| 6 | Distribuidor | `sql/distribuidor/01_distribuidor.sql` |
| 7 | Sucursales | `sql/sucursal/04_suscripcion.sql` |
| 8 | Sucursales | `sql/sucursal/03_datos.sql` (cuando el catálogo ya llegó) |
| 9 | Central | `sql/central/04_consultas_distribuidas.sql` |
| — | — | `pruebas/ejecutar.sh` |

### Reproducir la solución

```bash
git clone https://github.com/Fulish-code/bdd-proyecto-integrador.git
cd bdd-proyecto-integrador
infra/instalar.sh          # ~1 min: crea los 4 nodos, replica y carga datos
pruebas/ejecutar.sh        # ~1.5 min: P-01 … P-09 → evidencias/
```

Requisitos: Linux con `podman` (o Docker cambiando el comando). Conexión con pgAdmin/DBeaver/psql:
`localhost:5441` (central), `5442` (distribuidor), `5443` (sucursal A), `5444` (sucursal B), usuario `postgres`.
