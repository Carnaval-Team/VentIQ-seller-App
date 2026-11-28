-- ============================================================================
-- verify.sql — Combustibles fase 2 · SOLO LECTURA
--
-- Plan: docs/planes/combustibles/PLAN.md · Fase 2 (exit criteria).
-- Devuelve una fila `(check, ok)` por comprobación: `ok` true es el estado
-- esperado. No escribe nada, así que se puede ejecutar en cualquier momento.
--
--   Con MCP:  execute_sql con este archivo completo.
--   Con psql: psql -f verify.sql
-- ============================================================================

SELECT 'columna fdi_dat_compra_linea.isotanque' AS "check",
       EXISTS (SELECT 1 FROM information_schema.columns
                WHERE table_schema = 'public' AND table_name = 'fdi_dat_compra_linea'
                  AND column_name = 'isotanque'
                  AND data_type = 'text') AS ok
UNION ALL
SELECT 'tabla fdi_dat_combustible_movimiento',
       to_regclass('public.fdi_dat_combustible_movimiento') IS NOT NULL
UNION ALL
SELECT 'tabla fdi_dat_combustible_venta',
       to_regclass('public.fdi_dat_combustible_venta') IS NOT NULL
UNION ALL
SELECT 'columnas del ledger de movimiento (12)',
       (SELECT count(*) = 12 FROM information_schema.columns
         WHERE table_schema = 'public' AND table_name = 'fdi_dat_combustible_movimiento'
           AND column_name IN ('id','id_tienda','id_producto','isotanque','tipo','cantidad',
                               'id_operacion','id_compra_linea','nota','created_by',
                               'idempotency_key','created_at'))
UNION ALL
SELECT 'columnas de la asignación de venta (7)',
       (SELECT count(*) = 7 FROM information_schema.columns
         WHERE table_schema = 'public' AND table_name = 'fdi_dat_combustible_venta'
           AND column_name IN ('id_tienda','id_producto','isotanque','id_operacion_venta',
                               'cantidad','id_liquidacion','created_at'))
UNION ALL
SELECT 'CHECK tipo IN (inicial, recepcion, merma, ajuste)',
       EXISTS (SELECT 1 FROM pg_constraint
                WHERE conrelid = 'public.fdi_dat_combustible_movimiento'::regclass
                  AND contype = 'c'
                  AND pg_get_constraintdef(oid) LIKE '%inicial%recepcion%merma%ajuste%')
UNION ALL
SELECT 'RLS activo en fdi_dat_combustible_movimiento',
       EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
                WHERE n.nspname = 'public' AND c.relname = 'fdi_dat_combustible_movimiento'
                  AND c.relrowsecurity)
UNION ALL
SELECT 'RLS activo en fdi_dat_combustible_venta',
       EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
                WHERE n.nspname = 'public' AND c.relname = 'fdi_dat_combustible_venta'
                  AND c.relrowsecurity)
UNION ALL
SELECT '4 policies en fdi_dat_combustible_movimiento',
       (SELECT count(*) = 4 FROM pg_policies
         WHERE schemaname = 'public' AND tablename = 'fdi_dat_combustible_movimiento')
UNION ALL
SELECT '4 policies en fdi_dat_combustible_venta',
       (SELECT count(*) = 4 FROM pg_policies
         WHERE schemaname = 'public' AND tablename = 'fdi_dat_combustible_venta')
UNION ALL
SELECT 'policies SELECT usan fn_user_can_read_tienda',
       (SELECT count(*) = 2 FROM pg_policies
         WHERE schemaname = 'public'
           AND tablename IN ('fdi_dat_combustible_movimiento','fdi_dat_combustible_venta')
           AND cmd = 'SELECT'
           AND qual LIKE '%fn_user_can_read_tienda%')
UNION ALL
SELECT 'policies de escritura usan fn_user_is_gerente_or_superadmin',
       (SELECT count(*) = 6 FROM pg_policies
         WHERE schemaname = 'public'
           AND tablename IN ('fdi_dat_combustible_movimiento','fdi_dat_combustible_venta')
           AND cmd IN ('INSERT','UPDATE','DELETE')
           AND (COALESCE(qual, '') || COALESCE(with_check, '')) LIKE '%fn_user_is_gerente_or_superadmin%')
