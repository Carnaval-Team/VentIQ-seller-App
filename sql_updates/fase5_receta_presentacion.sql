-- ============================================================================
-- fase5_receta_presentacion.sql
-- ============================================================================
-- Cierre del plan docs/planes/recetas/receta-por-presentacion.md (fase 5).
--
-- Requisitos antes de correrlo:
--   1. Las cuatro migraciones aplicadas (fases 1, 2 y 3).
--   2. Admin desplegado (fase 4) y APK del TPV desplegado (fase 4-bis),
--      en ese orden.
--
-- El script es de solo lectura salvo el bloque 3, que está comentado a
-- propósito: la receta se corrige desde el Admin ya desplegado, o aquí si se
-- prefiere hacerlo antes. Todo lo demás son comprobaciones.
-- ============================================================================

-- ────────────────────────────────────────────────────────────────────────────
-- 1) Estado de partida: la conversión está inerte
--    Esperado: con_presentacion = 0 (ninguna receta usa presentación todavía) y
--    total_filas = 1058. Si con_presentacion > 0, el Admin nuevo ya guardó algo
--    y hay que revisar esas recetas antes de seguir.
-- ────────────────────────────────────────────────────────────────────────────
select count(*) filter (where id_presentacion is not null) as con_presentacion,
       count(*)                                            as total_filas
  from public.app_dat_producto_ingredientes;

-- ────────────────────────────────────────────────────────────────────────────
-- 2) Recetas heredadas que NO se pueden convertir (documentar, no tocar)
--
--    2.a Unidad escrita que no existe como presentación del ingrediente:
--        5 filas, todas de la tienda 11 («croqueta» 219 y «pan de la casa» 220
--        con sal comun, harina de trigo y azúcar refino). Esas recetas siguen
--        midiéndose en unidades base, que es el comportamiento de antes.
-- ────────────────────────────────────────────────────────────────────────────
select pi.id as fila_receta, pi.id_producto_elaborado as elaborado_id,
       el.denominacion as elaborado, el.id_tienda, ing.denominacion as ingrediente,
       pi.cantidad_necesaria, pi.unidad_medida
  from public.app_dat_producto_ingredientes pi
  join public.app_dat_producto el  on el.id = pi.id_producto_elaborado
  join public.app_dat_producto ing on ing.id = pi.id_ingrediente
 where pi.unidad_medida is not null
   and trim(pi.unidad_medida) <> ''
   and lower(trim(pi.unidad_medida)) not in ('und','un')
   and not exists (
     select 1 from public.app_dat_producto_presentacion pp
     join public.app_nom_presentacion nom on nom.id = pp.id_presentacion
     where pp.id_producto = pi.id_ingrediente
       and lower(trim(nom.denominacion)) = lower(trim(pi.unidad_medida))
   )
 order by pi.id;

--    2.b Ingredientes usados en recetas que no tienen NINGUNA presentación base
--        (6 productos, 25 filas, todos de la tienda 25). Sin presentación no hay
--        factor: se quedan en unidades base. Se arreglan creando la presentación
--        base del ingrediente, no tocando la receta.
select pi.id_ingrediente, ing.denominacion as ingrediente, ing.id_tienda,
       count(*) as filas_receta
  from public.app_dat_producto_ingredientes pi
  join public.app_dat_producto ing on ing.id = pi.id_ingrediente
 where not exists (
   select 1 from public.app_dat_producto_presentacion pp
   where pp.id_producto = pi.id_ingrediente and pp.es_base
 )
 group by 1, 2, 3
 order by filas_receta desc;

-- ────────────────────────────────────────────────────────────────────────────
-- 3) CORRECCIÓN de la receta reportada (tienda 200, «Pan con jamon» 12726)
--
--    Opción A (recomendada): Admin → Productos → Pan con jamon → receta →
--    Jamón, cantidad 30, presentación «Gramo». Deja id_presentacion = 12996.
--
--    Opción B: aquí. Misma cosa, y se puede correr antes de desplegar el Admin
--    (la columna ya existe y el motor ya convierte).
--
--    `cantidad_necesaria` se queda en 30: lo que cambia es la presentación en la
--    que se interpreta. El motor calcula 30 × 0.0025 = 0.075 unidades base.
-- ────────────────────────────────────────────────────────────────────────────
-- update public.app_dat_producto_ingredientes
--    set id_presentacion = 12996,          -- «Gramo» del jamón (12724)
--        unidad_medida    = 'Gramo'
--  where id_producto_elaborado = 12726
--    and id_ingrediente = 12724;

-- ────────────────────────────────────────────────────────────────────────────
-- 4) Verificación de la receta corregida
--    Esperado: jamón con id_presentacion = 12996 y base 0.075;
--              pan con id_presentacion NULL y base 1.
-- ────────────────────────────────────────────────────────────────────────────
select pi.id_ingrediente,
       i.denominacion,
       pi.cantidad_necesaria                                    as capturada,
       pi.unidad_medida,
       pi.id_presentacion,
       public.fn_cantidad_en_base(pi.id_presentacion, pi.cantidad_necesaria) as en_base
  from public.app_dat_producto_ingredientes pi
  join public.app_dat_producto i on i.id = pi.id_ingrediente
 where pi.id_producto_elaborado = 12726
 order by pi.id_ingrediente;

