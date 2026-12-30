-- SOLO NEWA. Prueba el flujo de un gasto directo del Fondo de Inversión en la
-- bandeja de Salidas de caja. Termina SIEMPRE en error para revertir todo:
--   «PRUEBA FDI BANDEJA OK: n» -> todas pasaron, no queda ningún dato.
-- Requiere 04_salidas_fdi.sql, 05_aprobaciones.sql y una tienda con cuenta FDI (newa: 44).

BEGIN;
DO $$
DECLARE
  v_u44 uuid;
  v_sub bigint;
  v_cta bigint;
  v_mp smallint;
  v_saldo0 numeric;
  v_saldo1 numeric;
  v_mov bigint;
  v_g1 bigint;
  v_g2 bigint;
  v_key uuid := gen_random_uuid();
  v_json jsonb;
  v_n int := 0;
BEGIN
  IF (SELECT count(*) FROM app_dat_tienda) > 50 THEN
    RAISE EXCEPTION 'Esto no es newa';
  END IF;
  SELECT uuid INTO v_u44 FROM app_dat_dueno WHERE id_tienda = 44 LIMIT 1;
  SELECT id INTO v_sub FROM app_nom_subcategoria_gasto
  WHERE denominacion = 'Salarios' AND id_tienda IS NULL;
  SELECT id_cuenta, id_medio_pago INTO v_cta, v_mp
  FROM fdi_dat_saldo WHERE id_tienda = 44 AND moneda = 'CUP'
  ORDER BY saldo DESC LIMIT 1;
  IF v_cta IS NULL THEN
    RAISE EXCEPTION 'La tienda 44 no tiene cuenta FDI en CUP para la prueba';
  END IF;
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', v_u44, 'role', 'authenticated')::text, true);
  PERFORM set_config('request.jwt.claim.sub', v_u44::text, true);

  v_mov := _fdi_aplicar_movimiento(
    44, v_cta, v_mp, 'CUP', -10, 'gasto',
    p_observacion := 'Prueba FDI finanzas',
    p_idempotency_key := v_key);
  SELECT saldo INTO v_saldo0 FROM fdi_dat_saldo
  WHERE id_cuenta = v_cta AND id_medio_pago = v_mp AND moneda = 'CUP';

  IF NOT EXISTS (
    SELECT 1 FROM _gasto_egresos(44, NULL, NULL) e
    WHERE e.id = -v_mov AND e.tpv = 'Fondo de Inversión' AND e.monto = 10
      AND e.moneda = 'CUP' AND e.clasificacion IS NULL) THEN
    RAISE EXCEPTION 'FALLO: el movimiento del Fondo no aparece pendiente en la bandeja';
  END IF;
  v_n := v_n + 1;

  v_json := fn_gasto_pendientes(44);
  IF NOT EXISTS (
    SELECT 1 FROM jsonb_array_elements(v_json->'items') i
    WHERE (i->>'id')::bigint = -v_mov) THEN
    RAISE EXCEPTION 'FALLO: fn_gasto_pendientes no incluye el movimiento del Fondo';
  END IF;
  v_n := v_n + 1;

  v_json := fn_count_pending_operations_optimized(44);
  IF (v_json->>'total_count')::int <> (
    SELECT count(*) FROM _gasto_egresos(44, NULL, NULL) e WHERE e.clasificacion IS NULL) THEN
    RAISE EXCEPTION 'FALLO: el contador no coincide con la bandeja';
  END IF;
  v_n := v_n + 1;

  v_json := fn_gasto_clasificar_egresos(44, ARRAY[-v_mov], 'gasto', v_sub);
  IF (v_json->>'cambiados')::int <> 1 THEN
    RAISE EXCEPTION 'FALLO: no se clasificó el movimiento del Fondo';
  END IF;
  SELECT id INTO v_g1 FROM app_cont_gastos
  WHERE id_movimiento_fdi = v_mov AND estado <> 'anulado';
  IF v_g1 IS NULL OR NOT EXISTS (
    SELECT 1 FROM app_cont_gastos g
    WHERE g.id = v_g1 AND g.origen_dinero = 'fondo_inversion'
      AND g.id_cuenta_fdi = v_cta AND g.id_medio_pago = v_mp
      AND g.monto = 10 AND g.moneda = 'CUP') THEN
    RAISE EXCEPTION 'FALLO: el gasto del Fondo no quedó enlazado correctamente';
  END IF;
  SELECT saldo INTO v_saldo1 FROM fdi_dat_saldo
  WHERE id_cuenta = v_cta AND id_medio_pago = v_mp AND moneda = 'CUP';
  IF v_saldo1 <> v_saldo0 THEN
    RAISE EXCEPTION 'FALLO: clasificar el movimiento del Fondo movió saldo (% -> %)',
      v_saldo0, v_saldo1;
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM _gasto_egresos(44, NULL, NULL) e
    WHERE e.id = -v_mov AND e.clasificacion = 'gasto' AND e.id_gasto = v_g1) THEN
    RAISE EXCEPTION 'FALLO: la bandeja no refleja el gasto del Fondo';
  END IF;
  v_n := v_n + 2;

  PERFORM fn_gasto_clasificar_egresos(44, ARRAY[-v_mov], 'traslado', NULL, 'Prueba traslado');
  IF (SELECT estado FROM app_cont_gastos WHERE id = v_g1) <> 'anulado'
     OR (SELECT id_movimiento_devolucion FROM app_cont_gastos WHERE id = v_g1) IS NOT NULL THEN
    RAISE EXCEPTION 'FALLO: reclasificar no anuló el gasto sin devolución';
  END IF;
  SELECT saldo INTO v_saldo1 FROM fdi_dat_saldo
  WHERE id_cuenta = v_cta AND id_medio_pago = v_mp AND moneda = 'CUP';
  IF v_saldo1 <> v_saldo0 THEN
    RAISE EXCEPTION 'FALLO: reclasificar devolvió dinero';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM _gasto_egresos(44, NULL, NULL) e
    WHERE e.id = -v_mov AND e.clasificacion = 'traslado' AND e.id_gasto IS NULL) THEN
    RAISE EXCEPTION 'FALLO: la bandeja no refleja el traslado del Fondo';
  END IF;
  v_n := v_n + 2;

  PERFORM fn_gasto_clasificar_egresos(44, ARRAY[-v_mov], 'gasto', v_sub);
  SELECT id INTO v_g2 FROM app_cont_gastos
  WHERE id_movimiento_fdi = v_mov AND estado <> 'anulado';
  IF v_g2 IS NULL OR v_g2 = v_g1 THEN
    RAISE EXCEPTION 'FALLO: no se pudo volver a clasificar como gasto';
  END IF;
  SELECT saldo INTO v_saldo1 FROM fdi_dat_saldo
  WHERE id_cuenta = v_cta AND id_medio_pago = v_mp AND moneda = 'CUP';
  IF v_saldo1 <> v_saldo0 THEN
    RAISE EXCEPTION 'FALLO: volver a clasificar movió saldo';
  END IF;
  v_n := v_n + 2;

  PERFORM fn_gasto_anular(v_g2, 'Prueba devolución');
  SELECT saldo INTO v_saldo1 FROM fdi_dat_saldo
  WHERE id_cuenta = v_cta AND id_medio_pago = v_mp AND moneda = 'CUP';
  IF v_saldo1 <> v_saldo0 THEN
    RAISE EXCEPTION 'FALLO: anular un gasto creado del movimiento FDI devolvió dinero (% -> %)',
      v_saldo0, v_saldo1;
  END IF;
  IF (SELECT estado FROM app_cont_gastos WHERE id = v_g2) <> 'anulado'
     OR (SELECT id_movimiento_devolucion FROM app_cont_gastos WHERE id = v_g2) IS NOT NULL THEN
    RAISE EXCEPTION 'FALLO: anular no dejó el gasto anulado sin devolución';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM _gasto_egresos(44, NULL, NULL) e
    WHERE e.id = -v_mov AND e.clasificacion IS NULL AND e.id_gasto IS NULL) THEN
    RAISE EXCEPTION 'FALLO: el movimiento no volvió a la bandeja tras anular el gasto';
  END IF;
  v_n := v_n + 3;

  RAISE EXCEPTION 'PRUEBA FDI BANDEJA OK: % comprobaciones, todo revertido', v_n;
END $$;
ROLLBACK;
