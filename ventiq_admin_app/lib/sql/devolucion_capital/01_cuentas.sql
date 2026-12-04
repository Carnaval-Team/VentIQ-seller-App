-- ============================================================================
-- 01_cuentas.sql — fase 1 (D9, D10, D13)
--
-- La cuenta del fondo deja de colgar de un concepto y pasa a ser de un
-- inversor: UNIQUE (id_inversor, nombre). fdi_dat_concepto se queda como
-- tabla legada, sin uso nuevo.
--
-- El libro gana dos tipos: abono_inversor (reservado; lo usan fases
-- posteriores) y retiro. El retiro exige motivo y descripción. Lo registra
-- fn_fdi_extraer, y solo puede llamarlo el dueño de la tienda.
--
-- Las funciones que leían el concepto siguen con la misma firma. El texto
-- que devolvían como «concepto» pasa a ser el nombre del inversor, y
-- p_id_concepto deja de filtrar.
--
-- newa quedó vacía en la fase 0: no hay backfill. Si aparece una cuenta
-- antes de tener id_inversor, esta migración se niega.
-- ROLLBACK: 01_cuentas_rollback.sql
-- ============================================================================

BEGIN;

DO $pre$
BEGIN
    IF to_regclass('public.fdi_dat_cuenta') IS NULL
       OR to_regclass('public.fdi_dat_inversor') IS NULL
       OR to_regclass('public.fdi_dat_movimiento') IS NULL THEN
        RAISE EXCEPTION 'Faltan tablas FDI de cuenta, inversor o movimiento';
    END IF;
    IF to_regprocedure('public.fn_user_is_dueno(bigint)') IS NULL THEN
        RAISE EXCEPTION 'Falta fn_user_is_dueno';
    END IF;
    IF to_regprocedure('public._fdi_aplicar_movimiento(bigint,bigint,smallint,text,numeric,character varying,bigint,bigint,bigint,text,uuid,bigint,numeric)') IS NULL THEN
        RAISE EXCEPTION 'Falta _fdi_aplicar_movimiento con la firma de newa';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
         WHERE conrelid = 'public.fdi_dat_inversor'::regclass
           AND contype = 'u'
           AND pg_get_constraintdef(oid) LIKE '%id, id_tienda%'
    ) THEN
        RAISE EXCEPTION 'fdi_dat_inversor no tiene UNIQUE (id, id_tienda)';
    END IF;
    IF EXISTS (SELECT 1 FROM public.fdi_dat_cuenta)
       AND NOT EXISTS (
           SELECT 1 FROM information_schema.columns
            WHERE table_schema = 'public'
              AND table_name = 'fdi_dat_cuenta'
              AND column_name = 'id_inversor'
       ) THEN
        RAISE EXCEPTION
            'Hay cuentas y todavía no existe id_inversor. La fase 0 dejó la tabla vacía; esta fase no inventa el inversor';
    END IF;
END;
$pre$;

ALTER TABLE public.fdi_dat_cuenta
    ADD COLUMN IF NOT EXISTS id_inversor bigint;

ALTER TABLE public.fdi_dat_cuenta
    ALTER COLUMN id_inversor SET NOT NULL;

ALTER TABLE public.fdi_dat_cuenta
    DROP CONSTRAINT IF EXISTS fdi_dat_cuenta_inversor_tienda_fkey;
ALTER TABLE public.fdi_dat_cuenta
    ADD CONSTRAINT fdi_dat_cuenta_inversor_tienda_fkey
    FOREIGN KEY (id_inversor, id_tienda)
    REFERENCES public.fdi_dat_inversor (id, id_tienda);

ALTER TABLE public.fdi_dat_cuenta
    DROP CONSTRAINT IF EXISTS fdi_dat_cuenta_id_concepto_nombre_key;
ALTER TABLE public.fdi_dat_cuenta
    DROP CONSTRAINT IF EXISTS fdi_dat_cuenta_inversor_nombre_key;
ALTER TABLE public.fdi_dat_cuenta
    ADD CONSTRAINT fdi_dat_cuenta_inversor_nombre_key
    UNIQUE (id_inversor, nombre);

ALTER TABLE public.fdi_dat_cuenta
    DROP CONSTRAINT IF EXISTS fdi_dat_cuenta_nombre_check;
ALTER TABLE public.fdi_dat_cuenta
    ADD CONSTRAINT fdi_dat_cuenta_nombre_check
    CHECK (length(btrim(nombre::text)) > 0);

COMMENT ON COLUMN public.fdi_dat_cuenta.id_inversor IS
    'Dueño de la cuenta (D9). El fondo de la tienda es la suma de las cuentas de sus inversores.';

-- Reescribe las lecturas ANTES de soltar id_concepto, y aborta si alguna
-- función del esquema sigue citando el concepto.
DO $rew$
DECLARE
    r    record;
    v    text;
    v_new text;
