-- verify/10_liquidacion_sin_merma.sql — solo lectura
SELECT 'preview_sin_merma' AS check,
       position('fn_fdi_capital_merma_a_devolver' in
         pg_get_functiondef('public.fn_fdi_liquidacion_combustible_preview(bigint,bigint,text,date,date,text)'::regprocedure)
       ) = 0
       AND position('capital_merma_a_devolver' in
         pg_get_functiondef('public.fn_fdi_liquidacion_combustible_preview(bigint,bigint,text,date,date,text)'::regprocedure)
       ) = 0 AS ok;

SELECT 'crear_sin_merma',
       position('fn_fdi_registrar_devolucion_merma' in
         pg_get_functiondef('public.fn_fdi_crear_liquidacion_combustible(bigint,bigint,text,date,date,text,bigint,jsonb,text,uuid,boolean)'::regprocedure)
       ) = 0;
