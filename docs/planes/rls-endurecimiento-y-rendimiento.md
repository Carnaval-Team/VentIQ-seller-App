# RLS: cierre de exposición y rendimiento — plan de implementación

## Goal

Al terminar, ninguna tabla de `public` es lectura/escritura libre para `anon`, y toda policy
sobre una tabla grande evalúa el permiso **una vez por consulta** (patrón `InitPlan`), no una vez
por fila. Concretamente: `anon` sin `INSERT/UPDATE/DELETE` en ninguna tabla de negocio; las 6
tablas grandes con RLS real acotado por tienda; las 68 tablas sin RLS triadas y cerradas o
declaradas públicas con motivo. Cada policy nueva debe tener un `EXPLAIN` que demuestre el
patrón O(1) antes de darse por buena.

**Non-goals:** no se reescriben las RPC `SECURITY DEFINER` que ya funcionan, no se toca el modelo
de datos más allá de añadir `id_tienda` donde falta, no se cambia el flujo de autenticación, y no
se hace limpieza de datos históricos.

## Progress

| Phase | Status |
|---|---|
| 1. Contener `anon` | done |
| 2. Denormalizar `id_tienda` en 4 tablas hijas | done |
| 3. Encender policies O(1) en esas 4 tablas | done |
| 4. Inventario y clientes | done |
| 5. Las 68 tablas sin RLS + limpieza de índices | done |

Current phase: — · Recommended next: aplicar en `main`

> Executing agent: update this table at the end of your run and note any
> deviation from the plan in one line each, below this block.

### Ejecutado en newa (2026-12-04)

Las cinco fases se aplicaron en el proyecto de debug `qhprswhhfasrikhawjoz`, no en
`main`. Script consolidado para main: `sql_updates/rls_endurecimiento_newa_a_main.sql`.

Evidencia medida en newa tras aplicar:

| Chequeo | Resultado |
|---|---|
| Tablas de `public` sin RLS | 0 de 261 |
| Policies con rol `PUBLIC` | 0 |
| `anon` leyendo `app_dat_operaciones` / `app_dat_pago_venta` | permission denied |
| `anon` con INSERT/UPDATE/DELETE | 0 tablas |
| `EXPLAIN` como `authenticated` de `app_dat_pago_venta` | `InitPlan` + `Index Only Scan`, 7,1 ms |
| Dueño de tienda 4 ve en `app_dat_pago_venta` | 42 filas (las 42 de su tienda), 0 ajenas |
| Trigger de relleno en INSERT de inventario | `id_tienda` 3 derivado de `id_ubicacion` 2 |
| Índices duplicados | 0 |

### Desviaciones del plan (una línea cada una)

- **No se eliminó `idx_estado_operacion_operacion`**: tiene 79.144 scans, no es duplicado muerto; el plan lo listaba por error.
- **`idx_venta_tpv` sí se eliminó** pese a 1.807 scans, porque su definición es idéntica a `idx_operacion_venta_tpv` y el superviviente asume las consultas.
- **23 policies siguen con `fn_config_tienda_puede_leer(<fila>)`**: todas en tablas de ≤614 filas (coste < 1 ms); convertir válvulas con funciones anidadas exige revisar cada predicado.
- **No se revocó `anon SELECT` globalmente**: 158 tablas conservan el GRANT, pero es inerte porque RLS no tiene ninguna policy que aplique a `anon`. Se mantiene para no romper `provincias`/`municipios`.
- **Residuo de clientes en newa: 69 de 99** (perfil distinto al de main, donde son 6.681 de 115.748).
- **Las 16 tablas sin RLS del schema `carnavalapp`** quedaron fuera: `pgrst.db_schemas = public, channel_tv`, así que no están expuestas por PostgREST.

## Decisions & context

### Lo que ya se hizo (no repetir)

`app_dat_operaciones` (188.299 filas) quedó resuelto el 2026-12-04:

