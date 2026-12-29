-- SOLO NEWA. Prueba los gastos con usuarios, saldos y egresos reales de newa
-- (tiendas 8, 9 y 44). Termina SIEMPRE en error para revertirlo todo:
--   «PRUEBAS OK: n»  -> todas pasaron, no queda ningún dato.
--   otro mensaje     -> la prueba que falló.

BEGIN;

CREATE FUNCTION pg_temp.como(p_uuid uuid) RETURNS void LANGUAGE sql AS $$
  SELECT set_config('request.jwt.claims', json_build_object('sub', p_uuid, 'role', 'authenticated')::text, true),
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
  s_sal bigint := (SELECT id FROM app_nom_subcategoria_gasto WHERE denominacion = 'Salarios' AND id_tienda IS NULL);
  s_ven bigint := (SELECT id FROM app_nom_subcategoria_gasto WHERE denominacion = 'Salarios de Ventas' AND id_tienda IS NULL);
  s_dep bigint := (SELECT id FROM app_nom_subcategoria_gasto WHERE denominacion = 'Depreciación de Equipos' AND id_tienda IS NULL);
  b bigint; mon text; saldo0 numeric; saldo1 numeric; f_cta bigint; f_mp smallint; fs0 numeric;
  k uuid := gen_random_uuid(); k2 uuid := gen_random_uuid(); k3 uuid := gen_random_uuid();
  r jsonb; r2 jsonb; g bigint; e_cup bigint; e_usd bigint; e_fondo bigint; e_monto numeric; hoy date := current_date;
  gastos0 numeric; c0 integer;
