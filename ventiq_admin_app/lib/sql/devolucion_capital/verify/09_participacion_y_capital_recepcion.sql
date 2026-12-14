-- verify/09_participacion_y_capital_recepcion.sql — solo lectura
SELECT 'id_recepcion_costo_fuente' AS check,
       EXISTS (
           SELECT 1 FROM information_schema.columns
            WHERE table_schema = 'public'
              AND table_name = 'fdi_dat_inversor_devolucion'
              AND column_name = 'id_recepcion_costo_fuente'
       ) AS ok
UNION ALL
SELECT 'fuente_check',
       EXISTS (
           SELECT 1 FROM pg_constraint
            WHERE conname = 'fdi_dat_inversor_devolucion_fuente_check'
              AND conrelid = 'public.fdi_dat_inversor_devolucion'::regclass
       )
UNION ALL
SELECT 'participacion_recepcion',
       position('equivalente_recepcion' in
           pg_get_functiondef('public.fn_fdi_participacion_producto(bigint,bigint)'::regprocedure)
       ) > 0
UNION ALL
SELECT 'capital_a_devolver_recepcion',
       position('costo_recepcion' in
           pg_get_functiondef(
               'public.fn_fdi_capital_a_devolver(bigint,bigint,text,numeric,bigint)'::regprocedure
           )
       ) > 0
UNION ALL
SELECT 'vista_devolucion_fuente',
       EXISTS (
           SELECT 1 FROM information_schema.columns
            WHERE table_schema = 'public'
              AND table_name = 'fdi_v_devolucion_capital'
              AND column_name = 'id_recepcion_costo_fuente'
       );
