-- SOLO NEWA. Prueba límite por tienda y aprobaciones. Termina SIEMPRE en error
-- para revertir todo: «PRUEBA APROBACIONES OK: n comprobaciones».
-- Requiere 05_aprobaciones.sql y datos reales de las tiendas 8 y 44.

BEGIN;

CREATE FUNCTION pg_temp.como(p_uuid uuid) RETURNS void LANGUAGE sql AS $$
  SELECT set_config('request.jwt.claims',
           json_build_object('sub', p_uuid, 'role', 'authenticated')::text, true),
         set_config('request.jwt.claim.sub', p_uuid::text, true);
$$;

CREATE FUNCTION pg_temp.falla(p_sql text, p_esperado text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE v_hint text; v_msg text; v_estado text;
BEGIN
  BEGIN
    EXECUTE p_sql;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_hint = PG_EXCEPTION_HINT, v_msg = MESSAGE_TEXT, v_estado = RETURNED_SQLSTATE;
    IF p_esperado IN (v_hint, v_estado) OR v_msg LIKE p_esperado THEN RETURN; END IF;
    RAISE EXCEPTION 'FALLO: se esperaba % y dio [%] % (%)', p_esperado, v_estado, v_msg, v_hint;
  END;
  RAISE EXCEPTION 'FALLO: debía fallar con %: %', p_esperado, p_sql;
END $$;

CREATE FUNCTION pg_temp.ok(p_cond boolean, p_nombre text) RETURNS integer LANGUAGE plpgsql AS $$
BEGIN
  IF p_cond IS NOT TRUE THEN RAISE EXCEPTION 'FALLO: %', p_nombre; END IF;
  RETURN 1;
END $$;

DO $$
DECLARE
  n integer := 0;
  u8 uuid := (SELECT uuid FROM app_dat_dueno WHERE id_tienda = 8 LIMIT 1);
  u9 uuid := (SELECT uuid FROM app_dat_dueno WHERE id_tienda = 9 LIMIT 1);
  u44 uuid := (SELECT uuid FROM app_dat_dueno WHERE id_tienda = 44 LIMIT 1);
  s_sal bigint := (SELECT id FROM app_nom_subcategoria_gasto
                   WHERE denominacion = 'Salarios' AND id_tienda IS NULL);
  b bigint;
  tasa numeric;
  saldo0 numeric;
  saldo1 numeric;
  g bigint;
  ap bigint;
  r jsonb;
  k uuid;
  fdi_saldo0 numeric;
  fdi_saldo1 numeric;
BEGIN
  IF (SELECT count(*) FROM app_dat_tienda) > 50 THEN RAISE EXCEPTION 'Esto no es newa'; END IF;
  IF EXISTS (SELECT 1 FROM app_cont_aprobacion_gastos WHERE id_gasto IS NOT NULL) THEN
    RAISE EXCEPTION 'Hay aprobaciones con gasto antes de la prueba; ejecutar en newa limpio';
  END IF;

  -- La tienda 8 tiene una cuenta USD; su dueño también es gerente.
  SELECT b.id, fn_tasa_cambio('USD', 'CUP', 8, now()), s.saldo_disponible
    INTO b, tasa, saldo0
  FROM dep_dat_banco b JOIN dep_dat_saldo s ON s.id_banco = b.id AND s.idtienda = b.idtienda
  WHERE b.idtienda = 8 AND b.activo ORDER BY s.saldo_disponible DESC LIMIT 1;
  IF b IS NULL OR tasa IS NULL OR tasa <= 0 THEN
    RAISE EXCEPTION 'La tienda 8 no tiene cuenta USD o tasa para la prueba';
  END IF;

  -- Un gerente distinto del dueño: u9 pasa a ser gerente de la tienda 8.
  INSERT INTO app_dat_gerente (uuid, id_tienda) VALUES (u9, 8);

  -- Límite: solo dueño/superadmin; el gerente no puede cambiarlo.
  PERFORM pg_temp.como(u8);
  r := fn_gasto_limite_guardar(8, round(tasa / 2, 2));
  n := n + pg_temp.ok((r->>'limite_gasto_cup')::numeric = round(tasa / 2, 2),
    'el dueño guarda el límite');
  PERFORM pg_temp.como(u9);
  PERFORM pg_temp.falla(format('select fn_gasto_limite_guardar(8, %s)', tasa),
    'GASTO_LIMITE_SIN_PERMISO');
  n := n + 1;
  n := n + pg_temp.ok((fn_gasto_limite_leer(8)->>'puede_editar')::boolean = false,
    'el gerente lee el límite pero no puede editarlo');

  -- Gasto manual que supera el límite: pendiente, sin descontar.
  k := gen_random_uuid();
  r := fn_gasto_registrar(8, k, s_sal, 1, 'USD', current_date,
    'Prueba aprobación manual', 'fondo_caja', b);
  g := (r->'gasto'->>'id')::bigint;
  n := n + pg_temp.ok((r->>'pendiente_aprobacion')::boolean,
    'el gasto manual sobre el límite queda pendiente');
  n := n + pg_temp.ok((SELECT estado = 'pendiente_aprobacion' AND id_deposito IS NULL
    FROM app_cont_gastos WHERE id = g), 'pendiente sin extracción');
  n := n + pg_temp.ok((SELECT saldo_disponible FROM dep_dat_saldo WHERE id_banco = b) = saldo0,
    'el gasto pendiente no descuenta saldo');
  SELECT id INTO ap FROM app_cont_aprobacion_gastos WHERE id_gasto = g AND estado = 1;
  n := n + pg_temp.ok(ap IS NOT NULL AND (SELECT monto FROM app_cont_aprobacion_gastos WHERE id = ap)
    = round(tasa, 2), 'crea la aprobación con el equivalente CUP');

  -- El gerente no puede aprobar ni su propio gasto ni el de otro.
  PERFORM pg_temp.como(u9);
  PERFORM pg_temp.falla(format('select fn_fin_resolver_aprobacion(%s, 2::smallint, ''ok'')', ap),
    'GASTO_APROBACION_SIN_PERMISO');
  n := n + 1;

  -- El dueño aprueba: comprueba saldo y descuenta una vez.
  PERFORM pg_temp.como(u8);
  n := n + pg_temp.ok(fn_fin_resolver_aprobacion(ap, 2::smallint, 'Aprobado en prueba'),
    'el dueño aprueba');
  SELECT saldo_disponible INTO saldo1 FROM dep_dat_saldo WHERE id_banco = b;
  n := n + pg_temp.ok(saldo1 = saldo0 - 1, 'aprobar descuenta el saldo');
  n := n + pg_temp.ok((SELECT estado = 'confirmado' AND id_deposito IS NOT NULL
    FROM app_cont_gastos WHERE id = g), 'el gasto queda confirmado con extracción');
  n := n + pg_temp.ok((SELECT estado = 2 AND resuelto_por = u8
    FROM app_cont_aprobacion_gastos WHERE id = ap), 'la aprobación queda resuelta');
  n := n + pg_temp.ok(EXISTS (SELECT 1 FROM app_cont_historial_gastos
    WHERE id_gasto_original = g AND accion = 'APROBACION'), 'el historial registra la aprobación');

  -- Reintento idempotente: no descuenta otra vez.
  n := n + pg_temp.ok(fn_fin_resolver_aprobacion(ap, 2::smallint, 'Aprobado en prueba')
    AND (SELECT saldo_disponible FROM dep_dat_saldo WHERE id_banco = b) = saldo1,
    'aprobar dos veces descuenta una');

  -- Aprobar sin saldo suficiente: falla y el gasto sigue pendiente.
  PERFORM pg_temp.como(u9);
  k := gen_random_uuid();
  r := fn_gasto_registrar(8, k, s_sal, 10000, 'USD', current_date,
    'Prueba aprobación sin saldo', 'fondo_caja', b);
  g := (r->'gasto'->>'id')::bigint;
  SELECT id INTO ap FROM app_cont_aprobacion_gastos WHERE id_gasto = g AND estado = 1;
  PERFORM pg_temp.como(u8);
  PERFORM pg_temp.falla(format('select fn_fin_resolver_aprobacion(%s, 2::smallint, ''ok'')', ap),
    'Saldo insuficiente%');
  n := n + pg_temp.ok((SELECT estado FROM app_cont_gastos WHERE id = g) = 'pendiente_aprobacion'
    AND (SELECT estado FROM app_cont_aprobacion_gastos WHERE id = ap) = 1
    AND (SELECT saldo_disponible FROM dep_dat_saldo WHERE id_banco = b) = saldo1,
    'sin saldo no confirma ni descuenta');
  n := n + pg_temp.ok(fn_fin_resolver_aprobacion(ap, 3::smallint, 'Prueba rechazo'),
    'el dueño rechaza el pendiente');
  n := n + pg_temp.ok((SELECT estado FROM app_cont_gastos WHERE id = g) = 'anulado'
    AND (SELECT estado FROM app_cont_aprobacion_gastos WHERE id = ap) = 3
    AND (SELECT saldo_disponible FROM dep_dat_saldo WHERE id_banco = b) = saldo1,
    'rechazar anula sin mover saldo');

  -- Bajo el límite: se confirma de inmediato y no crea aprobación.
  PERFORM pg_temp.como(u8);
  PERFORM fn_gasto_limite_guardar(8, round(tasa * 2, 2));
  PERFORM pg_temp.como(u9);
  k := gen_random_uuid();
  r := fn_gasto_registrar(8, k, s_sal, 1, 'USD', current_date,
    'Prueba bajo el límite', 'fondo_caja', b);
  g := (r->'gasto'->>'id')::bigint;
  n := n + pg_temp.ok((r->>'pendiente_aprobacion')::boolean = false
    AND (SELECT estado FROM app_cont_gastos WHERE id = g) = 'confirmado'
    AND (SELECT saldo_disponible FROM dep_dat_saldo WHERE id_banco = b) = saldo1 - 1
    AND NOT EXISTS (SELECT 1 FROM app_cont_aprobacion_gastos WHERE id_gasto = g),
    'bajo el límite confirma sin aprobación');
  saldo1 := saldo1 - 1;

  -- Sin límite configurado no hay aprobación (P3).
  PERFORM pg_temp.como(u8);
  PERFORM fn_gasto_limite_guardar(8, NULL);
  PERFORM pg_temp.como(u9);
  k := gen_random_uuid();
  r := fn_gasto_registrar(8, k, s_sal, 1, 'USD', current_date,
    'Prueba sin límite', 'fondo_caja', b);
  g := (r->'gasto'->>'id')::bigint;
  n := n + pg_temp.ok((r->>'pendiente_aprobacion')::boolean = false
    AND (SELECT estado FROM app_cont_gastos WHERE id = g) = 'confirmado'
    AND (SELECT saldo_disponible FROM dep_dat_saldo WHERE id_banco = b) = saldo1 - 1
    AND NOT EXISTS (SELECT 1 FROM app_cont_aprobacion_gastos WHERE id_gasto = g),
    'sin límite no pide aprobación');
  saldo1 := saldo1 - 1;

  -- Egreso del TPV sobre el límite: pendiente; al aprobar no mueve saldo.
  PERFORM pg_temp.como(u8);
  PERFORM fn_gasto_limite_guardar(8, 100);
  PERFORM pg_temp.como(u9);
  r := fn_gasto_clasificar_egresos(8, ARRAY[4], 'gasto', s_sal);
  g := (SELECT id FROM app_cont_gastos WHERE id_egreso = 4 AND estado <> 'anulado');
  SELECT id INTO ap FROM app_cont_aprobacion_gastos WHERE id_gasto = g AND estado = 1;
  n := n + pg_temp.ok((SELECT estado FROM app_cont_gastos WHERE id = g) = 'pendiente_aprobacion'
    AND ap IS NOT NULL, 'egreso TPV sobre el límite queda pendiente');
  PERFORM pg_temp.como(u8);
  n := n + pg_temp.ok(fn_fin_resolver_aprobacion(ap, 2::smallint, 'Aprobado TPV'),
    'aprobar egreso TPV');
  n := n + pg_temp.ok((SELECT estado FROM app_cont_gastos WHERE id = g) = 'confirmado',
    'egreso TPV confirmado');
  n := n + pg_temp.ok((SELECT saldo_disponible FROM dep_dat_saldo WHERE id_banco = b) = saldo1,
    'aprobar egreso TPV no mueve saldo');

  -- Rechazar un egreso TPV lo devuelve a la bandeja.
  PERFORM pg_temp.como(u9);
  PERFORM fn_gasto_clasificar_egresos(8, ARRAY[10], 'gasto', s_sal);
  g := (SELECT id FROM app_cont_gastos WHERE id_egreso = 10 AND estado <> 'anulado');
  SELECT id INTO ap FROM app_cont_aprobacion_gastos WHERE id_gasto = g AND estado = 1;
  PERFORM pg_temp.como(u8);
  n := n + pg_temp.ok(fn_fin_resolver_aprobacion(ap, 3::smallint, 'Rechazado TPV'),
    'rechazar egreso TPV');
  n := n + pg_temp.ok((SELECT estado FROM app_cont_gastos WHERE id = g) = 'anulado'
    AND EXISTS (SELECT 1 FROM _gasto_egresos(8, NULL, NULL) e
      WHERE e.id = 10 AND e.clasificacion IS NULL),
    'el egreso rechazado vuelve a la bandeja');

  -- Gasto directo del Fondo de Inversión sobre el límite: aprobar no mueve
  -- el saldo del Fondo (el movimiento ya existía).
  SELECT s.saldo INTO fdi_saldo0
  FROM fdi_dat_saldo s
  JOIN fdi_dat_movimiento m ON m.id_cuenta = s.id_cuenta
    AND m.id_medio_pago = s.id_medio_pago AND m.moneda = s.moneda
  WHERE m.id = 229 AND s.id_tienda = 44;
  PERFORM pg_temp.como(u44);
  PERFORM fn_gasto_limite_guardar(44, 10);
  PERFORM fn_gasto_clasificar_egresos(44, ARRAY[-229], 'gasto', s_sal);
  g := (SELECT id FROM app_cont_gastos WHERE id_movimiento_fdi = 229 AND estado <> 'anulado');
  SELECT id INTO ap FROM app_cont_aprobacion_gastos WHERE id_gasto = g AND estado = 1;
  n := n + pg_temp.ok((SELECT estado FROM app_cont_gastos WHERE id = g) = 'pendiente_aprobacion'
    AND ap IS NOT NULL, 'movimiento FDI sobre el límite queda pendiente');
  n := n + pg_temp.ok(fn_fin_resolver_aprobacion(ap, 2::smallint, 'Aprobado FDI'),
    'el dueño aprueba el movimiento FDI');
  SELECT s.saldo INTO fdi_saldo1
  FROM fdi_dat_saldo s
  JOIN fdi_dat_movimiento m ON m.id_cuenta = s.id_cuenta
    AND m.id_medio_pago = s.id_medio_pago AND m.moneda = s.moneda
  WHERE m.id = 229 AND s.id_tienda = 44;
  n := n + pg_temp.ok(fdi_saldo1 = fdi_saldo0
    AND (SELECT estado FROM app_cont_gastos WHERE id = g) = 'confirmado',
    'aprobar FDI no vuelve a descontar el Fondo');

  -- Escritura directa en las tablas nuevas: un cliente autenticado no puede.
  PERFORM pg_temp.como(u8);
  PERFORM set_config('role', 'authenticated', true);
  PERFORM pg_temp.falla(
    'insert into app_cont_aprobacion_gastos (id_tienda, monto, estado) values (8, 1, 1)',
    '42501');
  PERFORM pg_temp.falla(
    'insert into app_cont_config_financiera (id_tienda, limite_gasto_cup) values (8, 50)',
    '42501');
  n := n + 2;

  RAISE EXCEPTION 'PRUEBA APROBACIONES OK: % comprobaciones, todo revertido', n;
END $$;

ROLLBACK;