- Policy SELECT pasó de `fn_config_tienda_puede_leer(id_tienda)` (per-row, >8 s) a
  `id_tienda = ANY (ARRAY(SELECT fn_config_tiendas_legibles()))` → `EXPLAIN` real con
  `InitPlan 1` (150 filas, 8.5 ms) y **354 ms** de ejecución total.
- Scripts: `sql_updates/fix_rls_operaciones_por_tienda.sql`,
  `sql_updates/fix_busqueda_transaccion_carnaval_observaciones.sql`,
  `sql_updates/fix_rls_operaciones_seguimiento.sql`.
- Índice `idx_operaciones_obs_trgm` (GIN trigram, 10 MB) creado para el `ILIKE` de Carnaval.

### Regla de oro (la razón de todo este plan)

Una policy **no puede llamar a una función con un argumento que dependa de la fila**.
PostgreSQL no puede cachear ese resultado y ejecuta la función N veces. Y si la función es
`SECURITY DEFINER`, además no se puede inline: cada llamada es opaca. Medido:

| Escenario | Tiempo |
|---|---|
| `app_dat_operaciones` sin RLS (rol con `rolbypassrls`) | 160 ms |
| Un solo subplan correlacionado sobre 188.573 filas | 552 ms |
| La policy vieja (~11 subconsultas por fila) | > 8 s → timeout 57014 |
| `id_tienda = ANY (ARRAY(SELECT fn()))` | InitPlan 1 vez + 48 ms |

**Ojo con el editor SQL:** entra como rol con `rolbypassrls = true`. Un `EXPLAIN` hecho ahí
**no muestra la policy** y no sirve para verificar RLS. Hay que ejecutar autenticado:

```sql
begin;
select set_config('request.jwt.claims','{"sub":"<uuid>","role":"authenticated"}', true);
set local role authenticated;
explain (analyze, costs off) <consulta>;
rollback;
```

### Estado medido de las tablas grandes (2026-12-04)

| Tabla | Filas | Columna de tienda | Policy actual |
|---|---|---|---|
| app_dat_inventario_productos | 486.862 | **no** (solo `id_ubicacion`) | `true` ALL, `{PUBLIC}` |
| app_dat_estado_operacion | 336.095 | **no** (solo `id_operacion`) | `true` ALL, `{PUBLIC}` |
| app_dat_extraccion_productos | 260.269 | **no** (solo `id_operacion`) | `true` ALL, `{PUBLIC}` |
| app_dat_operacion_venta | 140.976 | `id_tpv` | `true` ALL, `{PUBLIC}` |
| app_dat_pago_venta | 138.892 | no (`id_operacion_venta`) | `true` ALL + `pago_venta_admin_select` (per-row, dormida) |
| app_dat_clientes | 107.195 | **no** (ninguna) | `true` ALL, `{PUBLIC}` |

`anon` tiene `SELECT/INSERT/UPDATE/DELETE` en las seis. Con la anon key (va en el binario del
cliente) cualquiera lee y borra inventario, ventas, pagos y clientes de las 150 tiendas.

### Recorridos de join verificados

- `app_dat_estado_operacion.id_operacion` → `app_dat_operaciones.id` (FK real)
- `app_dat_extraccion_productos.id_operacion` → `app_dat_operaciones.id` (FK real)
- `app_dat_operacion_venta.id_tpv` → `app_dat_tpv.id_tienda`
- `app_dat_pago_venta.id_operacion_venta` → `app_dat_operacion_venta.id_operacion`
- `app_dat_inventario_productos.id_ubicacion` → `app_dat_layout_almacen.id` → `app_dat_almacen.id_tienda`
- `app_dat_clientes` — sí hay camino, por cinco vías, pero con cobertura parcial:
  1. `app_dat_operacion_venta.id_cliente` → `id_tpv` → `app_dat_tpv.id_tienda` — cubre 108.865
  2. `app_dat_liquidacion_cxc.id_cliente` → `id_tienda` — 5 filas, sin aporte real
  3. `app_dat_obligacion_linea_v1.id_cliente` → `id_tienda` — 0 filas
  4. `app_mkt_eventos_fidelizacion.id_cliente` → `id_tienda` — 0 filas
  5. **NO USAR** `app_dat_cliente_cxc.codigo_cliente`: `id=3` guarda `CLI391E7EECDF44`, que casa
     con **215** filas de `app_dat_clientes` (código genérico o colisión del hash). Unir por ahí
     asigna 202 clientes reales a la tienda 179 y produce "cliente en varias tiendas" donde no
     lo hay. Verificado: por venta, **0** clientes están en más de una tienda.