UNION ALL
SELECT 'UNIQUE idempotency_key en el ledger',
       EXISTS (SELECT 1 FROM pg_constraint
                WHERE conrelid = 'public.fdi_dat_combustible_movimiento'::regclass
                  AND contype = 'u'
                  AND pg_get_constraintdef(oid) = 'UNIQUE (idempotency_key)')
UNION ALL
SELECT 'UNIQUE (id_operacion_venta, id_producto, isotanque)',
       EXISTS (SELECT 1 FROM pg_constraint c
                WHERE c.conrelid = 'public.fdi_dat_combustible_venta'::regclass
                  AND c.contype = 'u'
                  AND c.conkey @> ARRAY[(SELECT attnum FROM pg_attribute
                                          WHERE attrelid = 'public.fdi_dat_combustible_venta'::regclass
                                            AND attname = 'id_operacion_venta')]::smallint[]
                  AND c.conkey @> ARRAY[(SELECT attnum FROM pg_attribute
                                          WHERE attrelid = 'public.fdi_dat_combustible_venta'::regclass
                                            AND attname = 'id_producto')]::smallint[]
                  AND c.conkey @> ARRAY[(SELECT attnum FROM pg_attribute
                                          WHERE attrelid = 'public.fdi_dat_combustible_venta'::regclass
                                            AND attname = 'isotanque')]::smallint[])
UNION ALL
SELECT 'índice (id_tienda, id_producto, isotanque) de venta',
       to_regclass('public.idx_combustible_venta_tienda_prod_tanque') IS NOT NULL
UNION ALL
SELECT 'UNIQUE parcial (id_operacion, id_compra_linea) de recepción',
       to_regclass('public.uq_combustible_mov_recepcion') IS NOT NULL
UNION ALL
SELECT 'motivo de extracción «Merma»',
       EXISTS (SELECT 1 FROM public.app_nom_motivo_extraccion
                WHERE lower(btrim(denominacion)) IN ('merma','merma / daño'))
UNION ALL
SELECT 'fn_combustible_normalizar(text)',
       to_regprocedure('public.fn_combustible_normalizar(text)') IS NOT NULL
UNION ALL
SELECT 'fn_combustible_normalizar normaliza (upper + espacios)',
       public.fn_combustible_normalizar('  tanque   1 ') = 'TANQUE 1'
       AND public.fn_combustible_normalizar('   ') IS NULL
UNION ALL
SELECT 'fn_combustible_resumen(bigint,date,date)',
       to_regprocedure('public.fn_combustible_resumen(bigint,date,date)') IS NOT NULL
UNION ALL
SELECT 'fn_combustible_asignacion_fifo(bigint,bigint,date,date)',
       to_regprocedure('public.fn_combustible_asignacion_fifo(bigint,bigint,date,date)') IS NOT NULL
UNION ALL
SELECT 'fn_combustible_asignacion_fifo es STABLE',
       EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
                WHERE n.nspname = 'public' AND p.proname = 'fn_combustible_asignacion_fifo'
                  AND p.provolatile = 's')
UNION ALL
SELECT 'fn_combustible_detalle(bigint,bigint,text,date,date)',
       to_regprocedure('public.fn_combustible_detalle(bigint,bigint,text,date,date)') IS NOT NULL
UNION ALL
SELECT 'firma intacta fn_fdi_compra_crear',
       to_regprocedure('public.fn_fdi_compra_crear(bigint,bigint,text,date,text,numeric,jsonb,jsonb,text,text,text,uuid)') IS NOT NULL
UNION ALL
SELECT 'firma intacta fn_fdi_compra_editar',
       to_regprocedure('public.fn_fdi_compra_editar(bigint,text,date,text,numeric,jsonb,jsonb,text)') IS NOT NULL
UNION ALL
SELECT 'firma intacta fn_fdi_compra_detalle',
       to_regprocedure('public.fn_fdi_compra_detalle(bigint)') IS NOT NULL
UNION ALL
SELECT 'firma intacta fn_fdi_compra_recepcion_pendiente',
       to_regprocedure('public.fn_fdi_compra_recepcion_pendiente(bigint)') IS NOT NULL
