# Pase a main — catálogo de la difusión por almacén/ubicación

Plan: `docs/planes/notificacion-clientes/PLAN_CATALOGO_ALMACEN.md`.
Estado: fases 1-3 implementadas y probadas en newa; **nada aplicado en main**.

> **El repo está linkeado a PRODUCCIÓN** (`ventiq_admin_app/supabase/.temp/linked-project.json`
> → `vsieeihstajlrdvpuooh`). Un `npx supabase functions deploy` **sin**
> `--project-ref` despliega a main. Para newa usa siempre
> `--project-ref qhprswhhfasrikhawjoz` y confirma el ref con
> `npx supabase projects list` antes de ejecutar.

## 1 · Archivos que se aplican

| Orden | Archivo | Qué hace | Idempotente |
|---|---|---|---|
| 1 | `ventiq_admin_app/supabase/migrations/20261214_wapi_catalogo_tienda.sql` | RPC `fn_wapi_catalogo_tienda` + grants | `CREATE OR REPLACE` |
| 2 | `ventiq_admin_app/supabase/migrations/20261214_wapi_alcance_difusion.sql` | `id_almacen`/`id_ubicacion` en `app_wapi_programacion` y `app_wapi_envio_log` | `ADD COLUMN IF NOT EXISTS` |
| 3 | Edge functions `wapi-send-products` y `wapi-cron-dispatch` | consumen la RPC y transportan el alcance | deploy de función |
| 4 | `ventiq_admin_app` | selector por almacén/ubicación + programación con alcance | build/release |

Solo-lectura, para después:

- `ventiq_admin_app/lib/sql/wapi/verificar_catalogo_tienda.sql` — 15 chequeos,
  termina en `ROLLBACK`.
- `ventiq_admin_app/lib/sql/wapi/probar_catalogo_tienda_rollback.sql` — fixtures
  de promociones y stock, termina en `ROLLBACK`.

Rollback de la RPC (no de las columnas): `ventiq_admin_app/lib/sql/wapi/rollback/20261214_wapi_catalogo_tienda_rollback.sql`.
Las columnas son aditivas/nullable y el cliente tolera que falten: no se sueltan.

## 2 · SQL (dashboard → SQL Editor, uno por uno)

**No usar `supabase db push`**: el historial remoto no coincide con los archivos
locales y empujaría migraciones viejas. Pegar cada archivo y ejecutar.

1. `20261214_wapi_catalogo_tienda.sql`
2. `20261214_wapi_alcance_difusion.sql`

Ambos son aditivos: con las funciones y la app viejas no cambian nada. El orden
inverso también es seguro, pero este deja la RPC lista antes del deploy.

PostgREST recarga el esquema solo (event trigger de Supabase). Si el cliente
recibiera `PGRST202 Could not find the function` justo después de aplicar,
`notify pgrst, 'reload schema';` y reintentar.

## 3 · Edge functions

Desde `ventiq_admin_app/`:

```powershell
npx supabase login          # una vez; abre el navegador
npx supabase projects list  # confirmar el ref de newa (qhprswhhfasrikhawjoz)

# NEWA
npx supabase functions deploy wapi-send-products --project-ref qhprswhhfasrikhawjoz
npx supabase functions deploy wapi-cron-dispatch --project-ref qhprswhhfasrikhawjoz

# MAIN (solo en el pase, con confirmación explícita)
npx supabase functions deploy wapi-send-products --project-ref vsieeihstajlrdvpuooh
npx supabase functions deploy wapi-cron-dispatch --project-ref vsieeihstajlrdvpuooh
```

`supabase/config.toml` fija `verify_jwt = false` para `wapi-send-products` y
`true` para `wapi-cron-dispatch`. **No desplegar sin nombre de función**: un
`deploy` genérico reescribe el `verify_jwt` de todas.

`wapi-send-products` tolera que el SQL no esté aplicado (D4): avisa y usa el
camino anterior. Por eso el orden SQL → funciones no es crítico, pero el
contrario deja un warning y pierde cantidad mixta/promos hasta aplicar el SQL.

## 4 · Verificación de solo lectura en main