### Cobertura real del backfill (medida 2026-12-04)

**Clientes** (115.748 filas):

| Resultado | Clientes |
|---|---|
| Resuelven a exactamente 1 tienda | 108.865 |
| **Sin tienda derivable** | **6.681** |
| En más de una tienda (por venta) | **0** |

El modelo "cliente por tienda" es viable. El 5,8% sin tienda son clientes sin ninguna venta:
no hay vía fiable, porque las otras tres tablas con `id_tienda` (liquidación, obligación,
marketing) tienen 5, 0 y 0 filas respectivamente.

**Inventario** (488.817 filas):

| Resultado | Filas |
|---|---|
| Resuelven a tienda vía `id_ubicacion → layout_almacen → almacen` | 483.086 |
| **`id_ubicacion` huérfana** (no existe en `app_dat_layout_almacen`) | **5.731** |

Es decir: sí se llega al `id_tienda` en ambos casos, pero no en el 100%. El plan debe decidir qué
pasa con los residuos, no asumir cobertura total.

### Índices duplicados ya detectados (fase 5)

| Tabla | Índice muerto/duplicado | Tamaño |
|---|---|---|
| app_dat_operaciones | `idx_operaciones_compuestas` == `idx_operaciones_tienda_fecha` | 8 MB |
| app_dat_estado_operacion | `idx_estado_op_op_created` == `idx_estado_operacion_actual` | — |
| app_dat_estado_operacion | `idx_estado_operacion_operacion` (prefijo de los anteriores) | — |
| app_dat_operacion_venta | `idx_venta_tpv` == `idx_operacion_venta_tpv` | — |

### Clientes que tocan estas tablas directo

125 llamadas `.from(...)` en 4 apps (`ventiq_app`, `ventiq_admin_app`, `ventiq_superadmin`,
`ventiq_marketplace`). Por eso ninguna fase puede cerrar una tabla sin smoke test de las apps
afectadas. El marketplace usa `signInWithPassword`: exige login, no necesita `anon`.

### Restricciones

- Cluster `main` = producción. El MCP conecta como `supabase_read_only_user`: **no puede aplicar
  DDL**. Todo script lo ejecuta el usuario en el SQL Editor.
- `statement_timeout` de `authenticated` = **8 s**. Es el presupuesto real de toda policy.
- Convención de scripts: `sql_updates/<nombre>.sql`, aditivos e idempotentes, con preflight y
  bloque de verificación de solo lectura al final.
- Migraciones aditivas primero, cliente recompilado después, y nunca asumir que un script está
  aplicado en el remoto.

### Leer antes de empezar

`sql_updates/fix_rls_operaciones_por_tienda.sql` (el patrón a copiar),
`sql_updates/fn_config_tienda_puede_leer_g2.sql` (la función vieja y su semántica),
`sql_updates/fn_config_tienda_helpers_aditivos.sql`, `AGENTS.md` (reglas de verificación).

## Execution rule

At the start of each phase, verify this plan against the live repo and any
deviations recorded above. Do not reopen settled decisions without new evidence.
If an assumption is invalidated, update this file and say so.

Regla adicional para este plan: **ninguna policy se da por buena sin un `EXPLAIN` ejecutado como
`authenticated`** que muestre `InitPlan` o un `Index Cond` barato. Un plan sacado desde el editor
SQL (que salta RLS) no cuenta como verificación.

---

## Phase 1 — Contener `anon`

**Goal:** `anon` deja de poder escribir en cualquier tabla de negocio de `public`.

