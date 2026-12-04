-- ============================================================================
-- 00_limpieza_newa.sql — fase 0 (D14) de devolución de capital
--
-- SOLO newa. Vacía los datos del módulo FDI y deja el esquema (tablas,
-- funciones, RLS, policies) intacto. No hay backfill: la fase 1 parte de cero.
--
-- Qué borra
--   * Todas las filas de las tablas public.fdi_* (libro, compras, aportes,
--     cuentas, inversores, combustible, conciliaciones).
--   * Las filas de app_dat_recepcion_producto_costo que apuntan a una
--     recepción o un ajuste de compra FDI (si no, la FK impide borrar la compra).
--   * fdi_idempotency_key y fdi_solicitud en app_dat_operacion_recepcion.
--
-- Qué no toca
--   * Productos, inventario, operaciones, ventas, precio_promedio.
--   * El costo promedio que las recepciones ya escribieron se queda: no es
--     una fila FDI y este reset no reescribe historia operativa.
--
-- Reversible mientras exista el esquema fdi_bak_d14 (copia completa + los
-- vínculos externos). Restaurar: 00_limpieza_newa_rollback.sql.
-- Si el esquema de respaldo ya existe, este script se niega: no pisa la
-- única copia. Para repetir el reset hay que borrarlo a mano, y con eso se
-- pierde la vuelta atrás.
--
-- El trigger fn_fdi_aporte_validar rechaza el DELETE de un aporte. Los
-- triggers de usuario se apagan dentro de esta transacción y se vuelven a
-- encender antes del COMMIT. Las FK siguen activas.
-- ============================================================================

BEGIN;

DO $limpieza$
DECLARE
    v_tabla          text;
    v_n              bigint;
    v_antes          bigint;
    v_cols_self      smallint[];
    v_col            text;
    v_oid            oid;
    v_notnull        boolean;
    v_rondas         int := 0;
    v_testigo        record;
    v_tg             record;
