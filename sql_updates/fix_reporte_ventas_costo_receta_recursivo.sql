-- ============================================================================
-- fix_reporte_ventas_costo_receta_recursivo.sql
-- ============================================================================
--
-- Problema
--   Los reportes de ventas del Admin (sales_screen) calculan el costo de un
--   elaborado/servicio con UN solo nivel de receta: si un ingrediente es a su
--   vez un elaborado (p. ej. «Salsa para pizza» dentro de una pizza), se toma
--   su precio_promedio, que suele ser NULL, y cuenta 0. Precios de productos
--   (`fn_costo_ingredientes_producto`) sí descompone la receta, así que las dos
--   pantallas no coincidían. Medido en main, producto 11811: un nivel 0.3538
--   USD, recursivo 0.4270 USD; 29 elaborados de main tienen sub-elaborados.
--
-- Qué cambia
--   1. `fn_receta_hojas_base(p_id_producto)`: ingredientes finales de la receta,
--      recursiva, con cada nivel convertido a unidad base mediante
--      `fn_cantidad_en_base` (igual que `fn_costo_ingredientes_producto` de
--      main). Devuelve `id_presentacion = NULL` porque la cantidad ya está en
--      base: el `fn_cantidad_en_base(pi.id_presentacion, ...)` de los reportes
--      queda como identidad.
--   2. Los reportes sustituyen la unión de un nivel con
--      `app_dat_producto_ingredientes` por esas hojas:
--        - fn_reporte_ventas_con_proveedor4 (la usa la v5, por defecto)
--        - fn_reporte_ventas_con_proveedor_por_turno_v2
--        - fn_reporte_ventas_con_proveedor_por_turno (fallback de la v2)
--        - fn_reporte_ventas_producto_por_moneda
--        - fn_reporte_ventas_con_proveedor_precios_actuales
--        - fn_vista_precios_productos3 (tab Análisis de sales_screen)
--
-- Qué NO cambia
--   El costo de cada ingrediente sigue siendo el de su historial a la fecha de
--   la venta (o el precio_promedio actual en «precios actuales»). No se
--   recalcula ni se guarda nada: solo cambia lo que el reporte lee.
--
-- Cómo se aplica
--   Parche textual sobre `pg_get_functiondef` con aserciones (aborta si el
--   ancla no está exactamente una vez) e idempotente. Normaliza CRLF→LF porque
--   main guarda los cuerpos con CRLF. Se re-crea sobre la misma firma, así que
--   se conservan permisos, SECURITY y search_path.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.fn_receta_hojas_base(p_id_producto bigint)
RETURNS TABLE(id_ingrediente bigint, cantidad_necesaria numeric, id_presentacion bigint)
LANGUAGE sql
STABLE
SET search_path TO 'public'
AS $function$
  WITH RECURSIVE receta AS (
    SELECT i.id_ingrediente,
           public.fn_cantidad_en_base(i.id_presentacion, COALESCE(i.cantidad_necesaria, 0))::numeric AS cantidad,
           1 AS nivel
      FROM public.app_dat_producto_ingredientes i
     WHERE i.id_producto_elaborado = p_id_producto
    UNION ALL
    SELECT i2.id_ingrediente,
           r.cantidad * public.fn_cantidad_en_base(i2.id_presentacion, COALESCE(i2.cantidad_necesaria, 0))::numeric,
           r.nivel + 1
      FROM receta r
      JOIN public.app_dat_producto_ingredientes i2
        ON i2.id_producto_elaborado = r.id_ingrediente
     WHERE r.nivel < 10
  )
  SELECT r.id_ingrediente,
         SUM(r.cantidad)::numeric,
         NULL::bigint
    FROM receta r
   WHERE NOT EXISTS (
           SELECT 1 FROM public.app_dat_producto_ingredientes x
            WHERE x.id_producto_elaborado = r.id_ingrediente
         )
   GROUP BY r.id_ingrediente;
$function$;

