-- ============================================================================
-- verificar_devoluciones_costos.sql
-- ============================================================================
-- Verificación de la fase 2 del plan docs/planes/recetas/receta-por-presentacion.md
-- (migración 20261210102000_receta_por_presentacion_devoluciones_costos.sql).
--
-- Solo lectura. Se puede correr tantas veces como haga falta.
--
-- Aquí no hay «prueba madre» contra datos como en la fase 1: las cuatro
-- funciones de esta fase son de escritura (devuelven o costean) o están
-- restringidas, así que la equivalencia se apoya en dos hechos:
--   a) el parche se aplicó sobre el cuerpo vivo con aserciones (si el texto
--      esperado no estaba, la migración abortó y no hay nada que verificar), y
--   b) `fn_cantidad_en_base(NULL, x) = x` y hoy no hay ninguna receta con
--      presentación => el resultado es idéntico al anterior.
-- El bloque 2 comprueba (b); el 1 y el 3, que el parche está donde debe.
-- ============================================================================

-- ────────────────────────────────────────────────────────────────────────────
-- 1) Las cuatro funciones leen la receta en unidades base
--    Esperado: 4 filas, todas `ok`.
-- ────────────────────────────────────────────────────────────────────────────
select 'fn_registrar_cambio_estado_operacion_mejorado' as funcion,
       case when p.prosrc like '%fn_cantidad_en_base(v_ingrediente.id_presentacion, v_ingrediente.cantidad_necesaria) * v_productos_extraidos.cantidad%'
             and p.prosrc like '%cantidad_necesaria, id_presentacion%'
             and p.prosrc not like '%v_ingrediente.cantidad_necesaria * v_productos_extraidos.cantidad%'
            then 'ok' else 'FALTA' end as estado
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public' and p.proname = 'fn_registrar_cambio_estado_operacion_mejorado'
union all
select 'fn_registrar_cambio_estado_operacion',
       case when p.prosrc like '%fn_cantidad_en_base(v_ingrediente.id_presentacion, v_ingrediente.cantidad_necesaria) * v_productos_extraidos.cantidad%'
             and p.prosrc like '%cantidad_necesaria, id_presentacion%'
             and p.prosrc not like '%v_ingrediente.cantidad_necesaria * v_productos_extraidos.cantidad%'
            then 'ok' else 'FALTA' end
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public' and p.proname = 'fn_registrar_cambio_estado_operacion'
union all
select 'cambiar_estado_operacion',
       case when p.prosrc like '%fn_cantidad_en_base(v_ingrediente.id_presentacion, v_ingrediente.cantidad_necesaria) * v_productos_extraidos.cantidad%'
             and p.prosrc like '%cantidad_necesaria, id_presentacion%'
             and p.prosrc not like '%v_ingrediente.cantidad_necesaria * v_productos_extraidos.cantidad%'
            then 'ok' else 'FALTA' end
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public' and p.proname = 'cambiar_estado_operacion'
union all
select 'fn_costo_ingredientes_producto',
       case when p.prosrc like '%fn_cantidad_en_base(i.id_presentacion, i.cantidad_necesaria)%'
             and p.prosrc like '%fn_cantidad_en_base(i2.id_presentacion, i2.cantidad_necesaria)%'
             and p.prosrc not like '%i.cantidad_necesaria::numeric%'
             and p.prosrc not like '%r.cantidad * i2.cantidad_necesaria::numeric%'
            then 'ok' else 'FALTA' end
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public' and p.proname = 'fn_costo_ingredientes_producto';

-- ────────────────────────────────────────────────────────────────────────────
-- 2) La conversión sigue siendo un no-op sobre las recetas actuales
--    Esperado: 0. Si da > 0, ya hay recetas con presentación y el resultado de
--    estas cuatro funciones SÍ cambia (a propósito) para esas recetas: revisar
--    antes de seguir a la fase 3.
-- ────────────────────────────────────────────────────────────────────────────
select count(*) as filas_con_presentacion
  from public.app_dat_producto_ingredientes
 where id_presentacion is not null;