**Build:**
- (new) `sql_updates/rls_f1_revocar_anon.sql`
  - `REVOKE INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public FROM anon;` protegido por un
    preflight que liste las tablas afectadas y un bloque de verificación posterior.
  - `ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE INSERT, UPDATE, DELETE ON TABLES FROM anon;`
    para que las tablas nuevas no nazcan abiertas.
  - `REVOKE CREATE ON SCHEMA public FROM anon;`
- No se revoca `SELECT` en esta fase: hay que auditar antes qué lee el marketplace sin sesión.

**Checklist:**
- [ ] Preflight imprime las tablas que perderán escritura
- [ ] Script aplicado por el usuario en el SQL Editor
- [ ] Verificación: 0 tablas con escritura para `anon`
- [ ] Smoke test de login + venta en `ventiq_app` y `ventiq_admin_app`

**Exit criteria:**
- Esta consulta devuelve **0 filas**:
  ```sql
  select c.relname, p.priv
  from pg_class c join pg_namespace n on n.oid=c.relnamespace
  cross join (values ('INSERT'),('UPDATE'),('DELETE')) p(priv)
  where n.nspname='public' and c.relkind='r'
    and has_table_privilege('anon','public.'||c.relname,p.priv);
  ```
- Desde `ventiq_admin_app`: `flutter test --no-pub test/app_compile_test.dart`
- Desde `ventiq_app`: `flutter test --no-pub test/home/app_compile_test.dart`
- Una venta real y una confirmación de pago Carnaval siguen funcionando.

**Open questions:** none.

---

## Phase 2 — Denormalizar `id_tienda` en las 4 tablas hijas

**Goal:** `app_dat_estado_operacion`, `app_dat_extraccion_productos`, `app_dat_operacion_venta` y
`app_dat_pago_venta` tienen `id_tienda` poblado y mantenido, **sin cambiar todavía ningún acceso**.

Esta fase es aditiva y reversible: no enciende RLS. Existe porque sin `id_tienda` la única policy
posible es un join por fila, que es exactamente el error que costó 8 s.

**Build:**
- (new) `sql_updates/rls_f2_denormalizar_id_tienda.sql`
  - `ALTER TABLE ... ADD COLUMN IF NOT EXISTS id_tienda bigint;` en las cuatro.
  - Backfill por lotes (no un `UPDATE` de 336k filas de golpe; usar `WHERE id_tienda IS NULL LIMIT 50000`
    en bucle para no inflar el WAL ni bloquear). Origen:
    - `app_dat_estado_operacion`, `app_dat_extraccion_productos` ← `app_dat_operaciones.id_tienda`
    - `app_dat_operacion_venta` ← `app_dat_tpv.id_tienda`
    - `app_dat_pago_venta` ← `app_dat_operacion_venta.id_tienda`
  - FK a `app_dat_tienda(id)` `NOT VALID` (validar aparte, fuera de la ventana).
  - Índice `(id_tienda)` en cada una, `CONCURRENTLY`.
  - Trigger `BEFORE INSERT` por tabla que rellene `id_tienda` desde el padre si viene NULL, para
    que las RPC viejas que no la mandan sigan funcionando.
- (new) `sql_updates/rls_f2_verificar.sql` — solo lectura.

**Checklist:**
- [ ] Columnas e índices creados (`indisvalid = true`)
- [ ] Backfill completo: 0 filas con `id_tienda IS NULL` en las cuatro
- [ ] Trigger verificado con un INSERT real que no mande `id_tienda`
- [ ] Coste revisado: `pg_relation_size` de cada tabla antes/después

**Exit criteria:**
- `select count(*) from <tabla> where id_tienda is null;` → 0 en las cuatro.
- `insert` de prueba (en transacción con `ROLLBACK`) sin `id_tienda` deja la fila con el valor
  derivado del padre.
- `EXPLAIN` de un `SELECT` con `where id_tienda = X` usa el índice nuevo.
- La app sigue vendiendo: no se tocó ninguna policy.

**Open questions:** none.

---

## Phase 3 — Encender policies O(1) en esas 4 tablas

**Goal:** las cuatro tablas quedan acotadas por tienda con el patrón `InitPlan`, y las policies
`true` para `{PUBLIC}` desaparecen.

