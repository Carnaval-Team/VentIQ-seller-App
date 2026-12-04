-- ============================================================================
-- 00_limpieza_newa_rollback.sql — deshace 00_limpieza_newa.sql
--
-- Vuelve a cargar las filas FDI y los vínculos externos desde fdi_bak_d14.
-- Lo creado en el módulo después del reset se pierde: el respaldo es el
-- estado anterior, no un merge.
--
-- No borra el esquema fdi_bak_d14. Mientras exista, 00_limpieza_newa.sql se
-- niega a correr otra vez.
--
-- Las columnas generadas (monto_eq_total, costo_linea, monto_bruto_importadora)
-- no se insertan: Postgres las recalcula con la misma expresión.
-- ============================================================================

BEGIN;

DO $rollback$
DECLARE
    v_tabla       text;
    v_n           bigint;
    v_esperado    bigint;
    v_oid         oid;
    v_bak         oid;
    v_cols_self   smallint[];
    v_notnull     boolean;
    v_cols        text;
    v_selects     text;
    v_override    text;
    v_set         text;
    v_where       text;
    v_rondas      int := 0;
    v_seq         text;
    v_idmax       bigint;
    v_tg          record;
    v_att         record;
BEGIN
    IF to_regclass('fdi_bak_d14._manifest') IS NULL THEN
        RAISE EXCEPTION
            'No está fdi_bak_d14._manifest. No hay respaldo que restaurar';
    END IF;

    IF NOT (
        coalesce(current_setting('is_superuser'), 'off') = 'on'
        OR EXISTS (
            SELECT 1 FROM pg_roles
             WHERE rolname = current_user AND rolbypassrls
        )
    ) THEN
        RAISE EXCEPTION
            'El rollback se ejecuta como postgres (bypass RLS). Rol actual: %', current_user;
    END IF;

    FOR v_tabla IN
        SELECT c.relname
          FROM pg_class c
          JOIN pg_namespace n ON n.oid = c.relnamespace
         WHERE n.nspname = 'public'
           AND c.relkind = 'r'
           AND c.relname LIKE 'fdi\_%' ESCAPE '\'
    LOOP
        EXECUTE format('ALTER TABLE public.%I DISABLE TRIGGER USER', v_tabla);
    END LOOP;

    IF to_regclass('public.app_dat_recepcion_producto_costo') IS NOT NULL THEN
        DELETE FROM public.app_dat_recepcion_producto_costo c
         WHERE c.id IN (SELECT b.id FROM fdi_bak_d14.recepcion_producto_costo b)
            OR c.id_compra_recepcion IS NOT NULL
            OR c.id_ajuste IS NOT NULL;
    END IF;

    UPDATE public.app_dat_operacion_recepcion
       SET fdi_idempotency_key = NULL,
           fdi_solicitud = NULL
     WHERE fdi_idempotency_key IS NOT NULL
        OR fdi_solicitud IS NOT NULL;

    CREATE TEMP TABLE _fdi_pend (relname name PRIMARY KEY) ON COMMIT DROP;
    INSERT INTO _fdi_pend (relname)
    SELECT c.relname
      FROM pg_class c
      JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE n.nspname = 'public'
       AND c.relkind = 'r'
       AND c.relname LIKE 'fdi\_%' ESCAPE '\';

    WHILE EXISTS (SELECT 1 FROM _fdi_pend) LOOP
        v_rondas := v_rondas + 1;
        IF v_rondas > 100 THEN
            RAISE EXCEPTION 'No se pudo ordenar el borrado FDI: %',
                (SELECT string_agg(relname, ', ' ORDER BY relname) FROM _fdi_pend);
        END IF;

        SELECT p.relname INTO v_tabla
          FROM _fdi_pend p
         WHERE NOT EXISTS (
             SELECT 1
               FROM pg_constraint fk
               JOIN pg_class src ON src.oid = fk.conrelid
               JOIN pg_namespace ns ON ns.oid = src.relnamespace
               JOIN pg_class tgt ON tgt.oid = fk.confrelid
              WHERE fk.contype = 'f'
                AND ns.nspname = 'public'
                AND tgt.relname = p.relname
                AND src.relname <> tgt.relname
                AND src.relname IN (SELECT relname FROM _fdi_pend)
         )
         ORDER BY p.relname
         LIMIT 1;

        IF v_tabla IS NULL THEN
            RAISE EXCEPTION 'Ciclo de FKs entre tablas FDI: %',
                (SELECT string_agg(relname, ', ' ORDER BY relname) FROM _fdi_pend);
        END IF;

        v_oid := format('public.%I', v_tabla)::regclass;
        SELECT coalesce(array_agg(DISTINCT a.attnum), ARRAY[]::smallint[])
          INTO v_cols_self
          FROM pg_constraint fk
          JOIN pg_attribute a
            ON a.attrelid = fk.conrelid
           AND a.attnum = ANY (fk.conkey)
           AND NOT a.attisdropped
         WHERE fk.contype = 'f'
           AND fk.conrelid = v_oid
           AND fk.confrelid = v_oid;

        IF v_cols_self <> ARRAY[]::smallint[] THEN
            FOR v_att IN
                SELECT a.attname
                  FROM pg_attribute a
                 WHERE a.attrelid = v_oid
                   AND a.attnum = ANY (v_cols_self)
                   AND NOT a.attnotnull
            LOOP
                EXECUTE format(
                    'UPDATE public.%I SET %I = NULL WHERE %I IS NOT NULL',
                    v_tabla, v_att.attname, v_att.attname);
            END LOOP;
        END IF;

        EXECUTE format('DELETE FROM public.%I', v_tabla);
        DELETE FROM _fdi_pend WHERE relname = v_tabla;
    END LOOP;

    CREATE TEMP TABLE _fdi_rest (relname name PRIMARY KEY) ON COMMIT DROP;
    INSERT INTO _fdi_rest (relname)
    SELECT tabla FROM fdi_bak_d14._manifest WHERE tabla NOT LIKE '#%';

    v_rondas := 0;
    WHILE EXISTS (SELECT 1 FROM _fdi_rest) LOOP
        v_rondas := v_rondas + 1;
        IF v_rondas > 100 THEN
            RAISE EXCEPTION 'No se pudo ordenar la restauración FDI: %',
                (SELECT string_agg(relname, ', ' ORDER BY relname) FROM _fdi_rest);
        END IF;

        SELECT p.relname INTO v_tabla
          FROM _fdi_rest p
         WHERE NOT EXISTS (
             SELECT 1
               FROM pg_constraint fk
               JOIN pg_class src ON src.oid = fk.conrelid
               JOIN pg_namespace ns ON ns.oid = src.relnamespace
               JOIN pg_class tgt ON tgt.oid = fk.confrelid
              WHERE fk.contype = 'f'
                AND ns.nspname = 'public'
                AND src.relname = p.relname
                AND tgt.relname <> src.relname
                AND tgt.relname IN (SELECT relname FROM _fdi_rest)
         )
         ORDER BY p.relname
         LIMIT 1;

        IF v_tabla IS NULL THEN
            RAISE EXCEPTION 'Ciclo de FKs al restaurar: %',
                (SELECT string_agg(relname, ', ' ORDER BY relname) FROM _fdi_rest);
        END IF;

        IF to_regclass(format('fdi_bak_d14.%I', v_tabla)) IS NULL THEN
            RAISE EXCEPTION 'El respaldo no tiene la tabla %', v_tabla;
        END IF;

        v_oid := format('public.%I', v_tabla)::regclass;
        v_bak := format('fdi_bak_d14.%I', v_tabla)::regclass;

        SELECT coalesce(array_agg(DISTINCT a.attnum), ARRAY[]::smallint[])
          INTO v_cols_self
          FROM pg_constraint fk
          JOIN pg_attribute a
            ON a.attrelid = fk.conrelid
           AND a.attnum = ANY (fk.conkey)
           AND NOT a.attisdropped
         WHERE fk.contype = 'f'
           AND fk.conrelid = v_oid
           AND fk.confrelid = v_oid;

        IF v_cols_self <> ARRAY[]::smallint[] THEN
            SELECT EXISTS (
                SELECT 1 FROM pg_attribute a
                 WHERE a.attrelid = v_oid
                   AND a.attnum = ANY (v_cols_self)
                   AND a.attnotnull
            ) INTO v_notnull;
            IF v_notnull THEN
                RAISE EXCEPTION
                    '%. tiene una FK a sí misma NOT NULL; el rollback no puede aplazarla', v_tabla;
            END IF;
            IF EXISTS (
                SELECT 1
                  FROM pg_index i
                 WHERE i.indrelid = v_oid
                   AND i.indisprimary
                   AND i.indkey && v_cols_self
            ) THEN
                RAISE EXCEPTION
                    'La FK a sí misma de % forma parte de la clave primaria', v_tabla;
            END IF;
        END IF;

        SELECT string_agg(format('%I', a.attname), ', ' ORDER BY a.attnum),
               string_agg(
                   CASE
                       WHEN a.attnum = ANY (v_cols_self) THEN format(
                           'NULL::%s AS %I',
                           format_type(a.atttypid, a.atttypmod),
                           a.attname)
                       ELSE format('%I', a.attname)
                   END,
                   ', ' ORDER BY a.attnum)
          INTO v_cols, v_selects
          FROM pg_attribute a
         WHERE a.attrelid = v_oid
           AND a.attnum > 0
           AND NOT a.attisdropped
           AND a.attgenerated = ''
           AND EXISTS (
               SELECT 1 FROM pg_attribute b
                WHERE b.attrelid = v_bak
                  AND b.attname = a.attname
                  AND b.attnum > 0
                  AND NOT b.attisdropped
           );

        v_override := '';
        IF EXISTS (
            SELECT 1 FROM pg_attribute
             WHERE attrelid = v_oid AND attidentity <> '' AND NOT attisdropped
        ) THEN
            v_override := 'OVERRIDING SYSTEM VALUE';
        END IF;

        EXECUTE format(
            'INSERT INTO public.%I (%s) %s SELECT %s FROM fdi_bak_d14.%I',
            v_tabla, v_cols, v_override, v_selects, v_tabla);

        IF v_cols_self <> ARRAY[]::smallint[] THEN
            SELECT string_agg(
                       format('dst.%I IS NOT DISTINCT FROM src.%I', ka.attname, ka.attname),
                       ' AND ' ORDER BY ka.attnum)
              INTO v_where
              FROM pg_index i
              JOIN pg_attribute ka
                ON ka.attrelid = i.indrelid
               AND ka.attnum = ANY (i.indkey)
               AND NOT ka.attisdropped
             WHERE i.indrelid = v_oid
               AND i.indisprimary;

            IF v_where IS NULL THEN
                RAISE EXCEPTION
                    'La tabla % tiene una FK a sí misma y no tiene clave primaria', v_tabla;
            END IF;

            SELECT string_agg(format('%I = src.%I', a.attname, a.attname), ', ' ORDER BY a.attnum)
              INTO v_set
              FROM pg_attribute a
             WHERE a.attrelid = v_oid
               AND a.attnum = ANY (v_cols_self);

            EXECUTE format(
                'UPDATE public.%I dst SET %s FROM fdi_bak_d14.%I src WHERE %s',
                v_tabla, v_set, v_tabla, v_where);
        END IF;

        FOR v_att IN
            SELECT a.attname
              FROM pg_attribute a
             WHERE a.attrelid = v_oid
               AND a.attnum > 0
               AND NOT a.attisdropped
               AND a.attidentity <> ''
        LOOP
            v_seq := pg_get_serial_sequence(format('public.%I', v_tabla), v_att.attname);
            IF v_seq IS NOT NULL THEN
                EXECUTE format(
                    'SELECT max(%I) FROM public.%I',
                    v_att.attname, v_tabla)
                  INTO v_idmax;
                IF v_idmax IS NOT NULL THEN
                    PERFORM setval(v_seq, v_idmax, true);
                END IF;
            END IF;
        END LOOP;

        DELETE FROM _fdi_rest WHERE relname = v_tabla;
    END LOOP;

    v_oid := 'public.app_dat_recepcion_producto_costo'::regclass;
    v_bak := 'fdi_bak_d14.recepcion_producto_costo'::regclass;
    SELECT string_agg(format('%I', a.attname), ', ' ORDER BY a.attnum),
           string_agg(format('%I', a.attname), ', ' ORDER BY a.attnum)
      INTO v_cols, v_selects
      FROM pg_attribute a
     WHERE a.attrelid = v_oid
       AND a.attnum > 0
       AND NOT a.attisdropped
       AND a.attgenerated = ''
       AND EXISTS (
           SELECT 1 FROM pg_attribute b
            WHERE b.attrelid = v_bak
              AND b.attname = a.attname
              AND NOT b.attisdropped
       );

    v_override := '';
    IF EXISTS (
        SELECT 1 FROM pg_attribute
         WHERE attrelid = v_oid AND attidentity <> '' AND NOT attisdropped
    ) THEN
        v_override := 'OVERRIDING SYSTEM VALUE';
    END IF;

    EXECUTE format(
        'INSERT INTO public.app_dat_recepcion_producto_costo (%s) %s SELECT %s FROM fdi_bak_d14.recepcion_producto_costo',
        v_cols, v_override, v_selects);

    v_seq := pg_get_serial_sequence('public.app_dat_recepcion_producto_costo', 'id');
    IF v_seq IS NOT NULL THEN
        SELECT max(id) INTO v_idmax FROM public.app_dat_recepcion_producto_costo;
        IF v_idmax IS NOT NULL THEN
            PERFORM setval(v_seq, v_idmax, true);
        END IF;
    END IF;

    UPDATE public.app_dat_operacion_recepcion r
       SET fdi_idempotency_key = b.fdi_idempotency_key,
           fdi_solicitud = b.fdi_solicitud
      FROM fdi_bak_d14.operacion_recepcion_fdi b
     WHERE r.id_operacion = b.id_operacion;

    FOR v_tabla IN
        SELECT c.relname
          FROM pg_class c
          JOIN pg_namespace n ON n.oid = c.relnamespace
         WHERE n.nspname = 'public'
           AND c.relkind = 'r'
           AND c.relname LIKE 'fdi\_%' ESCAPE '\'
    LOOP
        EXECUTE format('ALTER TABLE public.%I ENABLE TRIGGER USER', v_tabla);
    END LOOP;

    FOR v_tg IN
        SELECT t.tgrelid::regclass AS rel, o.tgname
          FROM fdi_bak_d14._triggers_off o
          JOIN pg_trigger t
            ON t.tgrelid = o.tgrelid
           AND t.tgname = o.tgname
    LOOP
        EXECUTE format('ALTER TABLE %s DISABLE TRIGGER %I', v_tg.rel, v_tg.tgname);
    END LOOP;

    FOR v_tabla, v_esperado IN
        SELECT tabla, filas FROM fdi_bak_d14._manifest WHERE tabla NOT LIKE '#%'
    LOOP
        EXECUTE format('SELECT count(*) FROM public.%I', v_tabla) INTO v_n;
        IF v_n <> v_esperado THEN
            RAISE EXCEPTION
                'Tras el rollback % tiene % filas y el respaldo %',
                v_tabla, v_n, v_esperado;
        END IF;
    END LOOP;

    SELECT filas INTO v_esperado
      FROM fdi_bak_d14._manifest
     WHERE tabla = '#recepcion_producto_costo';
    SELECT count(*) INTO v_n
      FROM public.app_dat_recepcion_producto_costo c
     WHERE c.id IN (SELECT b.id FROM fdi_bak_d14.recepcion_producto_costo b);
    IF v_n <> v_esperado THEN
        RAISE EXCEPTION
            'Tras el rollback los costos FDI son % y el respaldo %', v_n, v_esperado;
    END IF;

    SELECT filas INTO v_esperado
      FROM fdi_bak_d14._manifest
     WHERE tabla = '#operacion_recepcion_fdi';
    SELECT count(*) INTO v_n
      FROM public.app_dat_operacion_recepcion r
      JOIN fdi_bak_d14.operacion_recepcion_fdi b ON b.id_operacion = r.id_operacion
     WHERE r.fdi_idempotency_key IS NOT DISTINCT FROM b.fdi_idempotency_key
       AND r.fdi_solicitud IS NOT DISTINCT FROM b.fdi_solicitud;
    IF v_n <> v_esperado THEN
        RAISE EXCEPTION
            'Tras el rollback las recepciones con huella FDI son % y el respaldo %',
            v_n, v_esperado;
    END IF;

    RAISE NOTICE 'Datos FDI restaurados desde fdi_bak_d14.';
END;
$rollback$;

COMMIT;
