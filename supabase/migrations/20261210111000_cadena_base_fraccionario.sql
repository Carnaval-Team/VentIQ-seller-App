-- ============================================================================
-- 20261210111000 · La cantidad fraccionaria se decide por la base, no por "el último"
-- ============================================================================
--
-- SÍNTOMA (2026-12-10, tienda 200, tras aplicar 20261210110000)
--   Cobrar «Plato de spaguetti» devuelve:
--     motivo_origen      NON_FRACTIONABLE_QUANTITY
--     «No se pudo entregar 0.100000000000 Unidad del producto 12748 en la
--      ubicacion 248: Unidad no admite cantidades fraccionarias»
--     envoltorio         INSUFFICIENT_STOCK_INGREDIENT «Spaghetti (disponible: 0,
--                        requerido: 0.1 Unidad)»
--
--   La cadena ya es válida y la cantidad es correcta: la receta pide 50 g y
--   `fn_cantidad_en_base` los convierte a 0.1 Unidad (1 unidad = 500 g). Lo que
--   falla es la siguiente comprobación, que también asumía «la base es el último
--   nivel»:
--
--     IF NOT v_fraccionable[v_t] AND v_t < v_n AND p_cantidad <> trunc(p_cantidad)
--
--   Con la base en el primer nivel (v_t = 1, v_n = 2), `v_t < v_n` es cierto y se
--   aplica la regla de «no fraccionable» a la presentación BASE. En las cadenas
--   clásicas (base al final) la regla nunca se aplicaba a la base.
--
-- QUÉ CAMBIA
--   El criterio pasa de «la cantidad pedida no puede ser fraccionaria si la
--   presentación no es la última» a «…si la presentación no es la base»:
--
--     AND v_t < v_n  ->  AND v_factores[v_t] <> 1
--
--   Para una cadena clásica (base al final, factor 1) las dos formas coinciden:
--   la comprobación se salta para la base y se aplica a los empaques. Para la
--   cadena nueva, pedir 0.1 de la base deja de rechazarse, que es justo lo que
--   necesita una receta en gramos sobre un producto inventariado en paquetes.
--
--   El resto del planificador ya está bien: el saldo fraccionario de la base se
--   permite desde 20261210110000 (las DOS comprobaciones de saldo, entrada y
--   salida), y la apertura de empaques usa ratios enteros.
--
-- ALCANCE (barrido completo de `v_n` en las dos funciones del motor de consumo)
--   En `fn_planificar_entrega_fisica_v2` esta era la única aparición de `v_t`
--   comparada con `v_n`; las dos de saldo (`v_i < v_n`, entrada y salida) ya
--   quedaron migradas en 20261210110000. `fn_consumir_ingrediente_base_v2` no usa
--   `v_n` en absoluto. No queda una cuarta.
--
-- Se aplica sobre la definición viva con aserciones, e idempotente.
-- ============================================================================

do $migrar$
declare
  v_def   text;
  v_nuevo text;
begin
  select pg_get_functiondef(p.oid) into v_def
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'fn_planificar_entrega_fisica_v2';

  if v_def is null then
    raise exception 'CADENA2: no existe fn_planificar_entrega_fisica_v2';
  end if;

  if position('AND v_factores[v_t] <> 1 AND p_cantidad <> trunc(p_cantidad)' in v_def) > 0 then
    raise notice 'CADENA2: la comprobación de cantidad fraccionaria ya estaba migrada';
  else
    if position('IF NOT v_fraccionable[v_t] AND v_t < v_n AND p_cantidad <> trunc(p_cantidad) THEN' in v_def) = 0 then
      raise exception 'CADENA2: el planificador no tiene la comprobación esperada de cantidad fraccionaria';
    end if;

    v_nuevo := replace(
      v_def,
      'IF NOT v_fraccionable[v_t] AND v_t < v_n AND p_cantidad <> trunc(p_cantidad) THEN',
      'IF NOT v_fraccionable[v_t] AND v_factores[v_t] <> 1 AND p_cantidad <> trunc(p_cantidad) THEN'
    );

    -- Aserción ANTES de ejecutar: si la sustitución no tomó, no se recrea nada.
    if position('AND v_factores[v_t] <> 1 AND p_cantidad <> trunc(p_cantidad)' in v_nuevo) = 0
       or position('AND v_t < v_n AND p_cantidad' in v_nuevo) > 0 then
      raise exception 'CADENA2: no se parcheó la comprobación de cantidad fraccionaria';
    end if;

    execute v_nuevo;
    raise notice 'CADENA2: fn_planificar_entrega_fisica_v2 migrada (cantidad fraccionaria)';
  end if;
end;
$migrar$;

-- Rollback: 'AND v_factores[v_t] <> 1 AND p_cantidad <> trunc(p_cantidad)' ->
--           'AND v_t < v_n AND p_cantidad <> trunc(p_cantidad)' y ejecutar.
-- ============================================================================