**Build:**
- (new) `sql_updates/rls_f3_policies_tienda.sql`
  - `DROP POLICY` de las permisivas `true` (`"operacion venta"`, `"Open access to operacion_venta"`,
    `"pago venta all"`, `"Open access to pago_venta"`, `"estado operacion"`, `"operacion prodcuto"`).
  - `CREATE POLICY ... FOR SELECT TO authenticated USING (id_tienda = ANY (ARRAY(SELECT public.fn_config_tiendas_legibles())));`
    en las cuatro.
  - Escritura: `WITH CHECK` con `fn_config_tienda_puede_escribir(id_tienda)`, que ya existe.
  - Reutilizar `fn_config_tiendas_legibles()`; no crear un helper nuevo por tabla.
- (new) `sql_updates/rls_f3_verificar.sql`.

**Checklist:**
- [ ] Policies `true` eliminadas (consulta de verificación devuelve 0)
- [ ] Las cuatro policies nuevas usan el patrón de array
- [ ] `EXPLAIN` como `authenticated` de una consulta de pagos muestra `InitPlan` + `Index Cond`
- [ ] Smoke test de: venta, cobro, y el detalle de pago en el admin

**Exit criteria:**
- `pg_policies` no muestra ningún `qual = 'true'` con `roles = {PUBLIC}` en esas cuatro tablas.
- `EXPLAIN (ANALYZE)` de `select * from app_dat_pago_venta where id_operacion_venta = <id>`
  como `authenticated` termina en **< 100 ms** y muestra `InitPlan`.
- Un usuario de otra tienda recibe 0 filas (probar con dos JWT distintos).
- From `ventiq_app`: `flutter test --no-pub test/order_usd_payments_test.dart`
- From `ventiq_admin_app`: `flutter test --no-pub test/app_compile_test.dart`

**Open questions:** none.

---

## Phase 4 — Inventario y clientes

**Goal:** `app_dat_inventario_productos` (486k) y `app_dat_clientes` (107k) dejan de ser lectura
libre, cada una por su camino.

**Build:**
- (new) `sql_updates/rls_f4_inventario_clientes.sql`
  - **Inventario:** añadir `id_tienda` con backfill desde
    `id_ubicacion → app_dat_layout_almacen → app_dat_almacen.id_tienda`. Trigger de relleno.
    Índice `(id_tienda)`. Policy con el patrón de array.
  - **Clientes:** añadir `id_tienda`, backfill desde la venta única de cada cliente. Policy con
    el patrón de array + `WITH CHECK` para el alta.
  - **Residuos:** ambos backfills dejan `id_tienda` NULL donde no hay camino. El script debe
    contarlos e imprimirlos, no fallar ni inventar un valor.
- (new) `sql_updates/rls_f4_verificar.sql`.
- Actualizar en el cliente las lecturas que hoy no filtran por tienda (usan el join actual), para
  que sigan siendo rápidas: `app_dat_clientes` en `ventiq_app/lib/services/admin_inventory_service.dart`
  y `ventiq_admin_app/lib/services/customer_service.dart`; `app_dat_inventario_productos` en
  `ventiq_admin_app/lib/services/inventory_service.dart`.

**Checklist:**
- [ ] Backfill completo salvo el residuo declarado; el script imprime los conteos exactos
- [ ] Residuos tratados según la decisión del blocker (5.731 inventario / 6.681 clientes)
- [ ] Policies O(1) con `EXPLAIN` verificado
- [ ] Lecturas del cliente filtran por tienda

**Exit criteria:**
- `EXPLAIN` como `authenticated` de la consulta de stock más usada: `InitPlan` + `Index Cond`,
  **< 200 ms**.
- Un usuario de otra tienda ve 0 filas en inventario y en clientes.
- El residuo da exactamente **5.731** en inventario y **6.681** en clientes. Cualquier otro número
  significa un join mal hecho (sospecha primero del código de `app_dat_cliente_cxc`).
