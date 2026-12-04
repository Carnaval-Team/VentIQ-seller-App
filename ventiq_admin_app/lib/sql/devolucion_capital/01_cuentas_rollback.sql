-- ============================================================================
-- 01_cuentas_rollback.sql — deshace 01_cuentas.sql
--
-- Se niega si ya hay cuentas o movimientos de los tipos nuevos: no borra
-- datos de inversores para volver al concepto.
-- Con las tablas vacías, restituye id_concepto (NOT NULL, sin poder rellenar
-- un concepto real porque no hay filas) y devuelve las lecturas al join
-- anterior.
-- ============================================================================

BEGIN;

DO $rb$
DECLARE
    r     record;
    v     text;
    v_new text;
BEGIN
    IF EXISTS (SELECT 1 FROM public.fdi_dat_cuenta) THEN
        RAISE EXCEPTION 'Hay cuentas. El rollback de la fase 1 no las borra';
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.fdi_dat_movimiento
         WHERE tipo::text IN ('retiro', 'abono_inversor')
            OR motivo IS NOT NULL
            OR descripcion IS NOT NULL
    ) THEN
        RAISE EXCEPTION 'Hay movimientos de la fase 1. El rollback no los borra';
    END IF;

    DROP FUNCTION IF EXISTS public.fn_fdi_extraer(bigint, bigint, smallint, text, numeric, text, text, uuid);

    DROP TRIGGER IF EXISTS trg_fdi_retiro_texto ON public.fdi_dat_movimiento;
    DROP FUNCTION IF EXISTS public.fn_fdi_retiro_exige_texto();
    ALTER TABLE public.fdi_dat_movimiento
        DROP COLUMN IF EXISTS descripcion,
        DROP COLUMN IF EXISTS motivo;

    ALTER TABLE public.fdi_dat_movimiento
        DROP CONSTRAINT IF EXISTS fdi_dat_movimiento_tipo_check;
    ALTER TABLE public.fdi_dat_movimiento
        ADD CONSTRAINT fdi_dat_movimiento_tipo_check
        CHECK (tipo::text = ANY (ARRAY[
            'liquidacion',
            'transferencia_salida',
            'transferencia_entrada',
            'comision_transferencia',
            'extraccion_inversion',
            'ingreso_manual',
            'ajuste',
            'ajuste_correccion',
            'gasto',
            'devolucion_inversion',
            'pago_compra',
            'devolucion_compra'
        ]::text[]));

    ALTER TABLE public.fdi_dat_cuenta
        ADD COLUMN IF NOT EXISTS id_concepto bigint;

    FOR r IN
        SELECT p.oid, p.proname
          FROM pg_proc p
          JOIN pg_namespace n ON n.oid = p.pronamespace
         WHERE n.nspname = 'public'
           AND p.proname IN (
               'fn_fdi_compra_ajuste_financiar',
               'fn_fdi_detalle_inversion',
               'fn_fdi_liquidaciones',
               'fn_fdi_movimientos',
               'fn_fdi_registrar_recepcion',
               'fn_fdi_saldos'
           )
    LOOP
        v := pg_get_functiondef(r.oid);
        IF position('fdi_dat_inversor co' in v) = 0 THEN
            CONTINUE;
        END IF;
        v_new := regexp_replace(
            v,
            'JOIN[[:space:]]+public\.fdi_dat_inversor[[:space:]]+co[[:space:]]+ON[[:space:]]+co\.id[[:space:]]*=[[:space:]]*c\.id_inversor[[:space:]]+AND[[:space:]]+co\.id_tienda[[:space:]]*=[[:space:]]*c\.id_tienda',
            'JOIN public.fdi_dat_concepto co ON co.id = c.id_concepto',
            'g');
        v_new := replace(v_new, 'co.nombre::character varying AS concepto_destino', 'co.denominacion AS concepto_destino');
        v_new := replace(v_new, 'co.nombre::character varying AS concepto', 'co.denominacion AS concepto');
        v_new := replace(v_new, 'co.nombre::varchar AS concepto_destino', 'co.denominacion AS concepto_destino');
        v_new := replace(v_new, 'co.nombre::varchar AS concepto', 'co.denominacion AS concepto');
        v_new := replace(v_new, 'co.nombre::character varying', 'co.denominacion');
        v_new := replace(v_new, 'co.nombre::varchar', 'co.denominacion');
        v_new := replace(v_new, 'c.id_inversor', 'c.id_concepto');
        v_new := replace(
            v_new,
            'AND (p_id_concepto IS NULL)',
            'AND (p_id_concepto IS NULL OR c.id_concepto = p_id_concepto)');
        IF v_new = v THEN
            RAISE EXCEPTION 'No se pudo restituir el concepto en %', r.proname;
        END IF;
        EXECUTE v_new;
    END LOOP;

    ALTER TABLE public.fdi_dat_cuenta
        DROP CONSTRAINT IF EXISTS fdi_dat_cuenta_inversor_nombre_key;
    ALTER TABLE public.fdi_dat_cuenta
        DROP CONSTRAINT IF EXISTS fdi_dat_cuenta_inversor_tienda_fkey;
    ALTER TABLE public.fdi_dat_cuenta
        DROP CONSTRAINT IF EXISTS fdi_dat_cuenta_nombre_check;
    ALTER TABLE public.fdi_dat_cuenta
        DROP COLUMN IF EXISTS id_inversor;

    ALTER TABLE public.fdi_dat_cuenta
        ALTER COLUMN id_concepto SET NOT NULL;
    ALTER TABLE public.fdi_dat_cuenta
        DROP CONSTRAINT IF EXISTS fdi_dat_cuenta_id_concepto_fkey;
    ALTER TABLE public.fdi_dat_cuenta
        ADD CONSTRAINT fdi_dat_cuenta_id_concepto_fkey
        FOREIGN KEY (id_concepto) REFERENCES public.fdi_dat_concepto (id);
    ALTER TABLE public.fdi_dat_cuenta
        DROP CONSTRAINT IF EXISTS fdi_dat_cuenta_id_concepto_nombre_key;
    ALTER TABLE public.fdi_dat_cuenta
        ADD CONSTRAINT fdi_dat_cuenta_id_concepto_nombre_key
        UNIQUE (id_concepto, nombre);

    IF to_regprocedure('public.fn_fdi_extraer(bigint,bigint,smallint,text,numeric,text,text,uuid)') IS NOT NULL THEN
        RAISE EXCEPTION 'fn_fdi_extraer sigue presente';
    END IF;
    IF EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema = 'public' AND table_name = 'fdi_dat_cuenta'
           AND column_name = 'id_inversor'
    ) THEN
        RAISE EXCEPTION 'id_inversor sigue en fdi_dat_cuenta';
    END IF;
END;
$rb$;

COMMIT;
