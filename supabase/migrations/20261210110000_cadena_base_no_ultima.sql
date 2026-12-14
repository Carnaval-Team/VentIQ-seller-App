-- ============================================================================
-- 20261210110000 · La base no tiene que ser el último nivel de la cadena
-- ============================================================================
--
-- PROBLEMA (tienda 200, 2026-12-10)
--   Al cobrar «Plato de spaguetti» la venta falla con INVALID_PRESENTATION_CHAIN
--   «factores positivos, estrictamente decrecientes, unicos, con la base
--   (factor_rel = 1) en el ultimo nivel».
--
--   El motor de la venta v2 exigía que la cadena TERMINE en la base, es decir:
--   la base tiene que ser la unidad más pequeña y los empaques se van abriendo
--   hasta ella. Cuando un producto se inventaría en paquetes y se usa en gramos,
--   la base es el paquete y el gramo es una sub-unidad. La cadena es
--   [Paquete 1.000 (base), Gramo 0.002]: decreciente y con la base en el primer
--   nivel. Los validadores la rechazaban y NINGÚN plato con ese ingrediente se
--   podía vender.
--
-- QUÉ CAMBIA
--   La regla pasa de «la base es el último nivel» a «hay exactamente una base y
--   su factor_rel es 1». Como los factores son estrictamente decrecientes, el
--   nivel con factor 1 es único, así que la regla nueva es equivalente para las
--   cadenas clásicas y admite la base en cualquier posición.
--
--   Funciones (dos validadores y el planificador de entrega física, que es quien
--   ejecuta la apertura de empaques):
--
--   1. `fn_ingrediente_base_alcanzable`
--        - fuera: `IF v_factores[v_n] <> 1` (exigía el último factor en 1)
--        - `v_base_idx <> v_n`  ->  `v_factores[v_base_idx] <> 1`
--          más «exactamente una base» (`unnest(v_es_base)`), que hoy es un
--          no-op porque la cadena marca una sola.
--
--   2. `fn_planificar_entrega_fisica_v2`
--        - fuera: exigir `v_factores[v_n] = 1`  ->  exigir que EXISTA un 1
--        - fraccionario: `v_i < v_n`  ->  `v_factores[v_i] <> 1`
--          (el saldo fraccionario solo se permite en la base, no «en el último
--          nivel»; con la base en el paquete, un paquete puede quedar en 49.925)
--        - empaques exactos: `v_t = v_n`  ->  `v_factores[v_t] = 1`
--          (la moneda base es el nivel con factor 1, esté donde esté)
--
--   El resto del algoritmo ya era correcto: abre de mayor a menor con
--   `v_ratio := v_factores[v_i] / v_factores[v_i+1]`, que para paquete→gramo da
--   1 / 0.002 = 500 (entero), y calcula equivalentes con `saldo × factor_rel`.
--
-- POR QUÉ NO SE TOCAN MÁS FUNCIONES
--   Buscado en todo `prosrc`: solo estas dos usan `v_factores[v_n]` / `v_t = v_n`
--   / `v_i < v_n`. `fn_consumir_ingrediente_base_v2` sí lee `es_base` y no asume
--   la posición. `fn_presentaciones_producto` ya devuelve `es_base` y el `nivel`
--   ordenado por cantidad, así que la cadena del caso nuevo llega bien formada.
--
-- RIESGO Y VERIFICACIÓN
--   Para las cadenas clásicas (base al final con factor 1) las tres condiciones
--   nuevas se cumplen igual que antes: **no cambia el comportamiento**. Para las
--   nuevas (base al principio) se habilita el consumo, que es lo que fallaba.
--   La prueba de verdad es vender un plato con ingrediente en gramos; el script
--   `sql_updates/verificar_cadena_base_no_ultima.sql` comprueba el texto y,
--   desde un rol autenticado, que el validador acepta la cadena.
--
-- Se aplica sobre la definición viva con aserciones, igual que las fases 2 y 3
-- del plan de recetas: los cuerpos suman 22 KB y copiarlos a mano es más
-- arriesgado que sustituir expresiones exactas.
--
-- Cada bloque es idempotente POR SEPARADO. Un fallo en una aserción del segundo
-- bloque puede dejar aplicado el primero (ya pasó: se corrigió una aserción mal
-- escrita y el kernel había quedado migrado). Volver a correr el archivo no
-- duplica nada: cada bloque detecta que ya está y lo omite.
-- ============================================================================

do $migrar$
declare
  v_def   text;
  v_nuevo text;
