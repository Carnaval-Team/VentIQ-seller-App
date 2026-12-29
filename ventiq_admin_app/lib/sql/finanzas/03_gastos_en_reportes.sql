-- Finanzas · Gastos (3/3): los reportes ignoran los anulados y suman en CUP.
-- Requiere 01 y 02. Parchea el cuerpo vigente de cada base (main y newa difieren).

BEGIN;

CREATE OR REPLACE VIEW public.app_v_gasto_confirmado WITH (security_invoker = true) AS
SELECT id, id_tienda, fecha, created_at, id_subcategoria_gasto, id_centro_costo, id_tipo_costo,
       monto_cup AS monto, moneda, monto AS monto_nativo,
       naturaleza, funcion, relacion_operacion, comportamiento, origen_dinero
FROM public.app_cont_gastos
WHERE estado = 'confirmado';

REVOKE ALL ON public.app_v_gasto_confirmado FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.app_v_gasto_confirmado TO authenticated, service_role;

DO $$
DECLARE r record; v_parcheadas integer := 0;
BEGIN
  FOR r IN SELECT oid, proname, prosrc FROM pg_proc
           WHERE pronamespace = 'public'::regnamespace
             AND proname IN ('fn_fin_resumen', 'fn_fin_tendencias', 'fn_fin_presupuesto_vs_real',
                             'fn_fin_flujo_caja', 'obtener_analisis_tienda')
  LOOP
    IF r.prosrc ~ '\mapp_cont_gastos\M' THEN
      EXECUTE regexp_replace(pg_get_functiondef(r.oid), '\mapp_cont_gastos\M', 'app_v_gasto_confirmado', 'g');
    ELSIF r.prosrc !~ '\mapp_v_gasto_confirmado\M' THEN
      RAISE EXCEPTION '% ya no lee gastos: revisar antes de continuar', r.proname;
    END IF;
    v_parcheadas := v_parcheadas + 1;
  END LOOP;
  IF v_parcheadas <> 5 THEN
    RAISE EXCEPTION 'Se esperaban 5 funciones de reportes y hay %', v_parcheadas;
  END IF;
END $$;

COMMIT;