UNION ALL
SELECT 'firma intacta fn_fdi_compra_vincular_recepcion',
       to_regprocedure('public.fn_fdi_compra_vincular_recepcion(bigint,bigint,jsonb,boolean,numeric,numeric,numeric,text)') IS NOT NULL
UNION ALL
SELECT 'fn_fdi_compra_crear exige ISOTANQUE_REQUERIDO',
       position('ISOTANQUE_REQUERIDO' in
                pg_get_functiondef('public.fn_fdi_compra_crear(bigint,bigint,text,date,text,numeric,jsonb,jsonb,text,text,text,uuid)'::regprocedure)) > 0
UNION ALL
SELECT 'fn_fdi_compra_editar exige ISOTANQUE_REQUERIDO',
       position('ISOTANQUE_REQUERIDO' in
                pg_get_functiondef('public.fn_fdi_compra_editar(bigint,text,date,text,numeric,jsonb,jsonb,text)'::regprocedure)) > 0
UNION ALL
SELECT 'fn_fdi_compra_detalle devuelve isotanque',
       position('isotanque' in
                pg_get_functiondef('public.fn_fdi_compra_detalle(bigint)'::regprocedure)) > 0
UNION ALL
SELECT 'fn_fdi_compra_recepcion_pendiente devuelve isotanque',
       position('isotanque' in
                pg_get_functiondef('public.fn_fdi_compra_recepcion_pendiente(bigint)'::regprocedure)) > 0
UNION ALL
SELECT 'fn_fdi_compra_vincular_recepcion escribe el sub-libro',
       position('fdi_dat_combustible_movimiento' in
                pg_get_functiondef('public.fn_fdi_compra_vincular_recepcion(bigint,bigint,jsonb,boolean,numeric,numeric,numeric,text)'::regprocedure)) > 0
UNION ALL
SELECT 'fn_fdi_crear_liquidacion sigue con 11 parámetros',
       (SELECT COALESCE(array_length(p.proargnames, 1), 0) = 11
          FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
         WHERE n.nspname = 'public' AND p.proname = 'fn_fdi_crear_liquidacion'
         LIMIT 1)
-- ---------------------------------------------------------------------------
-- Fase 6 · acciones del isotanque (04_acciones.sql)
-- ---------------------------------------------------------------------------
UNION ALL
SELECT 'fn_combustible_recibir_mas(bigint,bigint,text,numeric,numeric,bigint,text,uuid)',
       to_regprocedure('public.fn_combustible_recibir_mas(bigint,bigint,text,numeric,numeric,bigint,text,uuid)') IS NOT NULL
UNION ALL
SELECT 'fn_combustible_registrar_merma(bigint,bigint,text,numeric,text,bigint,text,uuid)',
       to_regprocedure('public.fn_combustible_registrar_merma(bigint,bigint,text,numeric,text,bigint,text,uuid)') IS NOT NULL
UNION ALL
SELECT 'fn_combustible_asignar_inicial(bigint,bigint,text,numeric,text)',
       to_regprocedure('public.fn_combustible_asignar_inicial(bigint,bigint,text,numeric,text)') IS NOT NULL
UNION ALL
SELECT 'las tres acciones son SECURITY DEFINER',
       (SELECT count(*) = 3
          FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
         WHERE n.nspname = 'public'
           AND p.prosecdef
           AND p.proname IN ('fn_combustible_recibir_mas',
                             'fn_combustible_registrar_merma',
                             'fn_combustible_asignar_inicial'))
UNION ALL
SELECT 'las tres acciones fijan search_path = public',
       (SELECT count(*) = 3
          FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
         WHERE n.nspname = 'public'
           AND p.proname IN ('fn_combustible_recibir_mas',
                             'fn_combustible_registrar_merma',
                             'fn_combustible_asignar_inicial')
           AND p.proconfig IS NOT NULL
           AND 'search_path=public' = ANY (p.proconfig))
