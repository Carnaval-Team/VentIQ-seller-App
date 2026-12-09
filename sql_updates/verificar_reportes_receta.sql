-- ============================================================================
-- verificar_reportes_receta.sql
-- ============================================================================
-- Verificación de la fase 3 del plan docs/planes/recetas/receta-por-presentacion.md
-- (migración 20261210103000_receta_por_presentacion_reportes.sql).
--
-- Solo lectura. Se puede correr tantas veces como haga falta.
--
-- Los siete reportes no se pueden comparar por resultados como en la fase 1
-- (necesitan parámetros de tienda/turno), así que la verificación es textual y
-- estructural: que el parche esté donde debe y que no haya quedado ningún
-- cálculo crudo. La equivalencia con los datos actuales descansa en el bloque 3.
-- ============================================================================

-- ────────────────────────────────────────────────────────────────────────────
-- 1) Los siete convierten el costo de la receta
--    Esperado: 7 filas, todas `ok`.
-- ────────────────────────────────────────────────────────────────────────────
select v.fn as funcion,
       case when p.prosrc like '%fn_cantidad_en_base(pi.id_presentacion, COALESCE(pi.cantidad_necesaria, 0))%'
             and p.prosrc not like '%COALESCE(pi.cantidad_necesaria, 0) *%'
            then 'ok' else 'FALTA' end as estado
  from (values
    ('fn_reporte_ventas_con_proveedor4'),
    ('fn_reporte_ventas_con_proveedor_por_turno'),
    ('fn_reporte_ventas_con_proveedor_por_turno_v2'),
    ('fn_reporte_ventas_con_proveedor_precios_actuales'),
    ('fn_reporte_ventas_producto_por_moneda'),
    ('fn_vista_precios_productos3'),
    ('fn_reporte_cronologico_producto')
  ) as v(fn)
  join pg_proc p on p.proname = v.fn
  join pg_namespace n on n.oid = p.pronamespace and n.nspname = 'public'
 order by v.fn;

-- ────────────────────────────────────────────────────────────────────────────
-- 2) El kardex convierte además la cantidad materializada
--    Esperado: 1 fila en `ok`.
-- ────────────────────────────────────────────────────────────────────────────
select 'fn_reporte_cronologico_producto (cantidad materializada)' as chequeo,
       case when p.prosrc like '%fn_cantidad_en_base(pi.id_presentacion, pi.cantidad_necesaria)::NUMERIC AS%'
            then 'ok' else 'FALTA' end as estado
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public' and p.proname = 'fn_reporte_cronologico_producto';

-- ────────────────────────────────────────────────────────────────────────────
-- 3) La conversión sigue siendo un no-op con los datos actuales
--    Esperado: 0.
-- ────────────────────────────────────────────────────────────────────────────
select count(*) as filas_con_presentacion
  from public.app_dat_producto_ingredientes
 where id_presentacion is not null;

-- ────────────────────────────────────────────────────────────────────────────
-- 4) Decisión documentada: el listado «quién usa este ingrediente» NO convierte
--    Devuelve la receta capturada junto a `unidad_medida`; convertirla la
--    dejaría diciendo «0.075 g». Esperado: `intacto_a_proposito`.
-- ────────────────────────────────────────────────────────────────────────────
select 'obtener_productos_que_usan_ingrediente_detallado' as chequeo,
       case when p.prosrc like '%fn_cantidad_en_base%' then 'REVISAR: se convirtió'
            else 'intacto_a_proposito' end as estado
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public'
   and p.proname = 'obtener_productos_que_usan_ingrediente_detallado';

-- ────────────────────────────────────────────────────────────────────────────
-- 5) Nadie perdió volatilidad, SECURITY ni privilegios
--    Esperado: 7 filas; comparar con lo que había (volatilidad `s` en los
--    reportes, `v` donde tocara; los privilegios no cambian al re-crear).
-- ────────────────────────────────────────────────────────────────────────────
select p.proname,
       p.provolatile::text   as volatilidad,
       p.prosecdef           as security_definer,
       has_function_privilege('authenticated', p.oid, 'execute') as authenticated,
       has_function_privilege('service_role',  p.oid, 'execute') as service_role
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public'
   and p.proname in ('fn_reporte_ventas_con_proveedor4',
                     'fn_reporte_ventas_con_proveedor_por_turno',
                     'fn_reporte_ventas_con_proveedor_por_turno_v2',
                     'fn_reporte_ventas_con_proveedor_precios_actuales',
                     'fn_reporte_ventas_producto_por_moneda',
                     'fn_vista_precios_productos3',
                     'fn_reporte_cronologico_producto')
 order by p.proname;

-- ────────────────────────────────────────────────────────────────────────────
-- 6) Regresión: las fases 1 y 2 siguen puestas
--    Esperado: 6 filas, todas `ok`.
-- ────────────────────────────────────────────────────────────────────────────
select 'fase1 · fn_obtener_ingredientes_recursivos' as chequeo,
       case when p.prosrc like '%fn_cantidad_en_base(pi.id_presentacion, pi.cantidad_necesaria)%'
            then 'ok' else 'FALTA' end as estado
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname='public' and p.proname='fn_obtener_ingredientes_recursivos'
union all
select 'fase1 · fn_ingredientes_con_parada_tanda',
       case when p.prosrc like '%fn_cantidad_en_base(pi.id_presentacion, pi.cantidad_necesaria)%'
            then 'ok' else 'FALTA' end
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname='public' and p.proname='fn_ingredientes_con_parada_tanda'
union all
select 'fase2 · fn_registrar_cambio_estado_operacion_mejorado',
       case when p.prosrc like '%fn_cantidad_en_base(v_ingrediente.id_presentacion%'
            then 'ok' else 'FALTA' end
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname='public' and p.proname='fn_registrar_cambio_estado_operacion_mejorado'
union all
select 'fase2 · fn_registrar_cambio_estado_operacion',
       case when p.prosrc like '%fn_cantidad_en_base(v_ingrediente.id_presentacion%'
            then 'ok' else 'FALTA' end
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname='public' and p.proname='fn_registrar_cambio_estado_operacion'
union all
select 'fase2 · cambiar_estado_operacion',
       case when p.prosrc like '%fn_cantidad_en_base(v_ingrediente.id_presentacion%'
            then 'ok' else 'FALTA' end
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname='public' and p.proname='cambiar_estado_operacion'
union all
select 'fase2 · fn_costo_ingredientes_producto',
       case when p.prosrc like '%fn_cantidad_en_base(i.id_presentacion%'
            then 'ok' else 'FALTA' end
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname='public' and p.proname='fn_costo_ingredientes_producto';