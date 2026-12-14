# Aplicar las listas de precios por TPV (pase newa → main)

Orden obligatorio. Los scripts son **idempotentes**: reejecutarlos no rompe nada.
Todo lo de esta carpeta se probó en newa; en **main solo se lee por MCP**, así que
aquí se aplican como archivos.

## 0. Antes de nada

1. Comprobar el entorno con el volumen de datos, no con `cluster_name` (devuelve
   `main` en las dos conexiones):

   ```sql
   select (select count(*) from public.app_dat_tienda) as tiendas;  -- newa ~14, main ~154
   ```

2. Respaldo: `07_backup_app_dat_precio_tpv_main.sql` ya contiene las 4 filas de main
   de `app_dat_precio_tpv`. Guardarlo fuera del repo antes de tocar nada.

3. Verificar el estado actual de main:

   ```sql
   select pg_get_function_identity_arguments(p.oid) as args
   from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'fn_tasa_cambio';
   -- debe ser (text, text, bigint, timestamptz) con DEFAULT
   ```

## 1. Esquema (F1) — primero, sin clientes

| Orden | Archivo | Qué hace |
|---|---|---|
| 1 | `01_tablas_listas_precio.sql` | 4 tablas, RLS + FORCE, 12 policies, índices, índice único parcial de idempotencia, helpers de tienda |
| 2 | `02_helpers_listas_precio.sql` | redondeo D20, método/tasa, guardas 42501, `version`, historial, idempotencia |
| 3 | `03_rpc_gestion_listas.sql` | guardar, items, agregar categoría, ajuste %, asignar TPV, eliminar, historial, por producto, listar |
| 4 | `04_rpc_lectura_tpv.sql` | `fn_lista_precio_tpv`, `fn_resolver_precio_tpv` |

Sin esto, **no publicar** ningún cliente: la app del TPV pide `fn_lista_precio_tpv`
en cada sync y, si no existe, el bloqueo de caché vacía impide vender.

## 2. Catálogo y venta (F2)

| Orden | Archivo | Qué hace |
|---|---|---|
| 5 | `05_catalogo_precio_tpv.sql` | 4 funciones nuevas (`_v4`/`_v2`) y 5 recreadas con `precio_lista_cup/usd`, `origen_precio`, `id_lista` **al final** |

Las versiones nuevas no rompen a ningún cliente viejo: la función original sigue
intacta. Las recreadas conservan firma, `DEFAULT` y columnas previas en su orden.

## 3. Módulo viejo (F0)

| Orden | Archivo | Qué hace |
|---|---|---|
| 6 | `08_f0_neutralizar_modulo_viejo.sql` | `fn_admin_caja_precio_tpv_offline` pasa a lanzar `MODULO_RETIRADO` (`0A000`) |

No borra nada: solo cierra el hueco de la función `DEFINER` sin guardas de rol ni
tienda. El DROP es F8 y va aparte, con confirmación.

## 4. Reportes (F7)

| Orden | Archivo | Qué hace |
|---|---|---|
| 7 | `14_snapshot_venta_clasica.sql` | la venta **clásica** (`fn_registrar_venta_v3`) guarda `snapshot_precio`: sin esto, F7 solo reconoce las líneas producto-v1 |
| 8 | `11_reportes_cobrado.sql` | `obtener_ipv` y `fn_reporte_ventas_ganancias` pasan a lo cobrado **solo en líneas con snapshot de lista** |

Sin listas asignadas la salida es idéntica a la anterior (comprobado fila a fila en
newa y con los cuerpos de main byte a byte iguales). Va **después** de F2, porque
depende del contrato del snapshot.

## 5. Verificar

| Orden | Archivo | Qué hace |
|---|---|---|
| 9 | `13_endurecer_privilegios.sql` | quita `PUBLIC`/`anon` de todas las `fn_lista_precio_*` y deja `authenticated`+`service_role` |

Va al final **a propósito**: si se aplica antes de crear una función nueva, esa
nace abierta otra vez. Es idempotente, así que se puede reejecutar en cualquier
momento (en newa hizo falta: 8 funciones habían quedado ejecutables por `anon`).

Ejecutar `12_verificar_aplicado.sql` (paso 10, solo lectura). Debe devolver todas
las filas en `ok = true`. Comprueba: tablas con `FORCE RLS`, policies, funciones nuevas,
redondeo D20 contra los cuatro métodos, ausencia de `anon` en las RPC e índice de
idempotencia.

Casos funcionales con `ROLLBACK` (no dejan datos): `06_verificar_listas_precio.sql`.

## 6. Clientes y piloto

- Publicar `ventiq_admin_app` (F3) y `ventiq_app` (F4/F5a/F6) **después** de F1.
- La actualización obligatoria se publica con `10_publicar_version_obligatoria.sql`:
  hay que rellenar `v_version`/`v_build` con el `version:` real de `pubspec.yaml`
  antes de ejecutarlo. Si no se rellena, el script aborta a propósito.
- Piloto en main: asignar una lista a parte de los TPV y dejar otros sin lista para
  comparar. En newa está montado en la tienda 44 (lista «Piloto listas (dev)» →
  TPV 24; TPV 32 sin lista).