UNION ALL
SELECT 'las tres acciones exigen gerente/dueño/superadmin (42501)',
       (SELECT count(*) = 3
          FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
         WHERE n.nspname = 'public'
           AND p.proname IN ('fn_combustible_recibir_mas',
                             'fn_combustible_registrar_merma',
                             'fn_combustible_asignar_inicial')
           AND position('fn_user_is_gerente_or_superadmin' IN pg_get_functiondef(p.oid)) > 0
           AND position('app_dat_dueno' IN pg_get_functiondef(p.oid)) > 0
           AND position('42501' IN pg_get_functiondef(p.oid)) > 0)
UNION ALL
SELECT 'recibir_mas reutiliza recepción + completado en una transacción',
       (SELECT position('fn_registrar_recepcion_con_inventario' IN d) > 0
               AND position('fn_completar_recepcion_operacion' IN d) > 0
          FROM (SELECT pg_get_functiondef('public.fn_combustible_recibir_mas(bigint,bigint,text,numeric,numeric,bigint,text,uuid)'::regprocedure) AS d) s)
UNION ALL
SELECT 'recibir_mas es idempotente por p_idempotency_key',
       (SELECT position('idempotency_key' IN d) > 0
               AND position('idempotent_replay' IN d) > 0
          FROM (SELECT pg_get_functiondef('public.fn_combustible_recibir_mas(bigint,bigint,text,numeric,numeric,bigint,text,uuid)'::regprocedure) AS d) s)
UNION ALL
SELECT 'merma resuelve el motivo por denominación (no por id fijo)',
       (SELECT position('app_nom_motivo_extraccion' IN d) > 0
               AND position('lower(btrim(m.denominacion))' IN d) > 0
               AND d !~ 'p_id_motivo_operacion\s*:=\s*[0-9]'
          FROM (SELECT pg_get_functiondef('public.fn_combustible_registrar_merma(bigint,bigint,text,numeric,text,bigint,text,uuid)'::regprocedure) AS d) s)
UNION ALL
SELECT 'merma usa la extracción existente y no el ajuste de motivo libre',
       (SELECT position('fn_crear_extraccion_con_movimiento_v2' IN d) > 0
               AND position('fn_insertar_ajuste_inventario2' IN d) = 0
          FROM (SELECT pg_get_functiondef('public.fn_combustible_registrar_merma(bigint,bigint,text,numeric,text,bigint,text,uuid)'::regprocedure) AS d) s)
UNION ALL
SELECT 'merma rechaza MERMA_EXCEDE_EXISTENCIA',
       position('MERMA_EXCEDE_EXISTENCIA' IN
                pg_get_functiondef('public.fn_combustible_registrar_merma(bigint,bigint,text,numeric,text,bigint,text,uuid)'::regprocedure)) > 0
UNION ALL
SELECT 'merma calcula la existencia con las reglas del resumen (estado 3/4 fuera)',
       (SELECT position('COALESCE(e.ultimo_estado, 0) IN (3, 4)' IN d) > 0
               AND position('fn_combustible_asignacion_fifo' IN d) > 0
          FROM (SELECT pg_get_functiondef('public.fn_combustible_registrar_merma(bigint,bigint,text,numeric,text,bigint,text,uuid)'::regprocedure) AS d) s)
UNION ALL
SELECT 'asignar_inicial es única por tanque y no mueve stock real',
       (SELECT position('INICIAL_YA_ASIGNADA' IN d) > 0
               AND position('app_dat_inventario_productos' IN d) = 0
          FROM (SELECT pg_get_functiondef('public.fn_combustible_asignar_inicial(bigint,bigint,text,numeric,text)'::regprocedure) AS d) s)
UNION ALL
SELECT 'índice único parcial de existencia inicial',
       to_regclass('public.uq_combustible_mov_inicial') IS NOT NULL
       AND pg_get_indexdef('public.uq_combustible_mov_inicial'::regclass)
           LIKE '%UNIQUE%WHERE (tipo = ''inicial''::text)%'
UNION ALL
SELECT 'anon no puede ejecutar las acciones del isotanque',
       NOT has_function_privilege('anon', 'public.fn_combustible_recibir_mas(bigint,bigint,text,numeric,numeric,bigint,text,uuid)', 'EXECUTE')
       AND NOT has_function_privilege('anon', 'public.fn_combustible_registrar_merma(bigint,bigint,text,numeric,text,bigint,text,uuid)', 'EXECUTE')
       AND NOT has_function_privilege('anon', 'public.fn_combustible_asignar_inicial(bigint,bigint,text,numeric,text)', 'EXECUTE')
