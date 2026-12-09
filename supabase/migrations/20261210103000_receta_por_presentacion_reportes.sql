-- ============================================================================
-- 20261210103000 · Receta por presentación (fase 3): reportes de consumo
-- ============================================================================
--
-- Qué cambia
--   Siete funciones calculan el costo de un elaborado multiplicando la cantidad
--   de la receta por el costo de la unidad base del ingrediente. Leen la tabla
--   DIRECTAMENTE y hoy usan la cantidad cruda, así que en una receta expresada
--   en gramos el costo sale 400× de más (mismo error que la fase 2, pero en
--   reportes y precios en vez de inventario):
--
--     COALESCE(pi.cantidad_necesaria, 0) *
--       -> public.fn_cantidad_en_base(pi.id_presentacion, COALESCE(pi.cantidad_necesaria, 0)) *
--
--   Funciones (una ocurrencia exacta del patrón en cada una, verificado en
--   `prosrc` antes de escribir esta migración):
--     1. fn_reporte_ventas_con_proveedor4
--     2. fn_reporte_ventas_con_proveedor_por_turno
--     3. fn_reporte_ventas_con_proveedor_por_turno_v2
--     4. fn_reporte_ventas_con_proveedor_precios_actuales
--     5. fn_reporte_ventas_producto_por_moneda
--     6. fn_vista_precios_productos3
--     7. fn_reporte_cronologico_producto
--
--   `fn_reporte_cronologico_producto` lleva un segundo parche: el kardex
--   materializa `pi.cantidad_necesaria::NUMERIC AS cantidad_necesaria` y de ahí
--   derivan el "aporte anterior/nuevo" (`cb.cantidad_necesaria * valor /
--   cantidad_um`). Se convierte en el origen, así que las cuatro lecturas
--   posteriores (costo, aporte anterior, aporte nuevo y el texto
--   «Cantidad en receta») quedan en unidades base, coherentes con el
--   `cantidad_um` que el mismo texto ya muestra.
--
-- Qué NO se toca, a propósito
--   `obtener_productos_que_usan_ingrediente_detallado` devuelve
--   `cantidad_necesaria` JUNTO a `unidad_medida`: es la receta tal como la
--   capturó el usuario, para el listado del Admin «quién usa este ingrediente».
--   Convertirla la dejaría diciendo «0.075 g», que es peor que el original.
--   La mejora de ese listado llega por la fase 4, que empieza a guardar
--   `unidad_medida` de verdad.
--
-- Cómo se aplica
--   Igual que la fase 2: los siete cuerpos suman ~85 KB, así que el parche se
--   hace sobre `pg_get_functiondef(oid)` con aserciones que abortan si el texto
--   esperado no está, y es idempotente. Se `execute` sobre el mismo oid, con lo
--   que se conservan ACL, comentario, volatilidad, SECURITY y `search_path`.
--
-- Garantía de no-cambio
--   `fn_cantidad_en_base(NULL, x) = x` y hoy no hay ninguna receta con
--   `id_presentacion`: los siete reportes devuelven exactamente lo mismo que
--   antes hasta que el Admin empiece a escribir la presentación (fase 4).
-- ============================================================================

do $migrar$
declare
  v_fn    text;
  v_def   text;
  v_nuevo text;
begin
  for v_fn in
    select unnest(array[
      'fn_reporte_ventas_con_proveedor4',
      'fn_reporte_ventas_con_proveedor_por_turno',
      'fn_reporte_ventas_con_proveedor_por_turno_v2',
      'fn_reporte_ventas_con_proveedor_precios_actuales',
      'fn_reporte_ventas_producto_por_moneda',
      'fn_vista_precios_productos3',
      'fn_reporte_cronologico_producto'
    ])
  loop
    select pg_get_functiondef(p.oid)
      into v_def
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and p.proname = v_fn;

    if v_def is null then
      raise exception 'FASE3: no existe la función %', v_fn;
    end if;

    if position('fn_cantidad_en_base' in v_def) > 0 then
      raise notice 'FASE3: % ya estaba convertida, se omite', v_fn;
      continue;
    end if;

    if position('COALESCE(pi.cantidad_necesaria, 0) *' in v_def) = 0 then
      raise exception
        'FASE3: % no contiene el patrón de costo esperado; el cuerpo cambió, revisar antes de migrar',
        v_fn;
    end if;

    -- a) costo de la receta en unidades base
    v_nuevo := replace(
      v_def,
      'COALESCE(pi.cantidad_necesaria, 0) *',
      'public.fn_cantidad_en_base(pi.id_presentacion, COALESCE(pi.cantidad_necesaria, 0)) *'
    );

    -- b) el kardex materializa la cantidad de la receta: convertirla en el
    --    origen para que el aporte anterior/nuevo y el texto queden en base.
    if v_fn = 'fn_reporte_cronologico_producto' then
      if position('pi.cantidad_necesaria::NUMERIC AS' in v_nuevo) = 0 then
        raise exception
          'FASE3: fn_reporte_cronologico_producto no expone pi.cantidad_necesaria::NUMERIC AS cantidad_necesaria; el cuerpo cambió';
      end if;

      v_nuevo := replace(
        v_nuevo,
        'pi.cantidad_necesaria::NUMERIC AS',
        'public.fn_cantidad_en_base(pi.id_presentacion, pi.cantidad_necesaria)::NUMERIC AS'
      );

      if position('fn_cantidad_en_base(pi.id_presentacion, pi.cantidad_necesaria)::NUMERIC AS' in v_nuevo) = 0 then
        raise exception 'FASE3: no se parcheó la cantidad materializada del kardex';
      end if;
    end if;

    if position('fn_cantidad_en_base(pi.id_presentacion' in v_nuevo) = 0 then
      raise exception 'FASE3: % quedó sin parchear', v_fn;
    end if;

    execute v_nuevo;
    raise notice 'FASE3: % convertida', v_fn;
  end loop;
end;
$migrar$;

-- ============================================================================
-- Rollback
--   Deshacer las sustituciones sobre la definición viva:
--
--     update dinámico: para cada una de las siete,
--       v_def := replace(v_def,
--         'public.fn_cantidad_en_base(pi.id_presentacion, COALESCE(pi.cantidad_necesaria, 0)) *',
--         'COALESCE(pi.cantidad_necesaria, 0) *');
--       v_def := replace(v_def,
--         'public.fn_cantidad_en_base(pi.id_presentacion, pi.cantidad_necesaria)::NUMERIC AS',
--         'pi.cantidad_necesaria::NUMERIC AS');
--       execute v_def;
--
--   La columna `id_presentacion` puede quedarse: sobra si está NULL.
-- ============================================================================