BEGIN
  IF (SELECT count(*) FROM app_dat_tienda) > 50 THEN RAISE EXCEPTION 'Esto no es newa'; END IF;
  SELECT x.id, upper(m.codigo), s.saldo_disponible INTO b, mon, saldo0
  FROM dep_dat_banco x JOIN dep_nom_moneda m ON m.id = x.id_moneda JOIN dep_dat_saldo s ON s.id_banco = x.id
  WHERE x.idtienda = 8 AND x.activo ORDER BY s.saldo_disponible DESC LIMIT 1;
  SELECT id_cuenta, id_medio_pago, saldo INTO f_cta, f_mp, fs0 FROM fdi_dat_saldo
  WHERE id_tienda = 44 AND moneda = 'CUP' ORDER BY saldo DESC LIMIT 1;

  -- Fondo de Caja: descuenta una vez, congela tasa y rellena las dimensiones
  PERFORM pg_temp.como(u8);
  r := fn_gasto_registrar(8, k, s_sal, 25, mon, hoy, 'Prueba salario', 'fondo_caja', b);
  g := (r->'gasto'->>'id')::bigint;
  SELECT saldo_disponible INTO saldo1 FROM dep_dat_saldo WHERE id_banco = b;
  n := n + pg_temp.ok(saldo1 = saldo0 - 25, 'el gasto descuenta la cuenta');
  n := n + pg_temp.ok((SELECT monto_cup = round(25 * tasa_cup, 2) AND id_deposito IS NOT NULL AND naturaleza = 'personal'
    AND funcion = 'administracion' AND comportamiento = 'fijo' FROM app_cont_gastos WHERE id = g), 'tasa, extracción y dimensiones');
  r2 := fn_gasto_registrar(8, k, s_sal, 25, mon, hoy, 'Prueba salario', 'fondo_caja', b);
  n := n + pg_temp.ok((r2->>'duplicado')::boolean AND (r2->'gasto'->>'id')::bigint = g
    AND (SELECT saldo_disponible FROM dep_dat_saldo WHERE id_banco = b) = saldo1, 'reintentar no duplica');
  PERFORM pg_temp.falla(format('select fn_gasto_registrar(8,%L,%s,26,%L,current_date,''x'',''fondo_caja'',%s)', k, s_sal, mon, b), 'GASTO_SOLICITUD_DISTINTA');
  PERFORM pg_temp.falla(format('select fn_gasto_registrar(8,%L,%s,99999999,%L,current_date,''x'',''fondo_caja'',%s)', gen_random_uuid(), s_sal, mon, b), 'Saldo insuficiente%');
  n := n + pg_temp.ok((SELECT count(*) FROM app_cont_gastos WHERE monto = 99999999) = 0, 'sin saldo no queda gasto');
  PERFORM pg_temp.falla(format('select fn_gasto_registrar(8,%L,%s,1,%L,current_date,''x'',''fondo_caja'',%s)', gen_random_uuid(), s_sal, CASE mon WHEN 'CUP' THEN 'USD' ELSE 'CUP' END, b), 'GASTO_MONEDA_CUENTA');
  PERFORM pg_temp.falla(format('select fn_gasto_registrar(8,%L,%s,1,%L,current_date+1,''x'',''fondo_caja'',%s)', gen_random_uuid(), s_sal, mon, b), 'GASTO_FECHA_INVALIDA');
  PERFORM pg_temp.falla(format('select fn_gasto_registrar(8,%L,%s,1.005,%L,current_date,''x'',''fondo_caja'',%s)', gen_random_uuid(), s_sal, mon, b), 'GASTO_MONTO_INVALIDO');
  PERFORM pg_temp.falla(format('select fn_gasto_registrar(8,%L,%s,1,%L,current_date,''x'',''sin_salida'')', gen_random_uuid(), s_sal, mon), 'GASTO_ORIGEN_INCOMPATIBLE');
  n := n + 6;

  -- Sin salida de dinero
  PERFORM pg_temp.falla(format('select fn_gasto_registrar(8,%L,%s,1,%L,current_date,''x'',''fondo_caja'',%s)', gen_random_uuid(), s_dep, mon, b), 'GASTO_ORIGEN_INCOMPATIBLE');
  PERFORM fn_gasto_registrar(8, k2, s_dep, 100, 'CUP', hoy, 'Prueba depreciación', 'sin_salida');
  n := n + 1 + pg_temp.ok((SELECT saldo_disponible FROM dep_dat_saldo WHERE id_banco = b) = saldo1, 'la depreciación no toca saldos');

  -- Moneda sin tasa
  INSERT INTO monedas (codigo, nombre, activo) VALUES ('ZZZ', 'Prueba', true);
  PERFORM pg_temp.falla(format('select fn_gasto_registrar(8,%L,%s,1,''ZZZ'',current_date,''x'',''sin_salida'')', gen_random_uuid(), s_dep), 'GASTO_SIN_TASA');
  n := n + 1;

  -- Editar
  PERFORM pg_temp.falla(format('select fn_gasto_editar(%s,''{"monto":1}'')', g), 'GASTO_CAMPO_NO_EDITABLE');
  r := fn_gasto_editar(g, jsonb_build_object('id_subcategoria_gasto', s_ven, 'comportamiento', 'variable', 'beneficiario', 'Ana'));
  n := n + 1 + pg_temp.ok(r->'gasto'->>'funcion' = 'venta' AND r->'gasto'->>'comportamiento' = 'variable'
    AND (r->'gasto'->>'monto')::numeric = 25, 'editar cambia dimensiones y no el importe');
  n := n + pg_temp.ok(NOT (fn_gasto_editar(g, '{"beneficiario":"Ana"}')->>'cambiado')::boolean, 'editar sin cambios no deja historial');

  -- Listado y totales
  r := fn_gasto_listar(8, hoy, hoy);
  n := n + pg_temp.ok((r->>'total')::int = 2 AND (SELECT bool_and(t = (r->>'total_cup')::numeric) FROM (
    SELECT sum((f->>'monto_cup')::numeric) t FROM jsonb_each(r->'por_dimension') d, jsonb_array_elements(d.value) f GROUP BY d.key) q),
    'cada dimensión suma el total');
  n := n + pg_temp.ok((fn_gasto_listar(8, p_busqueda := 'ana')->>'total')::int = 1
    AND (fn_gasto_listar(8, p_busqueda := '%')->>'total')::int = 0, 'la búsqueda trata % como texto');
  gastos0 := (fn_fin_resumen(8, hoy, hoy)->>'gastos')::numeric;
  n := n + pg_temp.ok(gastos0 = (r->>'total_cup')::numeric, 'el resumen financiero suma en CUP');

  -- Anular: devuelve el dinero, conserva la fila y el historial
  PERFORM pg_temp.falla(format('select fn_gasto_anular(%s,'' '')', g), 'GASTO_SIN_MOTIVO');
  r := fn_gasto_anular(g, 'Se registró por error');
  n := n + 1 + pg_temp.ok((SELECT saldo_disponible FROM dep_dat_saldo WHERE id_banco = b) = saldo0, 'anular devuelve el saldo');
  n := n + pg_temp.ok((fn_gasto_anular(g, 'otra vez')->>'ya_anulado')::boolean
    AND (SELECT saldo_disponible FROM dep_dat_saldo WHERE id_banco = b) = saldo0, 'anular dos veces devuelve una');
  n := n + pg_temp.ok((SELECT jsonb_agg(h->>'accion') FROM jsonb_array_elements(fn_gasto_historial(g)) h)
    = '["CREACION","EDICION","ANULACION"]'::jsonb, 'historial completo');
  n := n + pg_temp.ok((fn_gasto_listar(8, p_estado := 'anulado')->>'total')::int = 1
    AND (fn_fin_resumen(8, hoy, hoy)->>'gastos')::numeric = 100, 'anulado consultable y fuera de los reportes');
  PERFORM pg_temp.falla(format('select fn_gasto_editar(%s,''{"descripcion":"x"}'')', g), 'GASTO_ANULADO');
  n := n + 1;

  -- Egresos del TPV
  c0 := (fn_gasto_pendientes(8)->>'total')::int;
  SELECT e.id, e.monto INTO e_cup, e_monto FROM _gasto_egresos(8, NULL, NULL) e WHERE NOT e.a_fondo_caja AND e.moneda = 'CUP' LIMIT 1;
  SELECT e.id INTO e_usd FROM _gasto_egresos(8, NULL, NULL) e WHERE NOT e.a_fondo_caja AND e.moneda = 'USD' LIMIT 1;
  SELECT e.id INTO e_fondo FROM _gasto_egresos(8, NULL, NULL) e WHERE e.a_fondo_caja LIMIT 1;
  n := n + pg_temp.ok((fn_count_pending_operations_optimized(8)->>'total_count')::int = c0
    AND c0 = (SELECT count(*) FROM _gasto_egresos(8, NULL, NULL) e WHERE NOT e.a_fondo_caja), 'contador = bandeja');
  r := fn_gasto_clasificar_egresos(8, ARRAY[e_cup, e_usd, e_cup], 'gasto', s_sal);
  n := n + pg_temp.ok((r->>'cambiados')::int = 2 AND (fn_gasto_pendientes(8)->>'total')::int = c0 - 2
    AND (SELECT saldo_disponible FROM dep_dat_saldo WHERE id_banco = b) = saldo0, 'clasificar en lote no mueve saldo');
  n := n + pg_temp.ok((SELECT moneda = 'USD' AND tasa_cup > 1 AND monto_cup = round(monto * tasa_cup, 2)
    FROM app_cont_gastos WHERE id_egreso = e_usd), 'un egreso en USD se convierte');
  n := n + pg_temp.ok((fn_gasto_clasificar_egresos(8, ARRAY[e_cup], 'gasto', s_sal)->>'cambiados')::int = 0
    AND (SELECT count(*) FROM app_cont_gastos WHERE id_egreso = e_cup) = 1, 'repetir no duplica');
  PERFORM pg_temp.falla(format('select fn_gasto_clasificar_egresos(8,array[%s]::bigint[],''gasto'',%s)', e_cup, s_ven), 'GASTO_YA_REGISTRADO');
  PERFORM pg_temp.falla(format('select fn_gasto_clasificar_egresos(8,array[%s]::bigint[],''gasto'',%s)', e_fondo, s_sal), 'GASTO_EGRESO_EN_FONDO');
  PERFORM pg_temp.falla(format('select fn_gasto_clasificar_egresos(8,array[%s]::bigint[],''otro'')', e_cup), 'GASTO_SIN_NOTA');
  PERFORM fn_gasto_anular((SELECT id FROM app_cont_gastos WHERE id_egreso = e_cup), 'No era salario');
  n := n + 3 + pg_temp.ok((fn_gasto_pendientes(8)->>'total')::int = c0 - 1, 'anular devuelve el egreso a la bandeja');
  PERFORM fn_gasto_clasificar_egresos(8, ARRAY[e_cup], 'gasto', s_ven);
  PERFORM fn_gasto_clasificar_egresos(8, ARRAY[e_cup], 'traslado', NULL, 'Era para depositar');
  n := n + pg_temp.ok((SELECT count(*) FILTER (WHERE estado = 'anulado') = 2 AND count(*) = 2 FROM app_cont_gastos WHERE id_egreso = e_cup)
    AND (fn_gasto_pendientes(8, p_clasificacion := 'traslado')->>'total')::int >= 1, 'reclasificar anula el gasto y conserva los dos');
  PERFORM fn_gasto_clasificar_egresos(8, ARRAY[e_cup], 'pendiente');
  n := n + pg_temp.ok((fn_gasto_pendientes(8)->>'total')::int = c0 - 1, 'volver a pendiente');

  -- Sugerencias con motivos reales de main
  n := n + pg_temp.ok((SELECT bool_and((_gasto_sugerir(v.m)).clasificacion IS NOT DISTINCT FROM v.c) FROM (VALUES
    ('usd 100 x 400', 'divisa'), ('compra 20 usd x 400', 'divisa'), ('para depositar', 'traslado'), ('salario custodio', 'gasto'),
    ('venta de panel solar cobrado en usd (300)', 'ajuste_cobro'), ('pago trabajador', 'gasto'), ('paquetería', 'gasto'),
    ('henry 2 cristal', NULL)) v(m, c)), 'sugerencias');

  -- Fondo de Inversión: el plan de la tienda decide si se ofrece
  PERFORM pg_temp.como(u44);
  n := n + pg_temp.ok(NOT EXISTS (
    SELECT 1 FROM jsonb_array_elements(fn_gasto_cuentas(44)) c
    WHERE c->>'origen' = 'fondo_inversion'), 'sin plan Avanzado no ofrece cuentas del Fondo');
  PERFORM pg_temp.falla(format('select fn_gasto_registrar(44,%L,%s,10,''CUP'',current_date,''x'',''fondo_inversion'',%s,%s::smallint)', gen_random_uuid(), s_sal, f_cta, f_mp), 'GASTO_PLAN_SIN_FONDO');
  n := n + 1;
  UPDATE app_suscripciones SET id_plan = (
    SELECT id FROM app_suscripciones_plan WHERE lower(denominacion) LIKE '%avanzado%' LIMIT 1)
  WHERE id_tienda = 44 AND estado = 1;
  n := n + pg_temp.ok(EXISTS (
    SELECT 1 FROM app_suscripciones s JOIN app_suscripciones_plan p ON p.id = s.id_plan
    WHERE s.id_tienda = 44 AND s.estado = 1 AND lower(p.denominacion) LIKE '%avanzado%'),
    'la tienda 44 queda en plan Avanzado');
  n := n + pg_temp.ok(EXISTS (
    SELECT 1 FROM jsonb_array_elements(fn_gasto_cuentas(44)) c
    WHERE c->>'origen' = 'fondo_inversion'), 'con plan Avanzado ofrece cuentas del Fondo');
  IF (SELECT id_inversor FROM fdi_dat_cuenta WHERE id = f_cta) IS NOT NULL THEN
    PERFORM pg_temp.falla(format('select fn_gasto_registrar(44,%L,%s,10,''CUP'',current_date,''x'',''fondo_inversion'',%s,%s::smallint)', gen_random_uuid(), s_sal, f_cta, f_mp), 'GASTO_CONFIRMAR_INVERSOR');
    n := n + 1;
  END IF;
  r := fn_gasto_registrar(44, k3, s_sal, 10, 'CUP', hoy, 'Prueba fondo', 'fondo_inversion', f_cta, f_mp, p_confirma_cuenta_inversor := true);
  g := (r->'gasto'->>'id')::bigint;
  n := n + pg_temp.ok((SELECT saldo FROM fdi_dat_saldo WHERE id_cuenta = f_cta AND id_medio_pago = f_mp AND moneda = 'CUP') = fs0 - 10, 'descuenta el Fondo de Inversión');
  PERFORM fn_gasto_anular(g, 'Prueba de anulación');
  n := n + pg_temp.ok((SELECT saldo FROM fdi_dat_saldo WHERE id_cuenta = f_cta AND id_medio_pago = f_mp AND moneda = 'CUP') = fs0
    AND (SELECT id_movimiento_devolucion IS NOT NULL FROM app_cont_gastos WHERE id = g), 'anular devuelve al Fondo de Inversión');
  n := n + pg_temp.ok(jsonb_array_length(fn_gasto_cuentas(44)) >= 1, 'lista las cuentas');

  -- Otra tienda y auditor
  PERFORM pg_temp.falla(format('select fn_gasto_registrar(8,%L,%s,1,%L,current_date,''x'',''fondo_caja'',%s)', gen_random_uuid(), s_sal, mon, b), 'GASTO_SIN_PERMISO');
  PERFORM pg_temp.falla('select fn_gasto_listar(8)', 'GASTO_SIN_PERMISO');
  PERFORM pg_temp.falla(format('select fn_gasto_clasificar_egresos(44,array[%s]::bigint[],''traslado'')', e_cup), 'GASTO_EGRESO_INVALIDO');
  INSERT INTO auditor (uuid, id_tienda) VALUES (u9, 8);
  PERFORM pg_temp.como(u9);
  n := n + 3 + pg_temp.ok((fn_gasto_listar(8, p_estado := 'todos')->>'total')::int > 0, 'el auditor lee');
  PERFORM pg_temp.falla(format('select fn_gasto_clasificar_egresos(8,array[%s]::bigint[],''traslado'')', e_cup), 'GASTO_SIN_PERMISO');
  n := n + 1;

  -- RLS como cliente
  PERFORM pg_temp.como(u44);
  PERFORM set_config('role', 'authenticated', true);
  n := n + pg_temp.ok((SELECT count(*) FROM app_cont_gastos WHERE id_tienda = 8) = 0
    AND (SELECT count(*) FROM app_cont_gastos WHERE id_tienda = 44) = 1, 'RLS aísla los gastos por tienda');
  PERFORM pg_temp.falla('delete from app_cont_gastos', '42501');
  PERFORM pg_temp.falla('update app_cont_gastos set monto = 1', '42501');
  PERFORM pg_temp.falla('select _gasto_anular(1, ''x'')', '42501');
  PERFORM pg_temp.falla('insert into app_nom_subcategoria_gasto (denominacion) values (''global'')', '42501');
  INSERT INTO app_nom_subcategoria_gasto (denominacion, id_tienda) VALUES ('Propia', 44);
  PERFORM pg_temp.falla('insert into app_nom_subcategoria_gasto (denominacion, id_tienda) values (''ajena'', 8)', '42501');
  n := n + 6;
  UPDATE app_nom_subcategoria_gasto SET naturaleza = 'otros' WHERE id = s_sal;
  n := n + pg_temp.ok((SELECT naturaleza FROM app_nom_subcategoria_gasto WHERE id = s_sal) = 'personal', 'el dueño no cambia el catálogo común');
  PERFORM set_config('role', 'anon', true);
  PERFORM pg_temp.falla('select count(*) from app_cont_gastos', '42501');
  n := n + 1;

  RAISE EXCEPTION 'PRUEBAS OK: %', n;
END $$;

ROLLBACK;
