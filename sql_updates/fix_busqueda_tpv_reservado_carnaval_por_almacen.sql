-- ============================================================================
-- fix_busqueda_tpv_reservado_carnaval_por_almacen.sql
--
-- Buscador global del TPV: get_productos_by_categoria_tpv_search_meta_v4 y su
-- fallback get_productos_by_categoria_tpv_search_meta_v3.
--
-- SINTOMA (produccion, TPV 249 "CAJA Capiro", 2026-12-24)
--   "Galleta Maria 90g" tenia 5 unidades en el almacen 356 ("Carnaval CAPIRO",
--   ubicacion 382 "Principal"). El buscador mostraba "Stock: 1" y el detalle
--   "5"; tras vender 2 el buscador ya no listaba el producto pese a quedar 3.
--
-- CAUSA
--   La busqueda restaba `reservado_carnaval` sumando carnavalapp."Carrito"
--   de todos los mapeos relation_products_carnaval del producto, sin mirar
--   id_ubicacion. El carrito de 4 unidades estaba mapeado a la ubicacion 154
--   (almacen 158 "ENTRADA GENERAL"). El detalle (get_detalle_producto_v2) si
--   limita la reserva a la ubicacion de su fila de inventario, por eso no le
--   restaba nada a la ubicacion 382. El cliente hace
--   cantidadReal = stock_disponible - reservadoCarnaval y filtra
--   disponibleParaVenta; con 5 - 4 = 1 lo muestra y con 3 - 4 -> 0 lo oculta.
--
-- ARREGLO
--   La subconsulta de reservado_carnaval solo cuenta los carritos cuyo
--   relation_products_carnaval.id_ubicacion pertenece al almacen del TPV
--   (app_dat_layout_almacen.id_almacen = v_id_almacen). Es el mismo alcance
--   con el que la RPC ya suma stock_disponible (todas las ubicaciones de ese
--   almacen). No cambia firmas, permisos ni datos.
--
-- APLICACION
--   Se parchea el cuerpo vivo con pg_get_functiondef para que sirva igual en
--   main y en newa (sus v4 no son iguales byte a byte), normalizando CRLF->LF.
--   Comprueba que el ancla aparece exactamente una vez; si no, aborta completo.
--   Es idempotente: si la funcion ya tiene el join acotado, no la toca.
--   Rollback: fix_busqueda_tpv_reservado_carnaval_por_almacen_rollback.sql
-- ============================================================================

BEGIN;

DO $fix_reserva_carnaval_almacen$
DECLARE
    firmas regprocedure[] := ARRAY[
        'public.get_productos_by_categoria_tpv_search_meta_v4(bigint,bigint,bigint,text,boolean)'::regprocedure,
        'public.get_productos_by_categoria_tpv_search_meta_v3(bigint,bigint,bigint,text,boolean)'::regprocedure
    ];
    firma regprocedure;
    d text;
    n text;
    ancla constant text := 'JOIN carnavalapp."Carrito" cart ON cart.product_id = rpc.id_producto_carnaval';
    insercion constant text := E'\n' || 'JOIN public.app_dat_layout_almacen la_carnaval ON la_carnaval.id = rpc.id_ubicacion AND la_carnaval.id_almacen = v_id_almacen';
    v_anclas integer;
BEGIN
    FOREACH firma IN ARRAY firmas LOOP
        d := replace(pg_get_functiondef(firma), E'\r\n', E'\n');

        -- Idempotencia: no volver a pegar el join si ya esta aplicado.
        IF position('la_carnaval.id_almacen = v_id_almacen' in d) > 0 THEN
            CONTINUE;
        END IF;

        -- El join de Carrito debe aparecer una sola vez (subconsulta de
        -- reservado_carnaval) para no reemplazar otro lugar de la funcion.
        v_anclas := (length(d) - length(replace(d, ancla, ''))) / length(ancla);
        IF v_anclas <> 1 THEN
            RAISE EXCEPTION 'reserva carnaval por almacen: % tiene el ancla de Carrito % veces (se esperaba 1)', firma, v_anclas;
        END IF;

        n := replace(d, ancla, ancla || insercion);
        EXECUTE n;

        -- La funcion recien creada debe contener el join acotado.
        IF position('la_carnaval.id_almacen = v_id_almacen' in pg_get_functiondef(firma)) = 0 THEN
            RAISE EXCEPTION 'reserva carnaval por almacen: % no quedo con el join acotado', firma;
        END IF;
    END LOOP;
END;
$fix_reserva_carnaval_almacen$;

NOTIFY pgrst, 'reload schema';

COMMIT;

-- Verificacion de solo lectura despues de aplicar:
--   select p.proname, position('la_carnaval.id_almacen = v_id_almacen' in p.prosrc) > 0 as parcheado
--     from pg_proc p join pg_namespace n on n.oid = p.pronamespace
--    where n.nspname = 'public'
--      and p.proname in ('get_productos_by_categoria_tpv_search_meta_v4',
--                        'get_productos_by_categoria_tpv_search_meta_v3')
--    order by 1;
-- Las dos deben dar true y conservar sus permisos (authenticated + service_role,
-- sin anon).