REVOKE ALL ON FUNCTION public.fn_receta_hojas_base(bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_receta_hojas_base(bigint) TO authenticated, service_role;

DO $migrar$
DECLARE
  v_fn     text;
  v_def    text;
  v_nuevo  text;
  v_ancla  text;
  v_cambio text;

  -- Reportes con costo histórico por fecha de venta (bloques ing_meta +
  -- costo_receta_hist idénticos en los cuatro).
  c_meta_ant constant text :=
E'            SELECT DISTINCT pi.id_ingrediente\n'
'            FROM app_dat_producto_ingredientes pi\n'
'            WHERE EXISTS (SELECT 1 FROM recetas_fechas rf\n'
'                          WHERE rf.id_producto = pi.id_producto_elaborado)';
  c_meta_nue constant text :=
E'            SELECT DISTINCT h.id_ingrediente\n'
'            FROM (SELECT DISTINCT rf.id_producto FROM recetas_fechas rf) rp\n'
'            CROSS JOIN LATERAL public.fn_receta_hojas_base(rp.id_producto) h';
  c_hist_ant constant text :=
    'JOIN app_dat_producto_ingredientes pi ON pi.id_producto_elaborado = rf.id_producto';
  c_hist_nue constant text :=
    'JOIN (SELECT rp.id_producto AS id_producto_elaborado, h.* '
    'FROM (SELECT DISTINCT rf0.id_producto FROM recetas_fechas rf0) rp '
    'CROSS JOIN LATERAL public.fn_receta_hojas_base(rp.id_producto) h) pi '
    'ON pi.id_producto_elaborado = rf.id_producto';

  -- Reporte a precios actuales.
  c_act_ant constant text :=
    'JOIN app_dat_producto_ingredientes pi ON pi.id_producto_elaborado = v.id_producto';
  c_act_nue constant text :=
    'CROSS JOIN LATERAL public.fn_receta_hojas_base(v.id_producto) pi';

  -- Tab Análisis (fn_vista_precios_productos3).
  c_ana_ant constant text :=
    'FROM app_dat_producto_ingredientes pi';
  c_ana_nue constant text :=
    'FROM (SELECT p0.id AS id_producto_elaborado, h.* '
    'FROM app_dat_producto p0 '
    'CROSS JOIN LATERAL public.fn_receta_hojas_base(p0.id) h '
    'WHERE p0.id_tienda = p_id_tienda '
    'AND (COALESCE(p0.es_elaborado, FALSE) OR COALESCE(p0.es_servicio, FALSE))) pi';
BEGIN
  FOR v_fn IN
    SELECT unnest(ARRAY[
      'fn_reporte_ventas_con_proveedor4',
      'fn_reporte_ventas_con_proveedor_por_turno_v2',
      'fn_reporte_ventas_con_proveedor_por_turno',
      'fn_reporte_ventas_producto_por_moneda',
      'fn_reporte_ventas_con_proveedor_precios_actuales',
      'fn_vista_precios_productos3'
    ])
  LOOP
    SELECT replace(pg_get_functiondef(p.oid), E'\r\n', E'\n')
      INTO v_def
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public' AND p.proname = v_fn;

    IF v_def IS NULL THEN
      RAISE EXCEPTION 'RECETA_RECURSIVA: no existe la función %', v_fn;
    END IF;

    IF position('fn_receta_hojas_base' IN v_def) > 0 THEN
      RAISE NOTICE 'RECETA_RECURSIVA: % ya estaba parcheada, se omite', v_fn;
      CONTINUE;
    END IF;

    v_nuevo := v_def;

    IF v_fn = 'fn_reporte_ventas_con_proveedor_precios_actuales' THEN
      FOREACH v_ancla IN ARRAY ARRAY[c_act_ant] LOOP
        IF (length(v_nuevo) - length(replace(v_nuevo, v_ancla, ''))) / length(v_ancla) <> 1 THEN
          RAISE EXCEPTION 'RECETA_RECURSIVA: % no contiene una vez el ancla «%»', v_fn, v_ancla;
        END IF;
      END LOOP;
      v_nuevo := replace(v_nuevo, c_act_ant, c_act_nue);
    ELSIF v_fn = 'fn_vista_precios_productos3' THEN
      FOREACH v_ancla IN ARRAY ARRAY[c_ana_ant] LOOP
        IF (length(v_nuevo) - length(replace(v_nuevo, v_ancla, ''))) / length(v_ancla) <> 1 THEN
          RAISE EXCEPTION 'RECETA_RECURSIVA: % no contiene una vez el ancla «%»', v_fn, v_ancla;
        END IF;
      END LOOP;
      v_nuevo := replace(v_nuevo, c_ana_ant, c_ana_nue);
    ELSE
      FOREACH v_ancla IN ARRAY ARRAY[c_meta_ant, c_hist_ant] LOOP
        IF (length(v_nuevo) - length(replace(v_nuevo, v_ancla, ''))) / length(v_ancla) <> 1 THEN
          RAISE EXCEPTION 'RECETA_RECURSIVA: % no contiene una vez el ancla «%»', v_fn, v_ancla;
        END IF;
      END LOOP;
      v_nuevo := replace(v_nuevo, c_meta_ant, c_meta_nue);
      v_nuevo := replace(v_nuevo, c_hist_ant, c_hist_nue);
    END IF;

    IF position('fn_receta_hojas_base' IN v_nuevo) = 0 THEN
      RAISE EXCEPTION 'RECETA_RECURSIVA: % quedó sin parchear', v_fn;
    END IF;

    EXECUTE v_nuevo;
    RAISE NOTICE 'RECETA_RECURSIVA: % parcheada', v_fn;
  END LOOP;
END
$migrar$;

-- Verificación (solo lectura). Esperado: 5 filas `ok`.
-- select p.proname,
--        case when p.prosrc like '%fn_receta_hojas_base%'
--              and p.prosrc not like '%JOIN app_dat_producto_ingredientes pi ON pi.id_producto_elaborado = rf.id_producto%'
--              and p.prosrc not like '%JOIN app_dat_producto_ingredientes pi ON pi.id_producto_elaborado = v.id_producto%'
--             then 'ok' else 'FALTA' end
--   from pg_proc p join pg_namespace n on n.oid = p.pronamespace
--  where n.nspname = 'public'
--    and p.proname in ('fn_reporte_ventas_con_proveedor4',
--                      'fn_reporte_ventas_con_proveedor_por_turno_v2',
--                      'fn_reporte_ventas_con_proveedor_por_turno',
--                      'fn_reporte_ventas_producto_por_moneda',
--                      'fn_reporte_ventas_con_proveedor_precios_actuales');