```sql
-- 1. RPC y firma
select p.proname, pg_get_function_identity_arguments(p.oid)
  from pg_proc p
 where p.proname = 'fn_wapi_catalogo_tienda';

-- 2. Columnas de alcance
select table_name, column_name, is_nullable
  from information_schema.columns
 where table_schema = 'public'
   and table_name in ('app_wapi_programacion','app_wapi_envio_log')
   and column_name in ('id_almacen','id_ubicacion');

-- 3. anon NO puede ejecutarla
select has_function_privilege('anon',
  'public.fn_wapi_catalogo_tienda(bigint,bigint,bigint,bigint[],text,bigint,boolean,boolean,integer,integer)',
  'execute') as anon_puede;  -- false

-- 4. Smoke con una tienda real (el SQL editor corre como owner; auth.uid() null)
select id_producto, denominacion, precio_cup, cantidad_base, stock_texto,
       stock_conocido, tiene_stock, promo_id, total_count
  from public.fn_wapi_catalogo_tienda(<id_tienda>, null, null, null, null, null,
                                     false, false, 5, 0);
```

Esperado: 5 filas, `total_count` = vendibles de la tienda, `precio_cup` > 0 en
la mayoría y `stock_texto` nulo solo en productos sin inventario (no "Agotado").

## 5 · Puertas manuales (no cubiertas por tests locales)

No hay Supabase CLI ni Deno en la máquina de desarrollo; el dry-run real, el
troceo con alcance y la reanudación se prueban al desplegar. En newa **no hay
sesiones WAPI** (`app_wapi_sesion` vacía), así que primero hace falta un
fixture:

```sql
-- NEWA SOLO. Ajustar columnas NOT NULL si el esquema cambió.
insert into app_wapi_sesion (id_tienda, wapi_session_id, status, phone_number)
values (42, 'fixture-catalogo', 'CONNECTED', '5350000000') returning id;
```

a) **dry-run con RPC** (sesión fixture; sin OpenWA en dry-run):

```bash
curl -s -X POST "$SUPABASE_URL/functions/v1/wapi-send-products" \
  -H "Authorization: Bearer $SERVICE_ROLE" -H "Content-Type: application/json" \
  -d '{"id_sesion":<fixture>,"product_ids":[26,27,30],
       "destinations":[{"tipo":"numero","chat_id":"5350000000@c.us"}],
       "dry_run":true,"id_almacen":26,"id_ubicacion":17}'
```

Esperado: `catalogo_fuente: "rpc"`, `alcance: {"id_almacen":26,"id_ubicacion":17}`,
`productos_resueltos = 3`, `productos_sin_info: []`, y en `plan` cantidades
("1 Unidad") y un producto sin semáforo (stock desconocido).

b) **fallback**: `drop function public.fn_wapi_catalogo_tienda(...)`, repetir
(a) → `catalogo_fuente: "legacy"` y warning una vez; volver a aplicar el `.sql`
y repetir → `"rpc"`.

c) **chunking**: 2 destinos × 30 productos. La respuesta del chunk 1 debe traer
`continuacion_encolada: true`; las filas de log del chunk 2, el mismo
`id_almacen`/`id_ubicacion`. El resumen sale una sola vez.

d) **reanudación**: `{"id_sesion":X,"resume_log_ids":[…]}` sin alcance. El log
de la función debe decir `alcance heredado de la tanda original` y los captions
deben usar la cantidad del almacén, no de toda la tienda.

e) **cron**: programación de prueba con alcance; invocar
`wapi-cron-dispatch` con service_role y comprobar `alcance` en la respuesta y
en las filas de log. Si el almacén se borra, debe salir `aviso_alcance` y
enviar con alcance null (nunca saltarse la difusión).

## 6 · App

Recompilar/publicar `ventiq_admin_app` después de las funciones. Sin la app
nueva nadie llama a la RPC; con ella, el selector gana el bloque "Alcance" y
"Seleccionar todo (N)".

Prueba manual mínima en newa (tienda 42): cambiar de "Toda la tienda" a un
almacén cambia la cantidad mostrada; la tarjeta muestra precio promo tachado y
`stock_texto`; "Seleccionar todo" respeta 150/300; la programación reabre con
el mismo alcance.

## 7 · Rendimiento en main

La RPC ya calcula precio/promo/stock/presentación **solo sobre la página**
(`loops=20` verificado en newa). Lo que queda corriendo sobre todo el catálogo
filtrado es la categoría/subcategoría por producto y el `ORDER BY denominacion`
(la tabla no tiene índice por tienda+denominación). En newa son 134 productos y
~8 ms en régimen; en main son ~10.642. Medir con:

```sql
explain (analyze, buffers)
select * from public.fn_wapi_catalogo_tienda(<tienda_grande>, null, null, null,
  null, null, false, false, 20, 0);
```

Si el `Sort` o los LATERAL de categoría dominan, la optimización es un índice
`app_dat_producto (id_tienda, denominacion) WHERE deleted_at IS NULL`; no se
crea en esta migración para no añadir un índice especulativo a main.
