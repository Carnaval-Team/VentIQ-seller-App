-- verify/07_registrar_costo_fuente.sql — solo lectura
SELECT 'fn_fdi_registrar_recepcion_costo_fuentes' AS check,
       to_regprocedure(
           'public.fn_fdi_registrar_recepcion_costo_fuentes(bigint,bigint,bigint,bigint[],text,numeric)'
       ) IS NOT NULL AS ok
UNION ALL
SELECT 'fn_grant_authenticated',
       has_function_privilege(
           'authenticated',
           'public.fn_fdi_registrar_recepcion_costo_fuentes(bigint,bigint,bigint,bigint[],text,numeric)',
           'EXECUTE'
       )
UNION ALL
SELECT 'fn_cuerpo_exige_pagador',
       position('COSTO_RECEPCION_PAGADOR_REQUERIDO' in
           pg_get_functiondef(
               to_regprocedure(
                   'public.fn_fdi_registrar_recepcion_costo_fuentes(bigint,bigint,bigint,bigint[],text,numeric)'
               )
           )
       ) > 0
UNION ALL
SELECT 'fn_escribe_fdi_dat_recepcion_costo_fuente',
       position('fdi_dat_recepcion_costo_fuente' in
           pg_get_functiondef(
               to_regprocedure(
                   'public.fn_fdi_registrar_recepcion_costo_fuentes(bigint,bigint,bigint,bigint[],text,numeric)'
               )
           )
       ) > 0;