UNION ALL
SELECT 'authenticated puede ejecutar las acciones del isotanque',
       has_function_privilege('authenticated', 'public.fn_combustible_recibir_mas(bigint,bigint,text,numeric,numeric,bigint,text,uuid)', 'EXECUTE')
       AND has_function_privilege('authenticated', 'public.fn_combustible_registrar_merma(bigint,bigint,text,numeric,text,bigint,text,uuid)', 'EXECUTE')
       AND has_function_privilege('authenticated', 'public.fn_combustible_asignar_inicial(bigint,bigint,text,numeric,text)', 'EXECUTE')
-- ---------------------------------------------------------------------------
-- Fase 7 · liquidación por isotanque (05_liquidacion.sql)
-- ---------------------------------------------------------------------------
UNION ALL
SELECT 'tabla fdi_dat_liquidacion_combustible',
       to_regclass('public.fdi_dat_liquidacion_combustible') IS NOT NULL
UNION ALL
SELECT 'columnas del satélite (5)',
       (SELECT count(*) = 5 FROM information_schema.columns
         WHERE table_schema = 'public' AND table_name = 'fdi_dat_liquidacion_combustible'
           AND column_name IN ('id_liquidacion','id_tienda','id_producto','isotanque','created_at'))
UNION ALL
SELECT 'RLS activo en fdi_dat_liquidacion_combustible',
       EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
                WHERE n.nspname = 'public' AND c.relname = 'fdi_dat_liquidacion_combustible'
                  AND c.relrowsecurity)
UNION ALL
SELECT 'policy SELECT del satélite por fn_user_can_read_tienda',
       EXISTS (SELECT 1 FROM pg_policies
                WHERE schemaname = 'public' AND tablename = 'fdi_dat_liquidacion_combustible'
                  AND cmd = 'SELECT'
                  AND qual LIKE '%fn_user_can_read_tienda%')
UNION ALL
SELECT 'PK del satélite es id_liquidacion',
       EXISTS (SELECT 1 FROM pg_constraint c
                WHERE c.conrelid = 'public.fdi_dat_liquidacion_combustible'::regclass
                  AND c.contype = 'p'
                  AND c.conkey = ARRAY[(SELECT attnum FROM pg_attribute
                                         WHERE attrelid = 'public.fdi_dat_liquidacion_combustible'::regclass
                                           AND attname = 'id_liquidacion')]::smallint[])
UNION ALL
SELECT 'FK satélite → liquidación ON DELETE CASCADE',
       EXISTS (SELECT 1 FROM pg_constraint
                WHERE conrelid = 'public.fdi_dat_liquidacion_combustible'::regclass
                  AND contype = 'f'
                  AND confrelid = 'public.fdi_dat_liquidacion'::regclass
                  AND confdeltype = 'c')
UNION ALL
SELECT 'índice (id_tienda, id_producto, isotanque) del satélite',
       to_regclass('public.idx_fdi_liquidacion_combustible_alcance') IS NOT NULL
UNION ALL
SELECT 'helper _fdi_combustible_ventas_elegibles(bigint,bigint,text,date,date,text)',
       to_regprocedure('public._fdi_combustible_ventas_elegibles(bigint,bigint,text,date,date,text)') IS NOT NULL
UNION ALL
SELECT 'el helper es STABLE y SECURITY DEFINER',
       EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
                WHERE n.nspname = 'public'
                  AND p.proname = '_fdi_combustible_ventas_elegibles'
                  AND p.provolatile = 's' AND p.prosecdef)
UNION ALL
SELECT 'el helper usa fn_combustible_asignacion_fifo y _fdi_ops_elegibles',
       (SELECT position('fn_combustible_asignacion_fifo' IN d) > 0
               AND position('_fdi_ops_elegibles' IN d) > 0
          FROM (SELECT pg_get_functiondef('public._fdi_combustible_ventas_elegibles(bigint,bigint,text,date,date,text)'::regprocedure) AS d) s)
