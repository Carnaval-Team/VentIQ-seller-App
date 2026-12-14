-- verify/08_merma_liquidacion_combustible.sql — solo lectura
SELECT 'fn_fdi_capital_merma_a_devolver' AS check,
       to_regprocedure(
           'public.fn_fdi_capital_merma_a_devolver(bigint,bigint,text,numeric,bigint)'
       ) IS NOT NULL AS ok
UNION ALL
SELECT 'fn_fdi_registrar_devolucion_merma',
       to_regprocedure(
           'public.fn_fdi_registrar_devolucion_merma(bigint,bigint,text,bigint,numeric,jsonb)'
       ) IS NOT NULL
UNION ALL
SELECT 'crear_llama_merma',
       position('fn_fdi_registrar_devolucion_merma' in
           pg_get_functiondef(
               'public.fn_fdi_crear_liquidacion_combustible(bigint,bigint,text,date,date,text,bigint,jsonb,text,uuid,boolean)'::regprocedure
           )
       ) > 0
UNION ALL
SELECT 'preview_capital_merma',
       position('capital_merma_a_devolver' in
           pg_get_functiondef(
               'public.fn_fdi_liquidacion_combustible_preview(bigint,bigint,text,date,date,text)'::regprocedure
           )
       ) > 0
UNION ALL
SELECT 'registrar_venta_tipo_origen',
       position('''venta''' in
           pg_get_functiondef(
               'public.fn_fdi_registrar_devolucion_capital(bigint,bigint,text,bigint,numeric,jsonb)'::regprocedure
           )
       ) > 0
UNION ALL
SELECT 'firma_crear_11_args',
       to_regprocedure(
           'public.fn_fdi_crear_liquidacion_combustible(bigint,bigint,text,date,date,text,bigint,jsonb,text,uuid,boolean)'
       ) IS NOT NULL;
