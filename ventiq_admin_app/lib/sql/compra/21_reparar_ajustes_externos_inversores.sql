-- ============================================================================
-- 21_reparar_ajustes_externos_inversores.sql — reparación de datos de 20
--
-- Entorno: aplicado en `newa` (2026-12-17). Portable e idempotente.
-- Producción NO se toca por MCP: va en el pase.
--
-- Qué repara: compras en modo `inversores` cuyos ajustes quedaron con
-- `origen_pago = 'externo'` por la regla vieja. Esos importes no entraban en
-- `total_financiado`, así que los aportes no los cubrían y la liquidación los
-- descontaba del costo igual.
--
-- Cómo: devuelve la compra a `creada` (único estado en el que R10 permite subir
-- `total_financiado`) sin inventar dinero — NO crea aportes: deja el faltante
-- visible en el panel para que se registre y se vuelva a pagar. Los pagos de
-- una compra de inversores son espejo de los aportes (`origen = 'aporte'`, sin
-- movimiento del fondo), así que se borran y se regeneran al pagar.
--
-- Si una compra tuviera algún pago del fondo, NO se toca: aborta para revisarla
-- a mano.
--
-- Caso medido: compra 115 (Yoe Store), Seguro 5.000 → total_financiado pasa de
-- 50.000 a 55.000 y quedan 5.000 por aportar.
-- ============================================================================

BEGIN;

DO $$
DECLARE
    v_c         record;
    v_estado    text;
    v_compras   integer := 0;
    v_ajustes   integer := 0;
    v_n         integer;
BEGIN
    FOR v_c IN
        SELECT c.id, c.id_tienda, c.estado, c.total_financiado, c.moneda_total
          FROM public.fdi_dat_compra c
         WHERE c.modo_liquidacion = 'inversores'
           AND EXISTS (
                 SELECT 1 FROM public.fdi_dat_compra_ajuste a
                  WHERE a.id_compra = c.id
                    AND a.origen_pago = 'externo'
                    AND a.afecta_inventario IS TRUE)
         ORDER BY c.id
    LOOP
        v_estado := v_c.estado;

        -- 1) Volver a 'creada' para poder subir el total (R10). Solo si el
        --    único dinero comprometido son aportes de inversores.
        IF v_estado <> 'creada' THEN
            IF EXISTS (SELECT 1 FROM public.fdi_dat_compra_pago p
                        WHERE p.id_compra = v_c.id AND p.origen IS DISTINCT FROM 'aporte') THEN
                RAISE EXCEPTION '21: la compra #% tiene pagos que no son aportes; revísela a mano', v_c.id;
            END IF;

            DELETE FROM public.fdi_dat_compra_pago WHERE id_compra = v_c.id;

            UPDATE public.fdi_dat_compra
               SET estado = 'creada', updated_at = now()
             WHERE id = v_c.id;

            INSERT INTO public.fdi_hist_estado_compra
                (id_compra, id_tienda, estado_anterior, estado_nuevo, origen, motivo)
            VALUES (v_c.id, v_c.id_tienda, v_estado, 'creada', 'manual',
                'Reparacion: los costos adicionales pasan a financiarse con aportes (20)');
        END IF;

        -- 2) El ajuste pasa a financiarse. El trigger de la tabla recalcula la
        --    compra; el PERFORM lo asegura si el trigger no estuviera.
        UPDATE public.fdi_dat_compra_ajuste
           SET origen_pago = 'fondo'
         WHERE id_compra = v_c.id
           AND origen_pago = 'externo'
           AND afecta_inventario IS TRUE;
        GET DIAGNOSTICS v_n = ROW_COUNT;
        v_ajustes := v_ajustes + v_n;

        PERFORM public.fn_fdi_compra_recalcular(v_c.id);

        v_compras := v_compras + 1;
        RAISE NOTICE '21: compra #% reparada (estado % → creada, % ajuste(s))', v_c.id, v_estado, v_n;
    END LOOP;

    RAISE NOTICE '21: % compra(s), % ajuste(s)', v_compras, v_ajustes;
END;
$$;

-- Postflight: no queda ningún ajuste «externo que afecte inventario» en una
-- compra de inversores, y el total financiado incluye los ajustes financiados.
DO $$
DECLARE
    v_mal   integer;
    v_tot   integer;
BEGIN
    SELECT count(*) INTO v_mal
      FROM public.fdi_dat_compra_ajuste a
      JOIN public.fdi_dat_compra c ON c.id = a.id_compra
     WHERE c.modo_liquidacion = 'inversores'
       AND a.origen_pago = 'externo'
       AND a.afecta_inventario IS TRUE;

    IF v_mal > 0 THEN
        RAISE EXCEPTION '21: quedan % ajuste(s) externos en compras de inversores', v_mal;
    END IF;

    SELECT count(*) INTO v_tot
      FROM public.fdi_dat_compra c
     WHERE c.modo_liquidacion = 'inversores'
       -- Solo se puede comprobar donde el total aún se recalcula: fuera de
       -- 'creada' está congelado por diseño (R10).
       AND c.estado = 'creada'
       AND c.total_financiado <> round(
             c.total_mercancia + COALESCE((
                 SELECT sum(a.monto_capitalizado) FROM public.fdi_dat_compra_ajuste a
                  WHERE a.id_compra = c.id AND a.origen_pago IN ('fondo','inversores')), 0), 2);

    IF v_tot > 0 THEN
        RAISE EXCEPTION '21: % compra(s) de inversores con total_financiado descuadrado', v_tot;
    END IF;
END;
$$;

COMMIT;