UNION ALL
SELECT 'fn_fdi_liquidacion_combustible_preview(bigint,bigint,text,date,date,text)',
       to_regprocedure('public.fn_fdi_liquidacion_combustible_preview(bigint,bigint,text,date,date,text)') IS NOT NULL
UNION ALL
SELECT 'el preview es STABLE',
       EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
                WHERE n.nspname = 'public'
                  AND p.proname = 'fn_fdi_liquidacion_combustible_preview'
                  AND p.provolatile = 's')
UNION ALL
SELECT 'el preview no escribe',
       (SELECT NOT (position('INSERT INTO' IN d) > 0
                    OR position('UPDATE public.' IN d) > 0
                    OR position('DELETE FROM' IN d) > 0)
          FROM (SELECT pg_get_functiondef('public.fn_fdi_liquidacion_combustible_preview(bigint,bigint,text,date,date,text)'::regprocedure) AS d) s)
UNION ALL
SELECT 'el preview devuelve las cifras y avisos de la fase 7',
       (SELECT position('venta_total' IN d) > 0
               AND position('costo_total' IN d) > 0
               AND position('ganancia' IN d) > 0
               AND position('ordenes_ya_liquidadas' IN d) > 0
               AND position('ventas_mixtas' IN d) > 0
               AND position('sin_asignar' IN d) > 0
               AND position('puede_liquidar' IN d) > 0
          FROM (SELECT pg_get_functiondef('public.fn_fdi_liquidacion_combustible_preview(bigint,bigint,text,date,date,text)'::regprocedure) AS d) s)
UNION ALL
SELECT 'firma fn_fdi_crear_liquidacion_combustible (11 parámetros)',
       (SELECT COALESCE(array_length(p.proargnames, 1), 0) = 11
          FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
         WHERE n.nspname = 'public' AND p.proname = 'fn_fdi_crear_liquidacion_combustible'
         LIMIT 1)
UNION ALL
SELECT 'la liquidación por tanque es SECURITY DEFINER con search_path',
       EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
                WHERE n.nspname = 'public'
                  AND p.proname = 'fn_fdi_crear_liquidacion_combustible'
                  AND p.prosecdef
                  AND p.proconfig IS NOT NULL
                  AND 'search_path=public' = ANY (p.proconfig))
UNION ALL
SELECT 'exige gerente/superadmin en servidor (42501)',
       (SELECT position('fn_user_is_gerente_or_superadmin' IN d) > 0
               AND position('42501' IN d) > 0
          FROM (SELECT pg_get_functiondef('public.fn_fdi_crear_liquidacion_combustible(bigint,bigint,text,date,date,text,bigint,jsonb,text,uuid,boolean)'::regprocedure) AS d) s)
UNION ALL
SELECT 'exige dueño cuando hay ganancia retirada (SOLO_DUENO)',
       (SELECT position('SOLO_DUENO' IN d) > 0
               AND position('fn_user_is_dueno' IN d) > 0
          FROM (SELECT pg_get_functiondef('public.fn_fdi_crear_liquidacion_combustible(bigint,bigint,text,date,date,text,bigint,jsonb,text,uuid,boolean)'::regprocedure) AS d) s)
UNION ALL
SELECT 'rechaza VENTA_MIXTA y falla NO_HAY_ORDENES',
       (SELECT position('VENTA_MIXTA' IN d) > 0
               AND position('NO_HAY_ORDENES' IN d) > 0
          FROM (SELECT pg_get_functiondef('public.fn_fdi_crear_liquidacion_combustible(bigint,bigint,text,date,date,text,bigint,jsonb,text,uuid,boolean)'::regprocedure) AS d) s)
UNION ALL
SELECT 'inserta en fdi_dat_liquidacion_orden (no-solape)',
       (SELECT position('fdi_dat_liquidacion_orden' IN d) > 0
          FROM (SELECT pg_get_functiondef('public.fn_fdi_crear_liquidacion_combustible(bigint,bigint,text,date,date,text,bigint,jsonb,text,uuid,boolean)'::regprocedure) AS d) s)
