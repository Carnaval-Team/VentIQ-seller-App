-- ============================================================================
-- verificar_receta_por_presentacion.sql
-- ============================================================================
-- Verificación de la fase 1 del plan docs/planes/recetas/receta-por-presentacion.md
-- (migraciones 20261210100000 y 20261210101000).
--
-- Solo lectura. Se puede correr tantas veces como haga falta. Todos los bloques
-- deben dar el resultado que dice el comentario; si alguno no, NO seguir a la
-- fase 2.
--
-- Regla de oro: mientras `id_presentacion` esté toda en NULL, el motor nuevo
-- tiene que devolver EXACTAMENTE lo mismo que el oráculo legacy. Esa es la
-- prueba de que se puede aplicar en caliente.
-- ============================================================================

-- ────────────────────────────────────────────────────────────────────────────
-- 1) Esquema: columna, FK, índice, trigger y oráculo
--    Esperado: 5 filas, todas con el chequeo en `ok`.
-- ────────────────────────────────────────────────────────────────────────────
select 'columna id_presentacion' as chequeo,
       case when exists (select 1 from information_schema.columns
                          where table_schema = 'public'
                            and table_name = 'app_dat_producto_ingredientes'
                            and column_name = 'id_presentacion')
            then 'ok' else 'FALTA' end as estado
union all
select 'fk a app_dat_producto_presentacion',
       case when exists (select 1 from pg_constraint
                          where conname = 'fk_app_dat_producto_ingredientes_presentacion')
            then 'ok' else 'FALTA' end
union all
select 'indice parcial',
       case when exists (select 1 from pg_indexes
                          where schemaname = 'public'
                            and indexname = 'idx_app_dat_producto_ingredientes_presentacion')
            then 'ok' else 'FALTA' end
union all
select 'trigger de validacion',
       case when exists (select 1 from pg_trigger
                          where tgname = 'trg_validar_presentacion_ingrediente'
                            and not tgisinternal)
            then 'ok' else 'FALTA' end
union all
select 'oraculo legacy sin EXECUTE para clientes',
       case when not has_function_privilege('authenticated',
                    'public.fn_obtener_ingredientes_recursivos_legacy(bigint,numeric)', 'execute')
             and not has_function_privilege('anon',
                    'public.fn_obtener_ingredientes_recursivos_legacy(bigint,numeric)', 'execute')
            then 'ok' else 'REVISAR: tiene EXECUTE' end;

-- ────────────────────────────────────────────────────────────────────────────
-- 2) La conversión es un no-op mientras nadie escriba la columna
--    Esperado: 0. Si da > 0 es porque el Admin nuevo ya está capturando
--    presentaciones: entonces la verificación 3 deja de ser válida para esas
--    recetas (se espera que difieran) y hay que leerla con eso en mente.
-- ────────────────────────────────────────────────────────────────────────────
select count(*) as filas_con_presentacion
  from public.app_dat_producto_ingredientes
 where id_presentacion is not null;

-- ────────────────────────────────────────────────────────────────────────────
-- 3) PRUEBA MADRE: motor nuevo vs la fórmula vieja, congelada en línea
--    Cantidades 1 y 10 sobre todos los elaborados con receta directa.
--    Esperado: 0 filas. Cualquier fila es una regresión: no aplicar la fase 2.
--
--    La referencia se escribe aquí y no se llama al oráculo
--    `fn_obtener_ingredientes_recursivos_legacy` a propósito: ese oráculo está
--    revocado a clientes y el runner de verificación puede no ser owner. Así el
--    script corre con solo SELECT sobre las tablas.
-- ────────────────────────────────────────────────────────────────────────────
with recursive q(qty) as (values (1::numeric), (10::numeric)),
rec as (
  -- Referencia congelada: así se expandía la receta ANTES de la fase 1
  -- (cantidad_necesaria multiplicada tal cual, sin presentación).
  select pi.id_producto_elaborado as id_raiz,
         q.qty,
         pi.id_ingrediente,
         pi.cantidad_necesaria * q.qty as cantidad_total,
         1 as nivel,
         array[pi.id_producto_elaborado] as ruta
    from public.app_dat_producto_ingredientes pi
    cross join q

  union all

  select rec.id_raiz,
         rec.qty,
         pi.id_ingrediente,
         pi.cantidad_necesaria * rec.cantidad_total,
         rec.nivel + 1,
         rec.ruta || pi.id_producto_elaborado
    from rec
    join public.app_dat_producto_ingredientes pi
      on pi.id_producto_elaborado = rec.id_ingrediente
    join public.app_dat_producto p
      on p.id = pi.id_producto_elaborado
   where (p.es_elaborado = true or p.es_servicio = true)
     and not (pi.id_producto_elaborado = any(rec.ruta))
     and rec.nivel < 10
), viejo as (
  select rec.id_raiz as id_producto,
         rec.qty,
         rec.id_ingrediente,
         round(sum(rec.cantidad_total), 6) as cant,
         max(rec.nivel) as nivel_recursion
    from rec
    join public.app_dat_producto p on p.id = rec.id_ingrediente
   where p.es_elaborado = false and p.es_servicio = false
   group by rec.id_raiz, rec.qty, rec.id_ingrediente
), nuevo as (
  select p.id as id_producto, q.qty,
         r.id_ingrediente,
         round(r.cantidad_total_necesaria, 6) as cant,
         r.nivel_recursion
    from public.app_dat_producto p
    cross join q
    cross join lateral public.fn_obtener_ingredientes_recursivos(p.id, q.qty) r
   where exists (select 1 from public.app_dat_producto_ingredientes pi
                  where pi.id_producto_elaborado = p.id)
)
select 'solo_en_nuevo' as lado, d.* from (select * from nuevo except select * from viejo) d
union all
select 'solo_en_viejo', d.* from (select * from viejo except select * from nuevo) d;