- Vuelta atrás del piloto: desactivar la lista (D19). Los TPV vuelven al precio
  general en el siguiente sync, sin tocar datos.

## 7. F8 — DROP del módulo viejo (destructivo, va al final)

Script listo: `09_retirar_modulo_viejo.sql`. **No se ejecuta solo**: exige la
confirmación en la misma sesión y aborta sin ella.

```sql
begin;
select set_config('lista_precio.f8_confirmado', 'si', true);
-- pegar aquí el contenido de 09_retirar_modulo_viejo.sql
```

Retira las 4 policies `m01_precio_tpv_*`, la tabla `app_dat_precio_tpv` y
`fn_m01_resolver_precio_tpv`, `fn_m01_guardar_precio_tpv`,
`fn_admin_caja_precio_tpv_offline`. Los helpers `fn_m01_tienda_*` se retiran solo
si quedan sin dependencias; si algo los usa, se conservan y el script lo avisa.
Antes aborta si encuentra objetos ajenos que dependan de la tabla.

Cuándo: después del piloto, con el respaldo de `07` guardado fuera del repo y el
cliente nuevo publicado. Avisar a la tienda 227 (TPV 239, productos 11151 y 11152)
de que su configuración no se migra.

## 9. Estado verificado en main y newa (auditoría 2026-12-14, definitiva)

Comparación de `main`, `newa` y los archivos de esta carpeta. Método: hash `md5`
del cuerpo de cada función tras **quitar los comentarios en cualquier posición**
(`--…` también al final de una línea de código) y **todo el espacio**. Un hash
igual significa código idéntico.

> Dos pasadas anteriores de esta auditoría dieron falsos desalineados: el
> normalizador dejaba un espacio residual al quitar comentarios (de línea o al
> final de una línea), así que dos funciones con el mismo código y distintos
> comentarios salían como distintas. Con el normalizador de arriba, coinciden.

**Resultado: las 37 funciones son idénticas en código en archivo, newa y main.**
Las únicas diferencias son comentarios y formato (main tiene la versión
documentada y con líneas partidas; newa, una anterior más compacta).

- Las 4 tablas (`app_dat_lista_precio`, `_producto`, `_tpv`, `_evento`) existen
  en main con `RLS` + `FORCE`, sus índices y el único parcial de idempotencia.
- F0 aplicado en main: `fn_admin_caja_precio_tpv_offline` lanza `MODULO_RETIRADO`
  (`0A000`). La tabla vieja sigue con sus **4 filas** (F8 no aplicado, correcto).
  En newa esa función ya no existe (F8 aplicado allí).
- El snapshot de la venta clásica **ya está** en main: `fn_registrar_venta_v3_impl`
  menciona `snapshot_precio` 2 veces (columna y valor).
- Privilegios en main: ninguna `fn_lista_precio_*` queda abierta a `anon`.

**No hay que re-aplicar `03` ni `04` en newa para "coincidir": ya coinciden.**
Re-aplicarlos solo cambiaría comentarios/formato.

**Pendiente real (nada de esquema ni de funciones):**

| # | Qué | Evidencia | Acción |
|---|---|---|---|
| 1 | **Paso 10 (versión obligatoria) no aplicado**: la fila vigente de `ventiq_app` es 2.9.6/859 con `version_minima = 2.8.0` y `actualizacion_obligatoria = false`; el script publica mínima = actual y `obligatoria = true`. | `select * from app_versiones where app_name='ventiq_app' order by id desc limit 1` | Ejecutar `10_publicar_version_obligatoria.sql` (con `2.9.6`/`859`) **solo si se quiere forzar** la actualización |
| 2 | F8 (DROP del módulo viejo) en main y el piloto real | `app_dat_lista_precio` = 0 filas, `app_dat_lista_precio_tpv` = 0 filas en main | Cuando toque: piloto en main (asignar lista a unos TPV y dejar otros sin lista) y F8 al final |

**Cómo reproducir la auditoría** (solo lectura, en cada entorno):

```sql
select p.proname,
       md5(regexp_replace(regexp_replace(p.prosrc, '--[^\n]*', '', 'g'),
                          '[[:space:]]', '', 'g')) as hash
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public' and p.proname like 'fn_lista_precio%'
order by 1;
```

Comparar con el mismo cálculo sobre los `.sql` de esta carpeta, extrayendo el
cuerpo entre los `$tag$` y aplicando **esos dos pasos** (quitar `--…` en cualquier
posición y luego **todo** el espacio). Si el hash coincide, el código es el mismo
aunque cambien comentarios, sangría o saltos de línea.

## 10. Qué NO se toca en este pase

- `fn_reporte_ventas_con_proveedor_precios_actuales` (D17).
- `fn_vista_precios_productos3` y `get_margenes_comerciales_by_tienda`.
- Carnaval y marketplace (D26).
- El registro de venta (`fn_registrar_venta_v3`, producto-v1, mesa, pendientes):
  acepta el precio del cliente, no lee el catálogo.
- Ventas, pagos, costos y liquidaciones históricas: **no se recalculan**.