-- ────────────────────────────────────────────────────────────────────────────
-- 3) Nadie perdió firma, volatilidad, SECURITY ni privilegios
--    (`execute` re-crea sobre el mismo oid, pero mejor comprobarlo.)
--    Esperado: 4 filas coherentes.
-- ────────────────────────────────────────────────────────────────────────────
select p.proname,
       p.provolatile::text                     as volatilidad,
       p.prosecdef                             as security_definer,
       has_function_privilege('authenticated', p.oid, 'execute') as authenticated,
       has_function_privilege('anon',          p.oid, 'execute') as anon,
       has_function_privilege('service_role',  p.oid, 'execute') as service_role,
       coalesce(p.proconfig::text, '(sin config)') as config
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public'
   and p.proname in ('fn_registrar_cambio_estado_operacion_mejorado',
                     'fn_registrar_cambio_estado_operacion',
                     'cambiar_estado_operacion',
                     'fn_costo_ingredientes_producto')
 order by p.proname;

-- Esperado en el bloque 3:
--   cambiar_estado_operacion                        volatile  invoker  anon ✓
--   fn_costo_ingredientes_producto                  stable    definer  anon ✓
--   fn_registrar_cambio_estado_operacion            volatile  definer  anon ✗ (solo authenticated/service_role)
--   fn_registrar_cambio_estado_operacion_mejorado   volatile  invoker  anon ✓

-- ────────────────────────────────────────────────────────────────────────────
-- 4) Aritmética del caso reportado: lo que devolvería una cancelación
--    Antes: 30 unidades de jamón. Después (cuando la receta diga 30 g): 0.075.
-- ────────────────────────────────────────────────────────────────────────────
select pi.id_ingrediente,
       i.denominacion,
       pi.cantidad_necesaria                                        as receta_cruda,
       pi.id_presentacion,
       public.fn_cantidad_en_base(pi.id_presentacion, pi.cantidad_necesaria) as se_devuelve_por_porcion
  from public.app_dat_producto_ingredientes pi
  join public.app_dat_producto i on i.id = pi.id_ingrediente
 where pi.id_producto_elaborado = 12726
 order by pi.id_ingrediente;

-- ────────────────────────────────────────────────────────────────────────────
-- 5) El motor de la fase 1 sigue intacto (regresión de la fase anterior)
--    Esperado: 2 filas, las dos con `ok`.
-- ────────────────────────────────────────────────────────────────────────────
select 'fn_obtener_ingredientes_recursivos' as funcion,
       case when p.prosrc like '%fn_cantidad_en_base(pi.id_presentacion, pi.cantidad_necesaria)%'
            then 'ok' else 'FALTA' end as estado
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public' and p.proname = 'fn_obtener_ingredientes_recursivos'
union all
select 'fn_ingredientes_con_parada_tanda',
       case when p.prosrc like '%fn_cantidad_en_base(pi.id_presentacion, pi.cantidad_necesaria)%'
            then 'ok' else 'FALTA' end
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public' and p.proname = 'fn_ingredientes_con_parada_tanda';

-- ────────────────────────────────────────────────────────────────────────────
-- 6) Si alguna vez hay presentaciones, aquí se ve qué recetas cambian de número
--    (solo lectura; útil para el canario de la fase 5)
-- ────────────────────────────────────────────────────────────────────────────
select pi.id_producto_elaborado,
       el.denominacion as elaborado,
       pi.id_ingrediente,
       ing.denominacion as ingrediente,
       pi.cantidad_necesaria as crudo,
       pi.id_presentacion,
       public.fn_cantidad_en_base(pi.id_presentacion, pi.cantidad_necesaria) as en_base
  from public.app_dat_producto_ingredientes pi
  join public.app_dat_producto el  on el.id  = pi.id_producto_elaborado
  join public.app_dat_producto ing on ing.id = pi.id_ingrediente
 where pi.id_presentacion is not null
 order by pi.id_producto_elaborado, pi.id_ingrediente;