UNION ALL
SELECT 'congela fdi_dat_combustible_venta con id_liquidacion',
       (SELECT position('fdi_dat_combustible_venta' IN d) > 0
               AND position('id_liquidacion' IN d) > 0
               AND position('CONGELADO_INCOMPLETO' IN d) > 0
          FROM (SELECT pg_get_functiondef('public.fn_fdi_crear_liquidacion_combustible(bigint,bigint,text,date,date,text,bigint,jsonb,text,uuid,boolean)'::regprocedure) AS d) s)
UNION ALL
SELECT 'la liquidación por tanque es idempotente (replay duplicada)',
       (SELECT position('IDEMPOTENCY_KEY_REQUERIDA' IN d) > 0
               AND position('duplicada' IN d) > 0
               AND position('pg_advisory_xact_lock' IN d) > 0
          FROM (SELECT pg_get_functiondef('public.fn_fdi_crear_liquidacion_combustible(bigint,bigint,text,date,date,text,bigint,jsonb,text,uuid,boolean)'::regprocedure) AS d) s)
UNION ALL
SELECT 'la liquidación por tanque delega la elegibilidad en el helper',
       (SELECT position('_fdi_combustible_ventas_elegibles' IN d) > 0
          FROM (SELECT pg_get_functiondef('public.fn_fdi_crear_liquidacion_combustible(bigint,bigint,text,date,date,text,bigint,jsonb,text,uuid,boolean)'::regprocedure) AS d) s)
UNION ALL
SELECT 'no crea ni altera el UNIQUE del no-solape (lo usa tal cual)',
       (SELECT position('UNIQUE (id_operacion_venta' IN d) = 0
               AND position('ALTER TABLE' IN d) = 0
          FROM (SELECT pg_get_functiondef('public.fn_fdi_crear_liquidacion_combustible(bigint,bigint,text,date,date,text,bigint,jsonb,text,uuid,boolean)'::regprocedure) AS d) s)
UNION ALL
SELECT 'anon no ejecuta la liquidación por isotanque',
       NOT has_function_privilege('anon', 'public.fn_fdi_crear_liquidacion_combustible(bigint,bigint,text,date,date,text,bigint,jsonb,text,uuid,boolean)', 'EXECUTE')
       AND NOT has_function_privilege('anon', 'public.fn_fdi_liquidacion_combustible_preview(bigint,bigint,text,date,date,text)', 'EXECUTE')
UNION ALL
SELECT 'authenticated ejecuta el preview y la RPC (no el helper)',
       has_function_privilege('authenticated', 'public.fn_fdi_crear_liquidacion_combustible(bigint,bigint,text,date,date,text,bigint,jsonb,text,uuid,boolean)', 'EXECUTE')
       AND has_function_privilege('authenticated', 'public.fn_fdi_liquidacion_combustible_preview(bigint,bigint,text,date,date,text)', 'EXECUTE')
       AND NOT has_function_privilege('authenticated', 'public._fdi_combustible_ventas_elegibles(bigint,bigint,text,date,date,text)', 'EXECUTE')
UNION ALL
-- Dependencia fuera del módulo pero obligatoria: sin este orden, una
-- liquidación que solo deposita al fondo falla por socios/porcentajes que no
-- se usan. Ver sql_updates/fix_fdi_reparto_ganancia_retirada_cero.sql.
SELECT 'fn_fdi_repartir_ganancia sale por retirada 0 antes de dueño y suma',
       (SELECT position('monto_ganancia_retirada = 0' IN d) > 0
               AND position('monto_ganancia_retirada = 0' IN d) < position('Solo el dueño puede liquidar' IN d)
               AND position('monto_ganancia_retirada = 0' IN d) < position('debe sumar 100' IN d)
          FROM (SELECT pg_get_functiondef('public.fn_fdi_repartir_ganancia'::regproc) AS d) s)
UNION ALL
SELECT 'la liquidación global conserva una sola firma de 11 parámetros',
       (SELECT count(*) = 1
          FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
         WHERE n.nspname = 'public' AND p.proname = 'fn_fdi_crear_liquidacion'
           AND pg_get_function_identity_arguments(p.oid) LIKE '%p_repartir_igual boolean%')
ORDER BY "check";