begin
  ---------------------------------------------------------------------------
  -- 1 · fn_ingrediente_base_alcanzable
  ---------------------------------------------------------------------------
  select pg_get_functiondef(p.oid) into v_def
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'fn_ingrediente_base_alcanzable';

  if v_def is null then
    raise exception 'CADENA: no existe fn_ingrediente_base_alcanzable';
  end if;

  if position('v_factores[v_base_idx] <> 1' in v_def) > 0 then
    raise notice 'CADENA: fn_ingrediente_base_alcanzable ya estaba migrada';
  else
    if position('IF v_factores[v_n] <> 1 THEN v_cadena_valida := false; END IF;' in v_def) = 0 then
      raise exception 'CADENA: el kernel no tiene la comprobación esperada del último nivel';
    end if;
    if position('IF v_base_idx IS NULL OR v_base_idx <> v_n THEN v_cadena_valida := false; END IF;' in v_def) = 0 then
      raise exception 'CADENA: el kernel no tiene la comprobación esperada de la base';
    end if;

    v_nuevo := replace(
      v_def,
      'IF v_factores[v_n] <> 1 THEN v_cadena_valida := false; END IF;',
      '-- (cadena robusta) el factor 1 puede no ser el último nivel'
    );

    v_nuevo := replace(
      v_nuevo,
      'IF v_base_idx IS NULL OR v_base_idx <> v_n THEN v_cadena_valida := false; END IF;',
      'IF v_base_idx IS NULL OR v_factores[v_base_idx] <> 1 '
      'OR (SELECT count(*) FROM unnest(v_es_base) AS b WHERE b) <> 1 '
      'THEN v_cadena_valida := false; END IF;'
    );

    if position('v_factores[v_base_idx] <> 1' in v_nuevo) = 0 then
      raise exception 'CADENA: no se parcheó la validación del kernel';
    end if;

    execute v_nuevo;
    raise notice 'CADENA: fn_ingrediente_base_alcanzable migrada';
  end if;

  ---------------------------------------------------------------------------
  -- 2 · fn_planificar_entrega_fisica_v2
  ---------------------------------------------------------------------------
  select pg_get_functiondef(p.oid) into v_def
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'fn_planificar_entrega_fisica_v2';

  if v_def is null then
    raise exception 'CADENA: no existe fn_planificar_entrega_fisica_v2';
  end if;

  if position('WHERE v_factores[g] = 1)' in v_def) > 0 then
    raise notice 'CADENA: fn_planificar_entrega_fisica_v2 ya estaba migrada';
  else
    -- a) la cadena es válida si existe un nivel con factor 1 (la base)
    if position('IF v_factores[v_n] <> 1 OR EXISTS (SELECT 1 FROM generate_subscripts(v_factores,1) g WHERE v_factores[g] <= 0) THEN' in v_def) = 0 then
      raise exception 'CADENA: el planificador no tiene la validación esperada del último nivel';
    end if;
    v_nuevo := replace(
      v_def,
      'IF v_factores[v_n] <> 1 OR EXISTS (SELECT 1 FROM generate_subscripts(v_factores,1) g WHERE v_factores[g] <= 0) THEN',
      'IF NOT EXISTS (SELECT 1 FROM generate_subscripts(v_factores,1) g WHERE v_factores[g] = 1) '
      'OR EXISTS (SELECT 1 FROM generate_subscripts(v_factores,1) g WHERE v_factores[g] <= 0) THEN'
    );

    -- b) el saldo fraccionario solo se permite en la base (factor 1), no en «el último nivel»
    if position('IF NOT v_fraccionable[v_i] AND v_i < v_n AND v_s[v_i] <> trunc(v_s[v_i]) THEN' in v_nuevo) = 0 then
      raise exception 'CADENA: el planificador no tiene la comprobación de saldo fraccionario esperada';
    end if;
    v_nuevo := replace(
      v_nuevo,
      'IF NOT v_fraccionable[v_i] AND v_i < v_n AND v_s[v_i] <> trunc(v_s[v_i]) THEN',
      'IF NOT v_fraccionable[v_i] AND v_factores[v_i] <> 1 AND v_s[v_i] <> trunc(v_s[v_i]) THEN'
    );

    -- c) los empaques intactos sustituyen a la presentación BASE, no a «la última»
    if position('IF v_t = v_n AND v_t > 1 THEN' in v_nuevo) = 0 then
      raise exception 'CADENA: el planificador no tiene la rama de empaques exactos esperada';
    end if;
    v_nuevo := replace(
      v_nuevo,
      'IF v_t = v_n AND v_t > 1 THEN',
      'IF v_factores[v_t] = 1 AND v_t > 1 THEN'
    );

    if position('WHERE v_factores[g] = 1)' in v_nuevo) = 0
       or position('AND v_factores[v_i] <> 1 AND v_s[v_i]' in v_nuevo) = 0
       or position('IF v_factores[v_t] = 1 AND v_t > 1 THEN' in v_nuevo) = 0 then
      raise exception 'CADENA: no se parchearon las tres reglas del planificador';
    end if;

    execute v_nuevo;
    raise notice 'CADENA: fn_planificar_entrega_fisica_v2 migrada';
  end if;
end;
$migrar$;

-- ============================================================================
-- Rollback
--   Deshacer las sustituciones sobre la definición viva:
--     kernel:     'v_factores[v_base_idx] <> 1 OR (SELECT count(*) ...' ->
--                 'v_base_idx <> v_n' y reponer 'IF v_factores[v_n] <> 1 ...'
--     planificador: reponer 'v_factores[v_n] <> 1', 'v_i < v_n' y 'v_t = v_n'.
-- ============================================================================