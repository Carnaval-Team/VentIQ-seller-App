-- Devolución y cancelación (estados 3 y 4) de una venta producto-v1.
--
-- La línea de extracción deja id_ubicacion NULL cuando la venta es de la
-- presentación base. El descuento sí anota la zona (y el lote, si hay) en
-- app_dat_inventario_productos.id_extraccion, y puede partirse en varias
-- zonas. El cambio de estado devolvía la cantidad a la ubicación de la línea,
-- o sea a ninguna, y el almacén no veía esas unidades.
--
-- Si la extracción tiene traza con ubicación, se repone el neto en cada zona
-- y no se vuelve a devolver la receta: los ingredientes ya van en esa traza.
-- Sin traza se conserva el camino anterior.
--
-- Parchea el cuerpo vivo de las tres funciones que devuelven inventario.
-- Volver a ejecutarlo no lo duplica. Para revertirlo hay que restaurar el
-- cuerpo anterior de cada función.

DO $patch$
DECLARE
    v_firma text;
    v_def text;
    v_nuevo text;
    v_pat text := $pat$(id_producto,\s*id_variante,\s*id_opcion_variante,\s*id_presentacion,\s*id_ubicacion,\s*cantidad,\s*sku_producto,\s*sku_ubicacion\s*FROM app_dat_extraccion_productos\s*WHERE id_operacion = p_id_operacion\s*\)\s*LOOP)$pat$;
    v_bloque text := $bloque$
            -- restituye por la traza de la extraccion
            IF EXISTS (
                SELECT 1
                  FROM public.app_dat_inventario_productos ip
                 WHERE ip.id_extraccion = v_productos_extraidos.id
                   AND ip.id_ubicacion IS NOT NULL
            ) THEN
                INSERT INTO public.app_dat_inventario_productos (
                    id_producto, id_variante, id_opcion_variante, id_presentacion,
                    id_ubicacion, id_lote, cantidad_inicial, cantidad_final,
                    sku_producto, sku_ubicacion, origen_cambio, id_extraccion, created_at
                )
                SELECT t.id_producto,
                       t.id_variante,
                       t.id_opcion_variante,
                       t.id_presentacion,
                       t.id_ubicacion,
                       t.id_lote,
                       COALESCE(act.cantidad_final, 0),
                       COALESCE(act.cantidad_final, 0) + t.neto,
                       t.sku_producto,
                       t.sku_ubicacion,
                       CASE WHEN p_nuevo_estado = 3 THEN 4 ELSE 5 END,
                       v_productos_extraidos.id,
                       NOW()
                  FROM (
                        SELECT ip.id_producto,
                               ip.id_variante,
                               ip.id_opcion_variante,
                               ip.id_presentacion,
                               ip.id_ubicacion,
                               CASE
                                   WHEN min(ip.id_lote) IS NOT DISTINCT FROM max(ip.id_lote)
                                   THEN min(ip.id_lote)
                                   ELSE NULL
                               END AS id_lote,
                               sum(ip.cantidad_inicial - COALESCE(ip.cantidad_final, 0)) AS neto,
                               (array_agg(ip.sku_producto ORDER BY ip.id DESC))[1] AS sku_producto,
                               (array_agg(ip.sku_ubicacion ORDER BY ip.id DESC))[1] AS sku_ubicacion
                          FROM public.app_dat_inventario_productos ip
                         WHERE ip.id_extraccion = v_productos_extraidos.id
                           AND ip.id_ubicacion IS NOT NULL
                         GROUP BY ip.id_producto, ip.id_variante, ip.id_opcion_variante,
                                  ip.id_presentacion, ip.id_ubicacion
                        HAVING sum(ip.cantidad_inicial - COALESCE(ip.cantidad_final, 0)) > 0
                       ) t
                  LEFT JOIN LATERAL (
                        SELECT ip2.cantidad_final
                          FROM public.app_dat_inventario_productos ip2
                         WHERE ip2.id_producto = t.id_producto
                           AND ip2.id_variante IS NOT DISTINCT FROM t.id_variante
                           AND ip2.id_opcion_variante IS NOT DISTINCT FROM t.id_opcion_variante
                           AND ip2.id_presentacion IS NOT DISTINCT FROM t.id_presentacion
                           AND ip2.id_ubicacion IS NOT DISTINCT FROM t.id_ubicacion
                         ORDER BY ip2.id DESC
                         LIMIT 1
                       ) act ON true;
                CONTINUE;
            END IF;
$bloque$;
    v_filtro text := $filtro$
              AND NOT EXISTS (
                    SELECT 1
                      FROM public.app_dat_inventario_productos ip_traza
                     WHERE ip_traza.id_extraccion = ep.id
                       AND ip_traza.id_ubicacion IS NOT NULL
                  )$filtro$;
BEGIN
    FOREACH v_firma IN ARRAY ARRAY[
        'public.fn_registrar_cambio_estado_operacion(bigint,smallint,uuid)',
        'public.fn_registrar_cambio_estado_operacion_mejorado(bigint,smallint,uuid)',
        'public.cambiar_estado_operacion(bigint,integer,uuid)'
    ]
    LOOP
        IF to_regprocedure(v_firma) IS NULL THEN
            RAISE EXCEPTION 'No existe %', v_firma;
        END IF;

        v_def := pg_get_functiondef(to_regprocedure(v_firma));

        IF position('restituye por la traza de la extraccion' IN v_def) > 0 THEN
            CONTINUE;
        END IF;

        IF v_def !~ v_pat THEN
            RAISE EXCEPTION '% no tiene el SELECT de extraccion esperado; no se parchea', v_firma;
        END IF;

        IF position('AND p.es_elaborado = true' IN v_def) = 0 THEN
            RAISE EXCEPTION '% no tiene el bucle de elaborados esperado; no se parchea', v_firma;
        END IF;

        v_nuevo := regexp_replace(v_def, v_pat, $rep$id, \1$rep$ || v_bloque, 'g');
        v_nuevo := replace(v_nuevo, 'AND p.es_elaborado = true', 'AND p.es_elaborado = true' || v_filtro);

        IF position('restituye por la traza de la extraccion' IN v_nuevo) = 0
           OR position('ip_traza.id_extraccion' IN v_nuevo) = 0 THEN
            RAISE EXCEPTION 'El parche no quedo aplicado en %', v_firma;
        END IF;

        EXECUTE v_nuevo;

        IF position('restituye por la traza de la extraccion' IN pg_get_functiondef(to_regprocedure(v_firma))) = 0 THEN
            RAISE EXCEPTION 'Tras reemplazar, % no tiene la traza', v_firma;
        END IF;
    END LOOP;

    IF position('cobro_diferido' IN pg_get_functiondef(
           to_regprocedure('public.fn_registrar_cambio_estado_operacion(bigint,smallint,uuid)'))) = 0 THEN
        RAISE EXCEPTION 'El parche perdio la guarda de cobro diferido';
    END IF;

    IF position('v_es_recepcion' IN pg_get_functiondef(
           to_regprocedure('public.fn_registrar_cambio_estado_operacion_mejorado(bigint,smallint,uuid)'))) = 0 THEN
        RAISE EXCEPTION 'El parche perdio la guarda de recepcion';
    END IF;
END;
$patch$;