BEGIN
    IF to_regclass('public.fdi_dat_liquidacion_combustible') IS NULL THEN
        RAISE EXCEPTION
            'Falta fdi_dat_liquidacion_combustible: este reset es el de newa, no el de una base sin el módulo';
    END IF;

    IF NOT (
        coalesce(current_setting('is_superuser'), 'off') = 'on'
        OR EXISTS (
            SELECT 1 FROM pg_roles
             WHERE rolname = current_user AND rolbypassrls
        )
    ) THEN
        RAISE EXCEPTION
            'El reset se ejecuta como postgres (bypass RLS). Rol actual: %', current_user;
    END IF;

    IF EXISTS (
        SELECT 1
          FROM pg_class c
          JOIN pg_namespace n ON n.oid = c.relnamespace
         WHERE n.nspname = 'public'
           AND c.relkind = 'r'
           AND c.relname LIKE 'fdi\_%' ESCAPE '\'
           AND c.relowner <> to_regrole(current_user)
    ) AND coalesce(current_setting('is_superuser'), 'off') <> 'on' THEN
        RAISE EXCEPTION
            'El rol % no es dueño de todas las tablas FDI y no puede apagar sus triggers',
            current_user;
    END IF;

    IF EXISTS (SELECT 1 FROM pg_namespace WHERE nspname = 'fdi_bak_d14') THEN
        RAISE EXCEPTION
            'Ya existe el esquema fdi_bak_d14. No se pisa el respaldo. Restaura con 00_limpieza_newa_rollback.sql o, si ya no hace falta volver atrás, DROP SCHEMA fdi_bak_d14 CASCADE y vuelve a correr este script';
    END IF;

    IF EXISTS (SELECT 1 FROM public.imp_dat_factura WHERE id_compra IS NOT NULL)
       OR EXISTS (SELECT 1 FROM public.prv_dat_factura WHERE id_compra IS NOT NULL) THEN
        RAISE EXCEPTION
            'Hay facturas (imp_dat_factura o prv_dat_factura) ligadas a una compra FDI. Este reset no las desvincula';
    END IF;

    CREATE SCHEMA fdi_bak_d14;
    REVOKE ALL ON SCHEMA fdi_bak_d14 FROM PUBLIC;

    CREATE TABLE fdi_bak_d14._manifest (
        tabla text PRIMARY KEY,
        filas bigint NOT NULL
    );

    CREATE TABLE fdi_bak_d14._testigos (
        tabla text PRIMARY KEY,
        filas bigint NOT NULL
    );

    INSERT INTO fdi_bak_d14._testigos (tabla, filas)
    SELECT 'app_dat_producto', count(*) FROM public.app_dat_producto
    UNION ALL
    SELECT 'app_dat_inventario_productos', count(*) FROM public.app_dat_inventario_productos
    UNION ALL
    SELECT 'app_dat_operaciones', count(*) FROM public.app_dat_operaciones;

    CREATE TABLE fdi_bak_d14._triggers_off (
        tgrelid oid NOT NULL,
        tgname  name NOT NULL,
        PRIMARY KEY (tgrelid, tgname)
    );

    INSERT INTO fdi_bak_d14._triggers_off (tgrelid, tgname)
    SELECT t.tgrelid, t.tgname
      FROM pg_trigger t
      JOIN pg_class c ON c.oid = t.tgrelid
      JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE n.nspname = 'public'
       AND c.relname LIKE 'fdi\_%' ESCAPE '\'
       AND NOT t.tgisinternal
       AND t.tgenabled = 'D';

    FOR v_tabla IN
        SELECT c.relname
          FROM pg_class c
          JOIN pg_namespace n ON n.oid = c.relnamespace
         WHERE n.nspname = 'public'
           AND c.relkind = 'r'
           AND c.relname LIKE 'fdi\_%' ESCAPE '\'
         ORDER BY c.relname
    LOOP
        EXECUTE format(
            'CREATE TABLE fdi_bak_d14.%I AS TABLE public.%I',
            v_tabla, v_tabla);
        EXECUTE format('SELECT count(*) FROM fdi_bak_d14.%I', v_tabla) INTO v_n;
        INSERT INTO fdi_bak_d14._manifest (tabla, filas) VALUES (v_tabla, v_n);
        EXECUTE format('REVOKE ALL ON TABLE fdi_bak_d14.%I FROM PUBLIC', v_tabla);
    END LOOP;

    CREATE TABLE fdi_bak_d14.recepcion_producto_costo AS
    SELECT *
      FROM public.app_dat_recepcion_producto_costo
     WHERE id_compra_recepcion IS NOT NULL
        OR id_ajuste IS NOT NULL;
    REVOKE ALL ON TABLE fdi_bak_d14.recepcion_producto_costo FROM PUBLIC;

    CREATE TABLE fdi_bak_d14.operacion_recepcion_fdi AS
    SELECT id_operacion, fdi_idempotency_key, fdi_solicitud
      FROM public.app_dat_operacion_recepcion
     WHERE fdi_idempotency_key IS NOT NULL
        OR fdi_solicitud IS NOT NULL;
    REVOKE ALL ON TABLE fdi_bak_d14.operacion_recepcion_fdi FROM PUBLIC;

    INSERT INTO fdi_bak_d14._manifest (tabla, filas)
    SELECT '#recepcion_producto_costo', count(*) FROM fdi_bak_d14.recepcion_producto_costo
    UNION ALL
    SELECT '#operacion_recepcion_fdi', count(*) FROM fdi_bak_d14.operacion_recepcion_fdi;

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

    DELETE FROM public.app_dat_recepcion_producto_costo
     WHERE id_compra_recepcion IS NOT NULL
        OR id_ajuste IS NOT NULL;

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
            SELECT EXISTS (
                SELECT 1
                  FROM pg_attribute a
                 WHERE a.attrelid = v_oid
                   AND a.attnum = ANY (v_cols_self)
                   AND a.attnotnull
            ) INTO v_notnull;
            IF v_notnull THEN
                RAISE EXCEPTION
                    '%. tiene una FK a sí misma NOT NULL; el reset no sabe anularla', v_tabla;
            END IF;
            FOR v_col IN
                SELECT a.attname
                  FROM pg_attribute a
                 WHERE a.attrelid = v_oid
                   AND a.attnum = ANY (v_cols_self)
            LOOP
                EXECUTE format(
                    'UPDATE public.%I SET %I = NULL WHERE %I IS NOT NULL',
                    v_tabla, v_col, v_col);
            END LOOP;
        END IF;

        EXECUTE format('DELETE FROM public.%I', v_tabla);
        DELETE FROM _fdi_pend WHERE relname = v_tabla;
    END LOOP;

    FOR v_tabla IN
        SELECT c.relname
          FROM pg_class c
          JOIN pg_namespace n ON n.oid = c.relnamespace
         WHERE n.nspname = 'public'
           AND c.relkind = 'r'
           AND c.relname LIKE 'fdi\_%' ESCAPE '\'
    LOOP
        EXECUTE format('ALTER TABLE public.%I ENABLE TRIGGER USER', v_tabla);
        EXECUTE format('SELECT count(*) FROM public.%I', v_tabla) INTO v_n;
        IF v_n <> 0 THEN
            RAISE EXCEPTION 'La tabla % quedó con % filas', v_tabla, v_n;
        END IF;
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

    IF EXISTS (
        SELECT 1 FROM public.app_dat_operacion_recepcion
         WHERE fdi_idempotency_key IS NOT NULL
            OR fdi_solicitud IS NOT NULL
    ) THEN
        RAISE EXCEPTION 'Quedó una recepción con clave o solicitud FDI';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.app_dat_recepcion_producto_costo
         WHERE id_compra_recepcion IS NOT NULL
            OR id_ajuste IS NOT NULL
    ) THEN
        RAISE EXCEPTION 'Quedó un costo de recepción apuntando a una compra FDI';
    END IF;

    REVOKE ALL ON ALL TABLES IN SCHEMA fdi_bak_d14 FROM PUBLIC;
    REVOKE ALL ON ALL TABLES IN SCHEMA fdi_bak_d14 FROM anon, authenticated, service_role;

    FOR v_testigo IN SELECT tabla, filas FROM fdi_bak_d14._testigos LOOP
        EXECUTE format('SELECT count(*) FROM public.%I', v_testigo.tabla) INTO v_antes;
        IF v_antes <> v_testigo.filas THEN
            RAISE EXCEPTION
                'El reset movió %: había % filas y ahora hay %',
                v_testigo.tabla, v_testigo.filas, v_antes;
        END IF;
    END LOOP;

    RAISE NOTICE 'Respaldo fdi_bak_d14 listo. Tablas FDI vacías.';
END;
$limpieza$;

COMMIT;

SELECT tabla, filas
  FROM fdi_bak_d14._manifest
 ORDER BY tabla;