BEGIN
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
        IF v LIKE '%fdi_dat_concepto%' THEN
            v_new := regexp_replace(
                v,
                'JOIN[[:space:]]+public\.fdi_dat_concepto[[:space:]]+co[[:space:]]+ON[[:space:]]+co\.id[[:space:]]*=[[:space:]]*c\.id_concepto',
                'JOIN public.fdi_dat_inversor co ON co.id = c.id_inversor AND co.id_tienda = c.id_tienda',
                'g');
            v_new := replace(v_new, 'co.denominacion AS concepto_destino', 'co.nombre::character varying AS concepto_destino');
            v_new := replace(v_new, 'co.denominacion AS concepto', 'co.nombre::character varying AS concepto');
            v_new := replace(v_new, 'co.denominacion', 'co.nombre::character varying');
            v_new := replace(v_new, 'c.id_concepto', 'c.id_inversor');
            v_new := replace(
                v_new,
                'p_id_concepto IS NULL OR c.id_inversor = p_id_concepto',
                'p_id_concepto IS NULL');
            IF v_new = v THEN
                RAISE EXCEPTION '% cita el concepto y el reemplazo no cambió el cuerpo', r.proname;
            END IF;
            EXECUTE v_new;
        ELSIF position('fdi_dat_inversor co' in pg_get_functiondef(r.oid)) = 0 THEN
            RAISE EXCEPTION '% no enlaza ni el concepto ni el inversor', r.proname;
        END IF;
    END LOOP;

    IF EXISTS (
        SELECT 1
          FROM pg_proc p
          JOIN pg_namespace n ON n.oid = p.pronamespace
         WHERE n.nspname = 'public'
           AND p.prokind = 'f'
           AND (
               position('fdi_dat_concepto' in pg_get_functiondef(p.oid)) > 0
               OR position('c.id_concepto' in pg_get_functiondef(p.oid)) > 0
           )
    ) THEN
        RAISE EXCEPTION
            'Queda una función que todavía lee fdi_dat_concepto o c.id_concepto';
    END IF;
END;
$rew$;

ALTER TABLE public.fdi_dat_cuenta
    DROP CONSTRAINT IF EXISTS fdi_dat_cuenta_id_concepto_fkey;
ALTER TABLE public.fdi_dat_cuenta
    DROP COLUMN IF EXISTS id_concepto;

ALTER TABLE public.fdi_dat_movimiento
    ADD COLUMN IF NOT EXISTS motivo text,
    ADD COLUMN IF NOT EXISTS descripcion text;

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
        'devolucion_compra',
        'abono_inversor',
        'retiro'
    ]::text[]));

-- Postgres no admite CHECK diferible. Un constraint trigger sí se puede
-- aplazar: el helper inserta el retiro y la RPC escribe motivo y descripción
-- antes de que la guarda corra.
CREATE OR REPLACE FUNCTION public.fn_fdi_retiro_exige_texto()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $function$
DECLARE
    v_tipo text;
    v_motivo text;
    v_desc text;
BEGIN
    -- Diferido, el INSERT ya puede haber sido completado con el UPDATE de la
    -- RPC. Se lee la fila vigente, no la foto del INSERT.
    SELECT m.tipo::text, m.motivo, m.descripcion
      INTO v_tipo, v_motivo, v_desc
      FROM public.fdi_dat_movimiento m
     WHERE m.id = NEW.id;
    IF NOT FOUND OR v_tipo IS DISTINCT FROM 'retiro' THEN
        RETURN NULL;
    END IF;
    IF length(btrim(COALESCE(v_motivo, ''))) = 0
       OR length(btrim(COALESCE(v_desc, ''))) = 0 THEN
        RAISE EXCEPTION 'El retiro exige motivo y descripción'
            USING ERRCODE = '22023';
    END IF;
    RETURN NULL;
END;
$function$;

DROP TRIGGER IF EXISTS trg_fdi_retiro_texto ON public.fdi_dat_movimiento;
CREATE CONSTRAINT TRIGGER trg_fdi_retiro_texto
    AFTER INSERT OR UPDATE OF tipo, motivo, descripcion
    ON public.fdi_dat_movimiento
    DEFERRABLE INITIALLY IMMEDIATE
    FOR EACH ROW
    WHEN (NEW.tipo::text = 'retiro')
    EXECUTE FUNCTION public.fn_fdi_retiro_exige_texto();

COMMENT ON COLUMN public.fdi_dat_movimiento.motivo IS
    'Por qué se retiró el dinero. Obligatorio cuando tipo = retiro (D13).';
COMMENT ON COLUMN public.fdi_dat_movimiento.descripcion IS
    'Descripción libre del retiro. Obligatoria cuando tipo = retiro (D13).';