-- ────────────────────────────────────────────────────────────────────────────
-- 4) Canario del conversor (no depende de datos del cliente)
--    Esperado: gramo = 0.075 · unidad = 1 · sin_presentacion = 30
-- ────────────────────────────────────────────────────────────────────────────
select public.fn_cantidad_en_base(12996, 30) as gramo_30,   -- Gramo del jamón
       public.fn_cantidad_en_base(12995, 1)  as unidad_1,   -- Unidad del jamón
       public.fn_cantidad_en_base(null, 30)  as sin_presentacion;

-- ────────────────────────────────────────────────────────────────────────────
-- 5) Canario de la receta real (tienda 200)
--    La receta se lee de la tabla: `fn_obtener_ingredientes_recursivos` devuelve
--    solo (id_ingrediente, cantidad_total_necesaria, nivel_recursion) y no
--    expone la presentación de cada línea.
--    Esperado antes de la fase 5: jamón 30 con id_presentacion NULL.
--    Después de la fase 5 (30 Gramo): id_presentacion = 12996 y base 0.075.
-- ────────────────────────────────────────────────────────────────────────────
select pi.id_ingrediente,
       i.denominacion,
       pi.id_presentacion,
       pi.cantidad_necesaria,
       public.fn_cantidad_en_base(pi.id_presentacion, pi.cantidad_necesaria) as cantidad_en_base
  from public.app_dat_producto_ingredientes pi
  join public.app_dat_producto i on i.id = pi.id_ingrediente
 where pi.id_producto_elaborado = 12726
 order by pi.id_ingrediente;

-- ────────────────────────────────────────────────────────────────────────────
-- 6) Rendimiento: el conversor no debe encarecer el caso NULL
--    Correr ANTES y DESPUÉS de aplicar la migración del motor y comparar.
--    Ojo: fn_disponibilidad_plato valida permisos con auth.uid(); en el editor
--    SQL hay que envolverla:
--
--      begin;
--      set local role authenticated;
--      select set_config('request.jwt.claim.sub', '<uuid de un usuario de la tienda 200>', true);
--      explain (analyze, buffers)
--      select public.fn_disponibilidad_plato(12726, 186);
--      rollback;
-- ────────────────────────────────────────────────────────────────────────────

-- ────────────────────────────────────────────────────────────────────────────
-- 7) Las dos funciones siguen ejecutables por los clientes
--    Esperado: 6 filas, todas con tiene_execute = true.
--    (`create or replace` conserva el ACL; esto lo comprueba.)
-- ────────────────────────────────────────────────────────────────────────────
select f.fn,
       r.rol,
       has_function_privilege(r.rol, f.firma, 'execute') as tiene_execute
  from (values ('public.fn_obtener_ingredientes_recursivos(bigint,numeric)',
                'fn_obtener_ingredientes_recursivos'),
               ('public.fn_ingredientes_con_parada_tanda(bigint,numeric)',
                'fn_ingredientes_con_parada_tanda')) as f(firma, fn)
  cross join (values ('anon'), ('authenticated'), ('service_role')) as r(rol)
 order by f.fn, r.rol;