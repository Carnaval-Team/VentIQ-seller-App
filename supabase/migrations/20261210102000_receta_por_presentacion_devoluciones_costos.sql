-- ============================================================================
-- 20261210102000 · Receta por presentación (3/3 fase 2): devoluciones y costos
-- ============================================================================
--
-- Qué cambia
--   Los cuatro puntos que leen la receta DIRECTAMENTE (sin pasar por
--   `fn_obtener_ingredientes_recursivos`) pasan a convertir la cantidad a
--   unidades base:
--
--   1. `fn_registrar_cambio_estado_operacion_mejorado`
--   2. `fn_registrar_cambio_estado_operacion`
--   3. `cambiar_estado_operacion`
--        Devuelven materia prima al cancelar/revertir una venta de un elaborado:
--          v_cantidad_ingrediente_devolver := v_ingrediente.cantidad_necesaria * cantidad
--        Sin convertir, cancelar una venta devolvería 30 unidades de jamón donde
--        el descuento quitó 0.075 (el inverso está mal por 400×).
--
--   4. `fn_costo_ingredientes_producto` (SECURITY DEFINER, la usa
--      `get_precios_productos_tienda`)
--        Suma el costo de la receta: con la cantidad cruda el costo por porción
--        sale 400× de más en una receta expresada en gramos.
--
-- Cómo se aplica (y por qué así)
--   Los cuerpos vivos suman 43 KB entre los cuatro. Reescribirlos a mano en el
--   archivo es el mayor riesgo de esta migración: basta una línea mal copiada en
--   `fn_registrar_cambio_estado_operacion_mejorado` (19 KB, toca inventario y
--   recepciones) para romper producción de una forma difícil de detectar.
--
--   Por eso el parche se hace sobre la definición viva:
--     1. `pg_get_functiondef(oid)` trae el cuerpo exacto, con su volatilidad,
--        SECURITY y `SET search_path`.
--     2. Se sustituyen SOLO las expresiones de cantidad.
--     3. Se `execute` el resultado (mismo oid: conserva ACL y comentario).
--
--   Cada sustitución está protegida: si el texto esperado no aparece, la
--   migración ABORTA con excepción en vez de re-crear una función sin el cambio.
--   Es idempotente: si ya contiene `fn_cantidad_en_base`, no la toca.
--
-- Garantía de no-cambio
--   `fn_cantidad_en_base(NULL, x) = x`, y hoy las 1 057 filas de receta tienen
--   `id_presentacion` NULL. Mientras eso siga así, los cuatro funciones devuelven
--   exactamente lo mismo que antes; el cambio solo se activa cuando el Admin
--   empieza a escribir la presentación (fase 4).
--
-- No entra aquí: reportes de consumo (fase 3). No se toca el motor recursivo
-- (fase 1, ya aplicado). No se toca `unidad_medida`.
-- ============================================================================

do $migrar$
declare
  v_fn    text;
  v_def   text;
  v_nuevo text;