-- ────────────────────────────────────────────────────────────────────────────
-- 5) Disponibilidad que verá el TPV
--    Esperado: 50 (tope por el pan: 50 unidades; el jamón da para 666).
--    `fn_disponibilidad_plato` valida permisos con auth.uid(): en el editor SQL
--    hay que envolverla.
--
--      begin;
--      set local role authenticated;
--      select set_config('request.jwt.claim.sub', '<uuid de un usuario de la tienda 200>', true);
--      select public.fn_disponibilidad_plato(12726, 186);
--      rollback;
-- ────────────────────────────────────────────────────────────────────────────

-- ────────────────────────────────────────────────────────────────────────────
-- 6) CANARIO: la venta descuenta ingredientes, no el SKU
--
--    6.a Antes de vender — capturar el estado (guardar el resultado):
-- ────────────────────────────────────────────────────────────────────────────
select p.id, p.denominacion,
       public.fn_stock_producto_almacen(p.id, 244) as stock_almacen_244
  from public.app_dat_producto p
 where p.id in (12724, 12725, 12726)   -- jamón, pan, pan con jamón
 order by p.id;

--    6.b Vender 1 «Pan con jamon» en el TPV 1 (id 186) desde la app.
--
--    6.c Después de vender — esperado:
--         jamón (12724):  49.925  (50 − 0.075)
--         pan   (12725):  49      (50 − 1)
--         SKU   (12726):  sin cambio (sigue en 1; el elaborado no descuenta su
--                         propio SKU, y la unidad artificial del alta no se toca)
--    Volver a correr 6.a.
--
--    6.d Movimientos generados por la venta:
--        Esperado: dos filas de consumo (origen_cambio 4 = receta) una por
--        ingrediente, y NINGUNA fila de 12726.
-- ────────────────────────────────────────────────────────────────────────────
select ip.id_producto, p.denominacion, ip.cantidad_inicial, ip.cantidad_final,
       ip.origen_cambio, ip.created_at
  from public.app_dat_inventario_productos ip
  join public.app_dat_producto p on p.id = ip.id_producto
 where ip.id_producto in (12724, 12725, 12726)
   and ip.created_at > now() - interval '1 hour'
 order by ip.created_at desc;

-- ────────────────────────────────────────────────────────────────────────────
-- 7) Cierre: no debe quedar ninguna receta con presentación rota
--    Esperado: 0 filas. Si aparece alguna, el id_presentacion no pertenece al
--    ingrediente de la receta (el trigger de la fase 1 lo impide en escrituras
--    nuevas, así que solo podría venir de una carga histórica).
-- ────────────────────────────────────────────────────────────────────────────
select pi.id, pi.id_producto_elaborado, pi.id_ingrediente, pi.id_presentacion
  from public.app_dat_producto_ingredientes pi
 where pi.id_presentacion is not null
   and not exists (
     select 1 from public.app_dat_producto_presentacion pp
     where pp.id = pi.id_presentacion
       and pp.id_producto = pi.id_ingrediente
   );

-- ────────────────────────────────────────────────────────────────────────────
-- 8) AUDITORÍA PERMANENTE: quién lee la receta sin convertir
--
--    No es un aserto: es la lista para revisar cuando alguien añada un
--    consumidor de `cantidad_necesaria`. Esperado hoy (revisado 2026-12-09):
--
--      fn_disponibilidad_plato                          usa el helper -> hereda
--      fn_calcular_disponibilidad_productos_elaborados  muerta (0 callers)
--      fn_descontar_inventario_plato                    muerta (esquema app_rest_*)
--      fn_validar_stock_plato                           muerta (esquema app_rest_*)
--      fn_verificar_disponibilidad_plato                muerta (esquema app_rest_*)
--      fn_obtener_ingredientes_recursivos_legacy         oráculo, revocado
--      obtener_productos_que_usan_ingrediente_detallado  muestra la receta capturada
--
--    Si aparece una función NUEVA en esta lista y calcula (no solo muestra),
--    está midiendo 400× de más en una receta en gramos.
-- ────────────────────────────────────────────────────────────────────────────
select p.proname,
       (p.prosrc ilike '%app_dat_producto_ingredientes%')          as lee_tabla,
       (p.prosrc ilike '%fn_obtener_ingredientes_recursivos%')     as usa_helper,
       (p.prosrc ilike '%app_rest_%')                              as usa_esquema_muerto,
       length(p.prosrc)                                            as longitud
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public'
   and p.prosrc ilike '%cantidad_necesaria%'
   and p.prosrc not ilike '%fn_cantidad_en_base%'
 order by p.proname;