- From `ventiq_admin_app`: `flutter test --no-pub test/service_inventory_test.dart test/app_compile_test.dart`
- From `ventiq_app`: `flutter test --no-pub test/home/app_compile_test.dart test/home/product_detail_phase5_test.dart`

**Open questions (blocker):** quedan dos residuos que ningún camino resuelve:

- **6.681 clientes sin venta** y sin otra vía fiable. Opciones: (a) `id_tienda` NULL y quedan
  invisibles hasta que compren — **recomendado**: es el estado efectivo hoy para ese 5,8%;
  (b) permitir lectura solo de las filas con `id_tienda IS NULL` a cualquier autenticado, que
  mantiene el acceso actual pero conserva el hueco; (c) repararlos a mano tienda por tienda.
  **Prohibido** usar `app_dat_cliente_cxc.codigo_cliente` como puente: casa 215 clientes con una
  sola fila.
- **5.731 filas de inventario con `id_ubicacion` huérfana.** Opciones: (a) quedan con
  `id_tienda` NULL e invisibles — recomendado, son historia sin ubicación viva; (b) auditar y
  remapear la ubicación antes de encender la policy.

**No empezar la fase sin elegir los dos.**

---

## Phase 5 — Las 68 tablas sin RLS + limpieza de índices

**Goal:** ninguna tabla de `public` queda sin RLS sin motivo escrito, y los índices duplicados
que solo encarecen escrituras desaparecen.

**Build:**
- (new) `sql_updates/rls_f5_triaje.sql` — clasifica las 68 en tres cubos con una tabla de
  decisión documentada: *cerrar* (datos de negocio: `app_dat_control_productos` 229k,
  `app_dat_operacion_transferencia` 4.6k, `app_dat_pago_venta_bkp_equiv` 1.3k, `hr_dat_asistencia`,
  `hr_dat_auditoria_salario`, `app_dat_turno_trabajadores`), *públicas con motivo*
  (`provincias`, `municipios`), *internas de servicio* (`app_mkt_function_logs`,
  `project_docs`, `ai_kb_docs`).
- (new) `sql_updates/rls_f5_habilitar.sql` — para el cubo "cerrar": `ENABLE ROW LEVEL SECURITY`
  **más su policy en el mismo archivo**, nunca RLS sin policy (bloquearía la tabla).
- (new) `sql_updates/rls_f5_indices_duplicados.sql` — `DROP INDEX CONCURRENTLY` de:
  `idx_operaciones_compuestas`, `idx_estado_op_op_created` (o `idx_estado_operacion_actual`),
  `idx_estado_operacion_operacion`, `idx_venta_tpv`. Verificar con `pg_stat_user_indexes` que el
  superviviente tiene scans antes de borrar.

**Checklist:**
- [ ] Tabla de triaje escrita y revisada antes de tocar nada
- [ ] Advisor `rls_disabled` sin tablas del cubo "cerrar"
- [ ] Índices duplicados eliminados; el superviviente conserva `idx_scan > 0`
- [ ] `pg_stat_user_indexes` revisado antes y después

**Exit criteria:**
- `get_issues(type: 'security')` no reporta `rls_disabled` sobre tablas del cubo "cerrar".
- `select count(*) from pg_indexes where schemaname='public' and indexname in (...)` → 0.
- From `ventiq_admin_app`: `flutter test --no-pub test/app_compile_test.dart`

**Open questions (blocker):** ¿`provincias`/`municipios` deben ser lectura pública sin sesión?
Si el marketplace las usa antes del login, van al cubo "públicas con motivo" con `anon SELECT`
explícito. Si no, se cierran como el resto.

---

## Después del plan

Ninguna fase se implementa sin que el usuario dé el "go". La fase 1 es la única sin decisiones
abiertas y la de mejor relación valor/riesgo: se puede ejecutar de inmediato.

```
Read docs/planes/rls-endurecimiento-y-rendimiento.md and build phase 1.
```

Contexto extra que el plan no puede saber: el MCP conecta como `supabase_read_only_user`, así que
los scripts los aplica el usuario en el SQL Editor; tú los escribes y verificas el resultado.