begin
  -- ── 1..3 · Devoluciones de estado de operación ──────────────────────────
  -- Las tres comparten la misma expresión de multiplicación (verificado en
  -- `prosrc` antes de escribir esta migración). El SELECT del bucle se parchea
  -- con regex porque las tres lo formatean distinto: `mejorado` lo escribe en
  -- una línea y las otras dos en tres.
  for v_fn in
    select unnest(array[
      'fn_registrar_cambio_estado_operacion_mejorado',
      'fn_registrar_cambio_estado_operacion',
      'cambiar_estado_operacion'
    ])
  loop
    select pg_get_functiondef(p.oid)
      into v_def
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and p.proname = v_fn;

    if v_def is null then
      raise exception 'FASE2: no existe la función %', v_fn;
    end if;

    if position('fn_cantidad_en_base' in v_def) > 0 then
      raise notice 'FASE2: % ya estaba convertida, se omite', v_fn;
      continue;
    end if;

    if position('v_ingrediente.cantidad_necesaria * v_productos_extraidos.cantidad' in v_def) = 0 then
      raise exception
        'FASE2: % no contiene la multiplicación esperada; el cuerpo cambió, revisar antes de migrar',
        v_fn;
    end if;

    -- a) la cantidad devuelta se mide en unidades base
    v_nuevo := replace(
      v_def,
      'v_ingrediente.cantidad_necesaria * v_productos_extraidos.cantidad',
      'public.fn_cantidad_en_base(v_ingrediente.id_presentacion, v_ingrediente.cantidad_necesaria) * v_productos_extraidos.cantidad'
    );

    -- b) el bucle necesita la presentación de cada línea de la receta
    v_nuevo := regexp_replace(
      v_nuevo,
      'cantidad_necesaria(\s+FROM app_dat_producto_ingredientes)',
      'cantidad_necesaria, id_presentacion\1'
    );

    if position('cantidad_necesaria, id_presentacion' in v_nuevo) = 0 then
      raise exception
        'FASE2: % no se parcheó el SELECT del bucle (¿cambió el FROM?)', v_fn;
    end if;

    execute v_nuevo;
    raise notice 'FASE2: % convertida', v_fn;
  end loop;

  -- ── 4 · Costo de ingredientes ───────────────────────────────────────────
  -- Recursión propia: el brazo base lee `i.cantidad_necesaria` y el recursivo
  -- multiplica `r.cantidad * i2.cantidad_necesaria`. Se convierten los dos.
  select pg_get_functiondef(p.oid)
    into v_def
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public'
     and p.proname = 'fn_costo_ingredientes_producto';

  if v_def is null then
    raise exception 'FASE2: no existe fn_costo_ingredientes_producto';
  end if;

  if position('fn_cantidad_en_base' in v_def) > 0 then
    raise notice 'FASE2: fn_costo_ingredientes_producto ya estaba convertida, se omite';
  else
    if position('i.cantidad_necesaria::numeric' in v_def) = 0
       or position('r.cantidad * i2.cantidad_necesaria::numeric' in v_def) = 0 then
      raise exception
        'FASE2: fn_costo_ingredientes_producto no tiene las expresiones esperadas; el cuerpo cambió';
    end if;

    -- Brazo base de la recursión.
    v_nuevo := replace(
      v_def,
      'i.cantidad_necesaria::numeric',
      'public.fn_cantidad_en_base(i.id_presentacion, i.cantidad_necesaria)::numeric'
    );

    -- Brazo recursivo (sub-elaborados).
    v_nuevo := replace(
      v_nuevo,
      'r.cantidad * i2.cantidad_necesaria::numeric',
      'r.cantidad * public.fn_cantidad_en_base(i2.id_presentacion, i2.cantidad_necesaria)::numeric'
    );

    if position('fn_cantidad_en_base(i.id_presentacion' in v_nuevo) = 0
       or position('fn_cantidad_en_base(i2.id_presentacion' in v_nuevo) = 0 then
      raise exception 'FASE2: no se parchearon los dos brazos de fn_costo_ingredientes_producto';
    end if;

    execute v_nuevo;
    raise notice 'FASE2: fn_costo_ingredientes_producto convertida';
  end if;
end;
$migrar$;

-- ============================================================================
-- Rollback
--   Revertir es volver a ejecutar la misma sustitución al revés sobre la
--   definición viva:
--
--     update ... -- no aplica: las funciones se recrean, no se versionan.
--
--   Concretamente, para cada función:
--     v_def := replace(v_def,
--       'public.fn_cantidad_en_base(v_ingrediente.id_presentacion, v_ingrediente.cantidad_necesaria) * v_productos_extraidos.cantidad',
--       'v_ingrediente.cantidad_necesaria * v_productos_extraidos.cantidad');
--     v_def := replace(v_def, 'cantidad_necesaria, id_presentacion', 'cantidad_necesaria');
--     execute v_def;
--
--   y en el costo, deshacer los dos `replace` equivalentes. La columna
--   `id_presentacion` puede quedarse: sobra si está NULL.
-- ============================================================================