-- SOLO NEWA. Verifica que el Fondo de Inversión solo se ofrezca y acepte con
-- plan Avanzado activo. Termina SIEMPRE en error para revertir todo:
--   «PRUEBA PLAN OK: 3 comprobaciones, todo revertido»
-- Requiere 02_gastos_funciones.sql y una tienda con cuenta FDI (newa: 44).

BEGIN;
DO $$
DECLARE
  v_u44 uuid;
  v_sal bigint;
  v_cta bigint;
  v_mp smallint;
  v_fondo boolean;
BEGIN
  IF (SELECT count(*) FROM app_dat_tienda) > 50 THEN
    RAISE EXCEPTION 'Esto no es newa';
  END IF;
  SELECT uuid INTO v_u44 FROM app_dat_dueno WHERE id_tienda = 44 LIMIT 1;
  SELECT id INTO v_sal FROM app_nom_subcategoria_gasto
  WHERE denominacion = 'Salarios' AND id_tienda IS NULL;
  SELECT s.id_cuenta, s.id_medio_pago INTO v_cta, v_mp
  FROM fdi_dat_saldo s
  WHERE s.id_tienda = 44 AND s.moneda = 'CUP'
  ORDER BY s.saldo DESC LIMIT 1;
  IF v_cta IS NULL THEN
    RAISE EXCEPTION 'La tienda 44 no tiene cuenta FDI en CUP para la prueba';
  END IF;
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', v_u44, 'role', 'authenticated')::text, true);
  PERFORM set_config('request.jwt.claim.sub', v_u44::text, true);

  SELECT EXISTS (
    SELECT 1 FROM jsonb_array_elements(fn_gasto_cuentas(44)) c
    WHERE c->>'origen' = 'fondo_inversion') INTO v_fondo;
  IF v_fondo THEN
    RAISE EXCEPTION 'FALLO: ofrece cuentas del Fondo sin plan Avanzado';
  END IF;

  BEGIN
    PERFORM fn_gasto_registrar(
      44, gen_random_uuid(), v_sal, 10, 'CUP', current_date,
      'Prueba plan', 'fondo_inversion', v_cta, v_mp);
    RAISE EXCEPTION 'FALLO: registró un gasto del Fondo sin plan Avanzado';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM NOT LIKE '%plan Avanzado%' THEN RAISE; END IF;
  END;

  UPDATE app_suscripciones SET id_plan = (
    SELECT id FROM app_suscripciones_plan
    WHERE lower(denominacion) LIKE '%avanzado%' LIMIT 1)
  WHERE id_tienda = 44 AND estado = 1;

  SELECT EXISTS (
    SELECT 1 FROM jsonb_array_elements(fn_gasto_cuentas(44)) c
    WHERE c->>'origen' = 'fondo_inversion') INTO v_fondo;
  IF NOT v_fondo THEN
    RAISE EXCEPTION 'FALLO: no ofrece cuentas del Fondo con plan Avanzado';
  END IF;

  RAISE EXCEPTION 'PRUEBA PLAN OK: 3 comprobaciones, todo revertido';
END $$;
ROLLBACK;
