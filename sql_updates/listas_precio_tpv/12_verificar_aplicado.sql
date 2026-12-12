-- =============================================================================
-- Listas de precios por TPV — Verificación de solo lectura DESPUÉS del pase
-- No modifica nada y no necesita transacción. Debe devolver todas las filas en
-- ok = true. Para los casos funcionales con datos usa 06_verificar_listas_precio.sql.
--
-- Uso: ejecutar tras aplicar 01, 02, 03, 04, 05, 08 y 11 (ver APLICAR.md).
-- =============================================================================
with chequeos as (

    -- 1. Las cuatro tablas existen
    select 'tablas' as chequeo, '4' as esperado,
           count(*)::text as obtenido,
           count(*) = 4 as ok
      from pg_class c join pg_namespace n on n.oid = c.relnamespace
     where n.nspname = 'public' and c.relkind = 'r'
       and c.relname in ('app_dat_lista_precio','app_dat_lista_precio_producto',
                         'app_dat_lista_precio_tpv','app_dat_lista_precio_evento')

    union all
    -- 2. Las cuatro con RLS habilitada Y forzada
    select 'tablas con force rls', '4',
           count(*)::text, count(*) = 4
      from pg_class c join pg_namespace n on n.oid = c.relnamespace
     where n.nspname = 'public'
       and c.relname like 'app_dat_lista_precio%'
       and c.relkind = 'r'
       and c.relrowsecurity and c.relforcerowsecurity

    union all
    -- 3. Policies (3 cabecera + 4 productos + 4 tpv + 1 evento)
    select 'policies', '12',
           count(*)::text, count(*) = 12
      from pg_policy p
     where p.polrelid in (select c.oid from pg_class c
                            join pg_namespace n on n.oid = c.relnamespace
                           where n.nspname = 'public'
                             and c.relname like 'app_dat_lista_precio%')

    union all
    -- 4. Redondeo D20: los cuatro métodos y el caso NO_REDONDEAR
    select 'redondeo D20', '1600 / 481 / 482 / 480 / 485',
           concat_ws(' / ',
               public.fn_lista_precio_redondear(1600, 'NO_REDONDEAR'),
               public.fn_lista_precio_redondear(1.1 * 437.5, 'NO_REDONDEAR'),
               public.fn_lista_precio_redondear(1.1 * 437.5, 'REDONDEAR_POR_EXCESO'),
               public.fn_lista_precio_redondear(1.1 * 437.5, 'REDONDEAR_A_MULT_5_POR_DEFECTO'),
               public.fn_lista_precio_redondear(1.1 * 437.5, 'REDONDEAR_A_MULT_5_POR_EXCESO')),
           public.fn_lista_precio_redondear(1600, 'NO_REDONDEAR') = 1600
             and public.fn_lista_precio_redondear(1.1 * 437.5, 'NO_REDONDEAR') = 481
             and public.fn_lista_precio_redondear(1.1 * 437.5, 'REDONDEAR_POR_EXCESO') = 482
             and public.fn_lista_precio_redondear(1.1 * 437.5, 'REDONDEAR_A_MULT_5_POR_DEFECTO') = 480
             and public.fn_lista_precio_redondear(1.1 * 437.5, 'REDONDEAR_A_MULT_5_POR_EXCESO') = 485

    union all
    -- 5. RPC de F1 presentes
    select 'rpc de gestion', '9 presentes',
           count(*)::text, count(*) = 9
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname in (
           'fn_lista_precio_guardar','fn_lista_precio_items_guardar',
           'fn_lista_precio_agregar_categoria','fn_lista_precio_ajuste_porcentaje',
           'fn_lista_precio_asignar_tpv','fn_lista_precio_eliminar',
           'fn_lista_precio_historial','fn_lista_precio_por_producto',
           'fn_lista_precio_listar')

    union all
    -- 6. Lectura del TPV y resolvedor
    select 'lectura del tpv', '2 presentes',
           count(*)::text, count(*) = 2
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and p.proname in ('fn_lista_precio_tpv','fn_resolver_precio_tpv')

    union all
    -- 7. F0/F8: el módulo viejo no puede usarse: o está neutralizado (F0) o ya
    --    no existe (F8). Con la función retirada también cuenta como correcto.
    select 'f0 modulo retirado', 'neutralizada o retirada',
           count(*)::text, count(*) = 0
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname = 'fn_admin_caja_precio_tpv_offline'
       and p.prosrc not like '%MODULO_RETIRADO%'

    union all
    -- 8. Ninguna RPC de listas ejecutable por anon
    select 'sin execute para anon', '0',
           count(*)::text, count(*) = 0
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname like 'fn_lista_precio_%'
       and coalesce(p.proacl::text, '') like '%anon=%'

    union all
    -- 9. Indice unico parcial de idempotencia
    select 'indice idempotencia', '1',
           count(*)::text, count(*) = 1
      from pg_indexes
     where schemaname = 'public'
       and indexname = 'app_dat_operacion_offline_idempotencia_lista_precio_uq'

    union all
    -- 10. F2: las nueve funciones del catalogo devuelven las columnas nuevas
    select 'f2 columnas nuevas', '9 con precio_lista_cup',
           count(*)::text, count(*) = 9
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and p.proname in ('get_productos_by_categoria_tpv_search_meta_v4',
                         'get_detalle_producto_v2','get_detalles_productos_batch_v2',
                         'buscar_producto_por_codigo_barras_v4','fn_productos_cocina_tpv',
                         'fn_ofertas_tpv','fn_top_productos_tpv',
                         'fn_listar_servicentro_productos','fn_get_servicentro_config')
       and (pg_get_function_result(p.oid) like '%precio_lista_cup%'
            or p.prosrc like '%precio_lista_cup%')

    union all
    -- 11. F7: helper del snapshot. Recibe el snapshot de LA LÍNEA (no un objeto
    --     con la clave `snapshot_precio`), como lo llaman obtener_ipv y
    --     fn_reporte_ventas_ganancias con `ep.snapshot_precio`.
    select 'f7 helper de lista', 'true / false',
           concat_ws(' / ',
               public.fn_lista_precio_linea_es_lista('{"origen_precio":"lista"}'::jsonb),
               public.fn_lista_precio_linea_es_lista('{"origen_precio":"general"}'::jsonb)),
           public.fn_lista_precio_linea_es_lista('{"origen_precio":"lista"}'::jsonb)
             and not public.fn_lista_precio_linea_es_lista('{"origen_precio":"general"}'::jsonb)
             and not public.fn_lista_precio_linea_es_lista('{}'::jsonb)
             and public.fn_lista_precio_linea_es_lista('{"origen":"lista"}'::jsonb)

    union all
    -- 12. D2: la tabla de precios de la lista no guarda CUP
    select 'producto de lista sin cup', '0 columnas cup',
           count(*)::text, count(*) = 0
      from information_schema.columns
     where table_schema = 'public' and table_name = 'app_dat_lista_precio_producto'
       and lower(column_name) like '%cup%'
)
select chequeo, esperado, obtenido, ok
  from chequeos
 order by ok, chequeo;