CREATE OR REPLACE FUNCTION public.fn_fdi_extraer(
    p_id_tienda        bigint,
    p_id_cuenta        bigint,
    p_id_medio_pago    smallint,
    p_moneda           text,
    p_monto            numeric,
    p_motivo           text,
    p_descripcion      text,
    p_idempotency_key  uuid DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
    v_cuenta  public.fdi_dat_cuenta%ROWTYPE;
    v_motivo  text := NULLIF(btrim(COALESCE(p_motivo, '')), '');
    v_desc    text := NULLIF(btrim(COALESCE(p_descripcion, '')), '');
    v_moneda  text := upper(btrim(COALESCE(p_moneda, '')));
    v_id      bigint;
    v_previo  bigint;
BEGIN
    IF NOT COALESCE(public.fn_user_is_dueno(p_id_tienda), false) THEN
        RAISE EXCEPTION 'SOLO_DUENO: solo el dueño puede extraer de una cuenta del fondo'
            USING ERRCODE = '42501';
    END IF;
    IF p_monto IS NULL OR p_monto <= 0 OR p_monto <> round(p_monto, 2) THEN
        RAISE EXCEPTION 'El monto de la extracción debe ser mayor que 0 y con dos decimales'
            USING ERRCODE = '22023';
    END IF;
    IF v_moneda = '' THEN
        RAISE EXCEPTION 'La moneda es obligatoria' USING ERRCODE = '22023';
    END IF;
    IF v_motivo IS NULL OR v_desc IS NULL THEN
        RAISE EXCEPTION 'El retiro exige motivo y descripción' USING ERRCODE = '22023';
    END IF;

    SELECT * INTO v_cuenta
      FROM public.fdi_dat_cuenta
     WHERE id = p_id_cuenta
       AND id_tienda = p_id_tienda
     FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'La cuenta % no es de la tienda %', p_id_cuenta, p_id_tienda
            USING ERRCODE = 'P0002';
    END IF;
    IF NOT v_cuenta.activo THEN
        RAISE EXCEPTION 'La cuenta % está inactiva', p_id_cuenta
            USING ERRCODE = '22023';
    END IF;

    IF p_idempotency_key IS NOT NULL THEN
        SELECT m.id INTO v_previo
          FROM public.fdi_dat_movimiento m
         WHERE m.id_tienda = p_id_tienda
           AND m.tipo = 'retiro'
           AND m.idempotency_key = p_idempotency_key;
        IF v_previo IS NOT NULL THEN
            RETURN jsonb_build_object(
                'status', 'ok',
                'duplicada', true,
                'id_movimiento', v_previo);
        END IF;
    END IF;

    -- El helper inserta el retiro sin motivo. La guarda es diferible y se
    -- comprueba al cerrar esta función, ya con motivo y descripción escritos.
    SET CONSTRAINTS trg_fdi_retiro_texto DEFERRED;

    v_id := public._fdi_aplicar_movimiento(
        p_id_tienda, p_id_cuenta, p_id_medio_pago, v_moneda, -p_monto, 'retiro',
        p_observacion := v_motivo,
        p_idempotency_key := p_idempotency_key);

    UPDATE public.fdi_dat_movimiento
       SET motivo = v_motivo,
           descripcion = v_desc,
           idempotency_key = COALESCE(idempotency_key, p_idempotency_key),
           created_by = COALESCE(created_by, auth.uid())
     WHERE id = v_id
       AND id_tienda = p_id_tienda
       AND tipo = 'retiro';
    IF NOT FOUND THEN
        RAISE EXCEPTION 'El movimiento del retiro no quedó registrado';
    END IF;

    RETURN jsonb_build_object(
        'status', 'ok',
        'duplicada', false,
        'id_movimiento', v_id,
        'id_inversor', v_cuenta.id_inversor);
END;
$function$;

COMMENT ON FUNCTION public.fn_fdi_extraer(bigint, bigint, smallint, text, numeric, text, text, uuid) IS
    'Retiro del dueño desde una cuenta de inversor (D13). Descuenta el saldo, exige motivo y descripción, y es idempotente por p_idempotency_key. tipo = retiro.';

REVOKE ALL ON FUNCTION public.fn_fdi_extraer(bigint, bigint, smallint, text, numeric, text, text, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.fn_fdi_extraer(bigint, bigint, smallint, text, numeric, text, text, uuid)
    TO anon, authenticated, service_role;

DO $fin$
BEGIN
    IF EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema = 'public' AND table_name = 'fdi_dat_cuenta'
           AND column_name = 'id_concepto'
    ) THEN
        RAISE EXCEPTION 'id_concepto sigue en fdi_dat_cuenta';
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.fdi_dat_cuenta WHERE id_inversor IS NULL
    ) THEN
        RAISE EXCEPTION 'Quedó una cuenta sin inversor';
    END IF;
END;
$fin$;

COMMIT;
